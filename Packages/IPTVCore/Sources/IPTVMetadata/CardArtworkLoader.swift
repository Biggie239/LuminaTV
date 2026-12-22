import Foundation
import IPTVProviders
import IPTVSync
import IPTVModels

/// On-Scroll-Nachladen der Karten-Poster (B-433):
/// Die Karten-Oberflächen waren cache-only — Poster erschienen erst nach einem
/// Detail-Besuch desselben Titels. Dieser Aktor hängt hinter den Cache-Miss einen gedrosselten
/// Netzpfad: Reihenfolge **Cache → Fehltreffer-Memo → Drossel → Titel-Suche**. Der Cache-Check
/// steht bewusst VOR dem Memo (ein zwischenzeitlicher Detail-Besuch scheint sofort durch);
/// Treffer landen via `TMDBLookup` im `TMDBTitleStore` (Detailseiten profitieren mit).
///
/// **Seit B-902 (PR 4a) spricht der Lader mit TMDB** (1.2 bis 1.4: TheTVDB). Cache, Fehltreffer-Memo,
/// Drossel und Cooldown sind unverändert; neu ist der Zugang: Er entsteht über `makeAccess`
/// **erst beim Netzversuch** und damit nach dem Blick in den Cache — ein Zwischenspeicher, der ein
/// Token voraussetzt, wäre keiner. Ein 401 meldet `TMDBAccess` an einer Stelle; der Lader setzt dann
/// nur die Pause zurück. Poster und Szenenbild kommen aus der Teil-Zeile (Suche oder Kurzabruf).
/// Überlauf an der Drossel WARTET (FIFO), statt übersprungen zu werden:
/// Karten-Tasks sind One-Shot — ein Skip würde beim initialen Grid-Burst die
/// überzähligen dauerhaft leer lassen. Ein abgebrochener Warte-Task gibt seinen Platz frei.
/// Produktionsdeckel seit B-714: **6** (vorher 3) — die eigene Warteschlange war teurer als der Dienst.
public actor CardArtworkLoader {
    private let store: TMDBTitleStore
    /// Der Zugang entsteht bei jedem Netzversuch neu (Token und Abdruck reisen zusammen).
    private let makeAccess: @Sendable () -> TMDBAccess?
    private let maxConcurrentLookups: Int
    private let missRetryInterval: TimeInterval
    /// Ab so vielen AUFEINANDERFOLGENDEN Netzfehlern greift der Cooldown. `1` würde nach jedem
    /// Einzelfehler zurückstecken; Default `2` lässt einen transienten Blip (Fehler → Erfolg)
    /// bewusst sofort erneut versuchen.
    private let failureCooldownThreshold: Int
    /// Länge des globalen Cooldown-Fensters nach Erreichen der Fehler-Schwelle.
    private let failureCooldownInterval: TimeInterval
    /// B-711: verdichtete Messung, keine Entscheidung. `nil` nur in Tests, die die Sonde nicht
    /// stören dürfen.
    private let resolveProbe: PosterResolveProbe?

    private var activeLookups = 0
    /// FIFO-Warteschlange an der Drossel (einfache Async-Semaphore auf dem Aktor). Jeder
    /// Wartende trägt eine Kennung, damit ein abgebrochener Task sich SOFORT selbst aus der
    /// Schlange nimmt, statt als tote Continuation bis zur nächsten Freigabe
    /// zu verharren. `resume(true)` = Slot übergeben, `resume(false)` = Abbruch (kein Slot).
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []
    /// Fehltreffer-Memo (Name bzw. Kennung → Zeitpunkt): verhindert wiederholte No-Match-Suchen
    /// bei jedem Karten-Erscheinen; nach `missRetryInterval` wird erneut versucht.
    private var missMemo: [MissKey: Date] = [:]
    /// Deckel des Fehltreffer-Memos (B-902 PR 4a). Seit F4 fragt jede sichtbare Kachel,
    /// auch eine mit Anbieter-Cover — in langen Sitzungen über großen Katalogen wüchse das Memo sonst
    /// ohne Grenze. Ist er erreicht, fallen zuerst abgelaufene, dann die ältesten Einträge.
    private let maxMissMemoEntries: Int
    /// Der Standarddeckel: zwei Schlüssel je erfolglosem Titel, also rund 2.000 Titel.
    public static let defaultMaxMissMemoEntries = 4_096
    /// Kennungen, die TMDB in dieser Sitzung nicht (eindeutig) kennt — falsche
    /// Panel-Einträge. Für sie gilt ab dann die Identität OHNE Kennung (`effectiveIdentity`), sonst
    /// fragte jede weitere Karte mit derselben Kennung erneut. Prozesslokal und gedeckelt, nicht
    /// persistiert: Ein Anbieter kann den Eintrag jederzeit korrigieren.
    private var rejectedProviderIDs: Set<EnrichmentIdentity.ProviderKey> = []
    /// Aufeinanderfolgende Netzfehler (jeder Erfolg/echte No-Match setzt zurück) — treibt den
    /// Cooldown, sobald `failureCooldownThreshold` erreicht ist.
    private var consecutiveFailures = 0
    /// Aktives Cooldown-Fenster: solange `now` davorliegt, wird der Netzpfad NICHT betreten.
    private var cooldownUntil: Date?

    /// **Wie viele Nachschläge gleichzeitig laufen dürfen** — der Produktionsdeckel aus B-714.
    ///
    /// Öffentlich und benannt, seit ein Aufrufer die Zahl kennen muss: Der Rail-Aufbau fragt seit
    /// B-775 mehrere Poster gleichzeitig an und richtet sein Fenster genau danach aus. Stünde die
    /// Zahl dort noch einmal, liefen zwei Kopien derselben Entscheidung auseinander, sobald eine
    /// Messung den Deckel wieder verschiebt.
    public static let defaultMaxConcurrentLookups = 6

    public init(
        store: TMDBTitleStore,
        makeAccess: @escaping @Sendable () -> TMDBAccess?,
        maxConcurrentLookups: Int = CardArtworkLoader.defaultMaxConcurrentLookups,
        missRetryInterval: TimeInterval = 15 * 60,
        failureCooldownThreshold: Int = 2,
        failureCooldownInterval: TimeInterval = 60,
        resolveProbe: PosterResolveProbe? = .shared,
        maxMissMemoEntries: Int = CardArtworkLoader.defaultMaxMissMemoEntries
    ) {
        self.maxMissMemoEntries = max(2, maxMissMemoEntries)
        self.store = store
        self.makeAccess = makeAccess
        // Null/negativ: mindestens ein Slot, sonst wartet der Loader dauerhaft. Default 6
        // (B-714): drei Slots ließen die eigene Drossel länger warten als der Dienst.
        self.maxConcurrentLookups = max(1, maxConcurrentLookups)
        self.missRetryInterval = missRetryInterval
        self.failureCooldownThreshold = max(1, failureCooldownThreshold)
        self.failureCooldownInterval = failureCooldownInterval
        self.resolveProbe = resolveProbe
    }

    /// Poster-URL für einen Karten-Titel oder `nil` (aus/kein Key/kein Treffer/gedrosselt) —
    /// niemals ein Fehler nach außen (Karten fallen auf den Farbverlauf zurück, Bestand).
    public func posterURL(
        _ identity: EnrichmentIdentity,
        providerPosterURL: String? = nil,
        now: Date = Date()
    ) async -> String? {
        // B-902 (F4): Kein Riegel mehr am Anbieter-Cover — TMDB gilt auch in Rastern. Ob die Kachel
        // das TMDB-Plakat zeigt, entscheidet die Anzeige mit der Zuordnungsgüte (`TMDBCardRules`).
        _ = providerPosterURL
        return await artworkURL(
            identity, now: now, pathFrom: \.posterURL, requiresFullDetails: false
        )
    }

    /// Titel-Fassung — Brücke für Aufrufer ohne `EnrichmentIdentity`.
    public func posterURL(
        title: String,
        mediaType: TitleMediaType,
        providerPosterURL: String? = nil,
        tmdbID: Int? = nil,
        now: Date = Date()
    ) async -> String? {
        guard let identity = EnrichmentIdentity(
            title: title, mediaType: mediaType, providerTMDBID: tmdbID
        ) else { return nil }
        return await posterURL(identity, providerPosterURL: providerPosterURL, now: now)
    }

    /// Die gespeicherte Anreicherung einer Karte — **rein lesend, niemals über das Netz**, ohne
    /// Policy (die greift an der Zusammenbaustelle des Aufrufers, Muster Bühne und Katalog-Kopf).
    ///
    /// **Die eine Leseregel für alle kanalbasierten Leser**: Poster,
    /// Bühne, Fokus-Zeile und Top Shelf lesen über diese Funktion dieselbe Zeile. Mit Kennung ist
    /// das ausschließlich die Zeile unter der Kennung, ohne die neueste Namenszeile; eine zu
    /// Unrecht erhaltene Kennung (`effectiveIdentity`) zählt nicht. Die Tabelle ist neu und wird nur
    /// über `TMDBLookup` gefüllt; Zeilen ohne Match-Nachweis (vor B-809) kann es darin nicht geben.
    public func cachedDetails(_ identity: EnrichmentIdentity) async -> TMDBTitleDetails? {
        try? await store.cached(effectiveIdentity(identity))
    }

    /// Die gespeicherte Zeile **samt Güte** der Verbindung zu diesem Katalogeintrag — rein lesend,
    /// ohne Netz (B-902, Plan 5.2). `catalogYear`: Jahr des Katalogeintrags (sonst das Jahr im Titel).
    public func cachedMatch(_ identity: EnrichmentIdentity, catalogYear: Int? = nil) async -> TMDBMatch? {
        try? await store.cachedMatch(
            effectiveIdentity(identity),
            catalogYear: catalogYear ?? TitleSanitizer.yearHint(identity.title)
        )
    }

    /// Die Zeile, die die **Detailseite** zu diesen Anbieterangaben liest — dieselbe Regel (`TMDBLookup.cachedDetails`): mit
    /// Kennung deren Zeile, sonst die unter Anbietername und Anbieterjahr. Der bloße Katalogname genügt nicht, weil ihn
    /// zwei Werke tragen können (Dune 1984 und 2021). Rein lesend, ohne Netz (B-972).
    public func cachedDetailMatch(_ identity: EnrichmentIdentity, detailTitle: String?, year: Int?) async -> TMDBMatch? {
        await TMDBEnrichment.cachedMatch(
            for: effectiveIdentity(identity), detailTitle: detailTitle, year: year, store: store
        )
    }

    /// `cachedMatch` für viele Karten auf einmal — rein lesend, ohne Netz (B-972). Schlüssel sind die Identitäten, nach
    /// denen gefragt wurde; gelesen wird mit der wirksamen Identität wie bei `cachedMatch`.
    public func cachedMatches(_ identities: [EnrichmentIdentity]) async -> [EnrichmentIdentity: TMDBMatch] {
        let effective = Dictionary(identities.map { ($0, effectiveIdentity($0)) }) { first, _ in first }
        let entries = effective.map { (identity: $0.value, catalogYear: TitleSanitizer.yearHint($0.key.title)) }
        let found = await store.cachedMatches(entries)
        return effective.compactMapValues { found[$0] }
    }

    /// Die gespeicherten reichen Angaben zu einem Treffer, an die Aktualisierung der Quelle gebunden — rein lesend,
    /// ohne Netz (B-974, Start-Bühne).
    public func cachedRichDetail(_ match: TMDBMatch, sourceID: UUID?) async -> TMDBRichDetail? {
        try? await store.cachedRichDetail(
            tmdbID: match.details.tmdbID, mediaType: match.details.mediaType, sourceID: sourceID
        )
    }

    /// Lädt die Kachel-Zeile bei Bedarf (Cache, Memo, Drossel, Netz wie `posterURL`) und liefert sie
    /// samt Güte — Grundlage für Plakat **und** Wertung der Kachel (B-902 PR 4a). Ein Abruf für
    /// beides; die Wertung kostet keinen eigenen.
    public func cardMatch(_ identity: EnrichmentIdentity, catalogYear: Int? = nil, now: Date = Date()) async -> TMDBMatch? {
        if let cached = await cachedMatch(identity, catalogYear: catalogYear) { return cached }
        _ = await artworkURL(identity, now: now, pathFrom: \.posterURL, requiresFullDetails: false)
        return await cachedMatch(identity, catalogYear: catalogYear)
    }

    /// Szenenbild-URL aus demselben Enrichment-Cache — Schwester zu `posterURL`.
    public func backdropURL(_ identity: EnrichmentIdentity, now: Date = Date()) async -> String? {
        // Provider-Poster-Guard gilt hier NICHT: Ein Sender-Logo ist kein Szenenbild — die Bühne
        // braucht das TMDB-Szenenbild, nicht das Kanal-Logo. B-809: Ob der Treffer zählt,
        // entscheidet die eindeutige Titelzuordnung (`TitleMatch`), nicht das Anbieterposter.
        // Teil-Zeilen tragen kein Szenenbild: Der Nachschlag verlangt deshalb den vollen Abruf.
        // TMDB-Teil-Zeilen (Suche, Kurzabruf) tragen das Szenenbild schon — kein Vollabruf nötig.
        await artworkURL(identity, now: now, pathFrom: \.backdropURL, requiresFullDetails: false)
    }

    /// Titel-Fassung — Brücke für Aufrufer ohne `EnrichmentIdentity` (ohne Kennung).
    public func backdropURL(
        title: String,
        mediaType: TitleMediaType,
        providerPosterURL: String? = nil,
        now: Date = Date()
    ) async -> String? {
        guard let identity = EnrichmentIdentity(title: title, mediaType: mediaType) else { return nil }
        return await backdropURL(identity, now: now)
    }

    /// Welche dieser Identitäten haben im lokalen Bestand ein Szenenbild? Gebündelt, ohne Netz —
    /// die Bühne zieht ein Fenster von Titeln und muss vor der Auswahl wissen, wer eines hat.
    /// Beantwortet wird mit der wirksamen Identität (siehe `effectiveIdentity`), zurückgegeben
    /// werden die Identitäten, nach denen gefragt wurde.
    public func identitiesWithBackdrop(
        _ identities: [EnrichmentIdentity]
    ) async -> Set<EnrichmentIdentity> {
        let byEffective = Dictionary(grouping: identities, by: { effectiveIdentity($0) })
        guard let present = try? await store.identitiesWithBackdrop(Array(byEffective.keys))
        else { return [] }
        return Set(present.flatMap { byEffective[$0] ?? [] })
    }

    /// Gemeinsamer Cache-/Memo-/Drossel-/Netzpfad für Poster und Backdrop — nur das gelesene
    /// Feld unterscheidet sich, damit beide Pfade nicht auseinanderlaufen.
    private func artworkURL(
        _ requested: EnrichmentIdentity,
        now: Date,
        pathFrom: KeyPath<TMDBTitleDetails, String?>,
        requiresFullDetails: Bool
    ) async -> String? {
        let clock = ContinuousClock()
        let began = clock.now
        let generation = await resolveProbe?.currentGeneration
        let cacheMeasurement = ArtworkCacheMeasurement(
            pathFrom: pathFrom, clock: clock, generation: generation
        )
        // 1) Cache — VOR dem Memo (Detail-Besuche scheinen durch, siehe Typ-Doku). Eine
        // gecachte Zeile OHNE das angefragte Feld gilt NICHT als Treffer:
        // sonst bliebe die Karte hängen, statt über den Memo-/Retry-Pfad weiterzulaufen.
        if let path = await cachedArtwork(requested, measurement: cacheMeasurement) { return path }
        // Abbruch während des Lesens ist schon als `.cancelled` verbucht.
        guard !Task.isCancelled else { return nil }
        let afterInitialCache = clock.now
        // 2) + 3) Fehler-Cooldown und Fehltreffer-Memo (Doku am Helfer).
        if await explainedEarlyExit(
            memoKey: MissKey(effectiveIdentity(requested), field: requiresFullDetails ? .backdrop : .poster),
            now: now, since: afterInitialCache,
            measurement: cacheMeasurement
        ) { return nil }
        // 3) Drossel — warten statt überspringen (siehe Typ-Doku); ein abgebrochener Warte-Task
        // gibt seinen Platz frei und liefert `false`. Nach dem Warten Abbruch
        // und Cache erneut prüfen (ein parallel gelaufener Lookup kann denselben Titel
        // inzwischen aufgelöst haben). `cachedArtwork` wendet die wirksame Identität selbst an:
        // Hat TMDB die Kennung währenddessen zurückgewiesen, liest dieser Durchgang schon die
        // Zeile des Rückfalls und fragt die Kennung nicht ein zweites Mal.
        let beforeSlot = clock.now
        guard await acquireSlot() else {
            await recordResolve(.cancelled, from: began, clock: clock, generation: generation)
            return nil
        }
        let afterSlot = clock.now
        await recordSlotWait(from: beforeSlot, to: afterSlot, generation: generation)
        defer { releaseSlot() }
        guard !Task.isCancelled else {
            await recordResolve(.cancelled, from: afterSlot, clock: clock, generation: generation)
            return nil
        }
        if let path = await cachedArtwork(requested, measurement: cacheMeasurement) { return path }
        guard !Task.isCancelled else { return nil }
        let afterSecondCache = clock.now
        // Cooldown ERNEUT prüfen: Wartende, die schon vor dem Setzen des
        // Cooldowns in `acquireSlot()` hingen, resümieren erst hier. Ohne diese zweite Prüfung
        // liefe der ganze in der Drossel gestaute Grid-Burst nach der Slot-Freigabe trotz
        // Cooldown direkt ins Netz.
        if let cooldownUntil, now < cooldownUntil {
            await recordResolve(.cooldown, from: afterSecondCache, clock: clock, generation: generation)
            return nil
        }

        // 4) Nachschlag — **erst hier** entsteht der Zugang (kein Token: kein Netz, und weil das
        // kein Befund über den Titel ist, auch kein Memo). Misst Transport und `networkTail` selbst.
        guard let access = makeAccess() else { return nil }
        return await resolveArtworkViaLookup(
            access: access, requested: requested, now: now,
            measurement: cacheMeasurement, requiresFullDetails: requiresFullDetails
        )
    }

    /// Unter welchem Schlüssel ein Fehltreffer gemerkt wird. Mit Kennung ein eigener: Ein
    /// Fehltreffer der Namenssuche darf den Abruf per Kennung nicht unterdrücken
    ///  — etwa wenn derselbe Titel erst nach einer Aktualisierung eine Kennung trägt.
    /// Gebildet wird er immer aus der WIRKSAMEN Identität.
    ///
    /// **Je Bildart ein eigener Schlüssel**: Ein Poster-Befund ist kein
    /// Szenenbild-Befund. Eine Teil-Zeile ohne Poster darf den Abruf des Szenenbilds nicht sperren,
    /// denn `TMDBLookup` vervollständigt die bekannte Kennung über den Kurzabruf. Nur ein echter
    /// Titel-Fehltreffer (kein Titel gefunden) sperrt beide Bildarten.
    private struct MissKey: Hashable {
        enum Target: Hashable {
            case name(String)
            case provider(EnrichmentIdentity.ProviderKey)
        }

        enum Field: CaseIterable { case poster, backdrop }

        let target: Target
        let field: Field

        init(_ identity: EnrichmentIdentity, field: Field) {
            target = identity.providerKey.map(Target.provider) ?? .name(identity.searchKey)
            self.field = field
        }
    }

    /// **Die Identität, mit der wirklich gelesen, gesucht und gespeichert wird.** Hat TMDB die
    /// Kennung in dieser Sitzung zurückgewiesen, entfällt sie — Poster und Szenenbild
    /// laufen alle durch diese eine Normalisierung, damit sie nicht auseinanderlaufen. Der
    /// Anzeige-Schlüssel der Karte bleibt der der ursprünglichen Identität.
    ///
    /// Öffentlich, damit die Detailseite dasselbe Sitzungsgedächtnis nutzt wie die Karte (B-902 PR 5):
    /// Sonst fragte sie eine von der Karte schon zurückgewiesene Kennung erneut (3 statt 1 Anfrage).
    public func effectiveIdentity(_ identity: EnrichmentIdentity) -> EnrichmentIdentity {
        guard let key = identity.providerKey, rejectedProviderIDs.contains(key) else { return identity }
        return identity.droppingProviderID
    }

    /// Merkt eine von TMDB zurückgewiesene Kennung für die Sitzung — auch aus der Detailseite
    /// (`TMDBEnrichment.detail(onRejectedProviderKey:)`) gerufen.
    public func noteRejectedProviderKey(_ key: EnrichmentIdentity.ProviderKey) {
        // Gedeckelt wie die Anzeige-Speicher: Wer den Deckel erreicht, hat mehr falsche Kennungen
        // gesehen, als eine Sitzung hergibt — dann lieber neu lernen als wachsen.
        if rejectedProviderIDs.count >= ArtworkURLCache<String>.defaultCapacity {
            rejectedProviderIDs.removeAll()
        }
        rejectedProviderIDs.insert(key)
    }
}

// MARK: - Messung, Buchführung und Drossel — Extension hält den Aktor-Rumpf unterm Längen-Gate.
extension CardArtworkLoader {

    /// Erklärte Leerstände VOR der Drossel: Fehler-Cooldown (mehrfach
    /// geworfener Netzpfad) und Fehltreffer-Memo. `true` heißt: fertig, Quelle schon verbucht.
    private func explainedEarlyExit(
        memoKey: MissKey, now: Date, since start: ContinuousClock.Instant,
        measurement: ArtworkCacheMeasurement
    ) async -> Bool {
        if let cooldownUntil, now < cooldownUntil {
            await recordResolve(
                .cooldown, from: start, clock: measurement.clock, generation: measurement.generation
            )
            return true
        }
        if let missedAt = missMemo[memoKey], now.timeIntervalSince(missedAt) < missRetryInterval {
            await recordResolve(
                .miss, from: start, clock: measurement.clock, generation: measurement.generation
            )
            return true
        }
        return false
    }

    /// Wartezeit an der Drossel — nur echte Wartezeit landet im `throttle`-Eimer.
    private func recordSlotWait(
        from beforeSlot: ContinuousClock.Instant, to afterSlot: ContinuousClock.Instant,
        generation: UInt64?
    ) async {
        let slotWait = PosterResolveClock.milliseconds(from: beforeSlot, to: afterSlot)
        if slotWait > 0 {
            await resolveProbe?.record(.throttle, milliseconds: slotWait, generation: generation)
        }
    }

    private func cachedArtwork(
        _ requested: EnrichmentIdentity,
        measurement: ArtworkCacheMeasurement
    ) async -> String? {
        let started = measurement.clock.now
        // B-809: Vergiftete Cache-Zeilen aus der alten Fuzzy-Ersttreffer-Regel nicht anzeigen.
        let trusted = await cachedDetails(requested)
        let path = trusted?[keyPath: measurement.pathFrom]
        // Weggescrollt während des Lesens ist ein Abbruch, kein Cache-Befund —
        // sonst verunreinigten Off-Screen-Karten die Cache-Zähler und -Perzentile.
        let source: PosterResolveSource = Task.isCancelled
            ? .cancelled
            : (path == nil ? .enrichmentCacheMiss : .enrichmentCache)
        await recordResolve(
            source, from: started, clock: measurement.clock, generation: measurement.generation
        )
        return path
    }

    /// Netzpfad hinter Cache/Memo/Cooldown/Drossel: Nachschlag über `TMDBLookup` (Kennung, sonst
    /// Titel). **Kennt TMDB die Kennung nicht, ist das kein Fehler, sondern ein falscher
    /// Panel-Eintrag** — dann folgt die Titelsuche wie ohne Kennung. Als Netzfehler gezählt,
    /// öffneten ein paar falsche Kennungen den globalen Cooldown und unterdrückten unbeteiligte
    /// Poster.
    ///
    /// **Die Zurückweisung wird SOFORT gemerkt, vor der Folgesuche**:
    /// Der Befund ist sicher. Hinge das Merken am Erfolg der Suche danach, ginge er bei jedem
    /// Abbruch (weggescrollte Kachel) oder Netzfehler verloren, und dieselbe Kennung würde beliebig
    /// oft erneut gefragt. Deshalb der Haken `onRejectedProviderKey` statt des Ergebnisfeldes.
    ///
    /// Buchführung: echtes No-Match → Memo + Streak-Reset; Treffer → Streak-Reset; Netzfehler →
    /// Streak hoch (ab Schwelle Cooldown), NICHT per Titel memoieren. Ein
    /// `notFound` aus dem vollen Abruf (die Nummer verschwand zwischen Suche und Abruf) ist ein
    /// Befund über den Titel, kein Netzfehler.
    private func resolveArtworkViaLookup(
        access: TMDBAccess, requested: EnrichmentIdentity, now: Date,
        measurement: ArtworkCacheMeasurement, requiresFullDetails: Bool
    ) async -> String? {
        let identity = effectiveIdentity(requested)
        // Gemessen wird direkt am Transport: `TMDBLookup` darf vorher noch seinen eigenen Cache
        // lesen, ohne diese lokale Zeit oder einen dortigen Treffer als Netz-Roundtrip auszugeben.
        let endMark = PosterTransportEndMark()
        let lookup = TMDBLookup(
            access: access.withTransport(posterNetworkMeasuredTMDBTransport(
                base: access.transport, probe: resolveProbe, clock: measurement.clock,
                generation: measurement.generation, endMark: endMark
            )),
            store: store
        )
        var path: String?
        do {
            let resolution = try await lookup.resolve(
                identity, requiresFullDetails: requiresFullDetails,
                onRejectedProviderKey: { [weak self] key in await self?.noteRejectedProviderKey(key) }
            )
            if let found = resolution.details?[keyPath: measurement.pathFrom] {
                path = found
            } else {
                rememberMiss(
                    requested, field: requiresFullDetails ? .backdrop : .poster,
                    titleMissed: resolution.details == nil, now: now
                )
            }
            registerLookupSuccess()
        } catch {
            // Ein Task-Abbruch (Zelle weggescrollt, Screen geschlossen) ist KEIN Dienstfehler:
            // würde er den Streak hochzählen, öffneten zwei normale
            // Scroll-Abbrüche den globalen Cooldown und unterdrückten unbeteiligte Poster.
            // URLSession-Abbruch reicht der Client als `TMDBError.network(.cancelled)` durch;
            // eine Swift-Concurrency-Cancellation kommt als `CancellationError`.
            switch error {
            case is CancellationError, TMDBError.network(.cancelled): break
            case TMDBError.unauthorized:
                // Ein zurückgewiesenes Token vergeht nicht durch Warten. Es als Netzfehler zu
                // zählen wäre der schlimmste Ausgang: Der Cooldown unterdrückte danach auch die
                // Versuche mit dem frischen Token. Hier deshalb nur die Pause zurücksetzen —
                // gemeldet hat den Fall bereits `TMDBAccess`, an der einen Stelle, durch die alle
                // TMDB-Netzpfade gehen.
                clearFailureCooldown()
            case TMDBError.notFound:
                rememberMiss(
                    requested, field: requiresFullDetails ? .backdrop : .poster, titleMissed: true, now: now
                )
                registerLookupSuccess()
            default: registerLookupFailure(now: now)
            }
        }
        // Dekodieren + Cache-Schreiben NACH dem letzten Roundtrip sind sichtbare
        // Wartezeit des Aufrufers — ohne eigenen Eimer bliebe langsame lokale Arbeit unsichtbar.
        if !Task.isCancelled, let transportEnd = await endMark.last {
            await recordResolve(
                .networkTail, from: transportEnd, clock: measurement.clock,
                generation: measurement.generation
            )
        }
        return path
    }

    private func recordResolve(
        _ source: PosterResolveSource,
        from start: ContinuousClock.Instant,
        clock: ContinuousClock,
        generation: UInt64?
    ) async {
        await resolveProbe?.record(
            source,
            milliseconds: PosterResolveClock.milliseconds(from: start, to: clock.now),
            generation: generation
        )
    }

    /// Merkt einen Fehltreffer. Unter der WIRKSAMEN Identität nach dem Nachschlag: Hat der Lookup die
    /// Kennung eben als zurückgewiesen gemerkt, gehört der Fehltreffer zum Namen — sonst läge das
    /// Memo unter der Kennung, und die nächste Karte suchte einmal zu viel. `titleMissed`: Der Titel
    /// selbst wurde nicht gefunden, dann gilt das für beide Bildarten; fehlt nur das angefragte Feld
    /// einer gefundenen Zeile, sperrt es nur diese Bildart.
    private func rememberMiss(_ requested: EnrichmentIdentity, field: MissKey.Field, titleMissed: Bool, now: Date) {
        let effective = effectiveIdentity(requested)
        let keys = MissKey.Field.allCases.filter { titleMissed || $0 == field }.map { MissKey(effective, field: $0) }
        trimMissMemo(toFit: keys.filter { missMemo[$0] == nil }.count, now: now)
        for key in keys {
            missMemo[key] = now
        }
    }

    /// Macht im Memo Platz für `incoming` neue Schlüssel: erst die abgelaufenen, dann die ältesten.
    /// Läuft nur am Deckel — der häufige Fall kostet keinen Durchlauf.
    private func trimMissMemo(toFit incoming: Int, now: Date) {
        guard missMemo.count + incoming > maxMissMemoEntries else { return }
        missMemo = missMemo.filter { now.timeIntervalSince($0.value) < missRetryInterval }
        let overflow = missMemo.count + incoming - maxMissMemoEntries
        guard overflow > 0 else { return }
        // Ein Viertel Luft, damit nicht jeder weitere Fehltreffer erneut sortiert.
        let drop = min(missMemo.count, overflow + maxMissMemoEntries / 4)
        for (key, _) in missMemo.sorted(by: { $0.value < $1.value }).prefix(drop) {
            missMemo.removeValue(forKey: key)
        }
    }

    /// Größe des Fehltreffer-Memos — nur für Tests.
    var missMemoCount: Int { missMemo.count }

    /// Erfolgreicher Netz-Roundtrip (Treffer ODER echtes No-Match) — der Dienst ist erreichbar und das
    /// Token gültig, also Fehler-Streak und ein etwaiges Cooldown-Fenster verwerfen.
    private func registerLookupSuccess() {
        consecutiveFailures = 0
        cooldownUntil = nil
    }

    /// Setzt Fehler-Streak und Cooldown zurück, ohne einen Erfolg zu behaupten.
    ///
    /// Gebraucht beim Schlüsselwechsel: Der `CardArtworkLoader` ist langlebig,
    /// sein Cooldown kennt den Schlüssel nicht. Ohne dieses Zurücksetzen bliebe
    /// die App nach einem Widerruf auch mit frischem Schlüssel bis zum Ende des
    /// Cooldown-Fensters ohne Poster — und niemand erführe warum.
    /// (Plan zum Zentralschlüssel.)
    private func clearFailureCooldown() {
        consecutiveFailures = 0
        cooldownUntil = nil
        missMemo.removeAll()
    }

    /// Geworfener Netzfehler — ab `failureCooldownThreshold` aufeinanderfolgenden Fehlern ein
    /// frisches Cooldown-Fenster ab `now` öffnen (jeder weitere Fehler schiebt es nach).
    private func registerLookupFailure(now: Date) {
        consecutiveFailures += 1
        if consecutiveFailures >= failureCooldownThreshold {
            cooldownUntil = now.addingTimeInterval(failureCooldownInterval)
        }
    }

    // MARK: - Drossel (Async-Semaphore, FIFO)

    /// `true`, wenn ein Slot belegt wurde (Aufrufer MUSS `releaseSlot` rufen); `false`, wenn
    /// der Wartende abgebrochen wurde, BEVOR ein Slot übergeben war (dann KEIN `releaseSlot`).
    private func acquireSlot() async -> Bool {
        if activeLookups < maxConcurrentLookups {
            activeLookups += 1
            return true
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                // Schon vor dem Einreihen abgebrochen → gar nicht erst warten.
                if Task.isCancelled {
                    continuation.resume(returning: false)
                } else {
                    waiters.append((id, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
        // Kein Inkrement im Erfolgsfall: der Slot wurde in `releaseSlot` DIREKT übergeben —
        // würde der Freigebende dekrementieren, könnte ein Neuzugang den Platz vor dem
        // Wartenden greifen und das Limit risse (max + 1 gleichzeitige Lookups).
    }

    /// Nimmt einen abgebrochenen Wartenden aus der Schlange. Ist er nicht (mehr) enthalten,
    /// wurde ihm bereits ein Slot übergeben — dann resümiert `releaseSlot` mit `true` und der
    /// Aufrufer gibt den Slot regulär per `defer` wieder frei.
    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(returning: false)
    }

    private func releaseSlot() {
        if waiters.isEmpty {
            activeLookups -= 1
        } else {
            // Slot direkt an den ältesten Wartenden übergeben (activeLookups bleibt konstant).
            waiters.removeFirst().continuation.resume(returning: true)
        }
    }

    #if DEBUG
    /// Nur für Tests: aktuelle Länge der Warteschlange (belegt keine öffentliche API).
    var pendingWaiterCountForTesting: Int { waiters.count }
    #endif
}

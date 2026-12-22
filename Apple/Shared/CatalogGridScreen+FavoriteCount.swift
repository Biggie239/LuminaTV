import SwiftData
import SwiftUI
import IPTVModels
import IPTVMetadata
import IPTVSync

// B-908 P6-7c-2a (Plan §30.r.5.1 „Zähler“): Die Zahl der Zeile „Favoriten“ ist die Zahl der Einträge der Gruppenlesung
// (`titleFavoriteGroup`, Bedarf `.count`), gelesen auf einem Hintergrund-Repository und übernommen über `TitleFavoriteSettle`. Die Zahl
// ist ein gehaltener Wert (`TitleFavoriteHeld`): Sie wird nur gezeigt, solange Betriebsart, Schreib-Tor und Sperr-Epoche noch die sind,
// unter denen sie entstand. Es gibt keine eigene Verwerfungsfunktion, keinen `try?` und keine zweite Lesung.

/// Die Betriebsart, unter der eine Zahl gilt: Quelle, Art und das Schreib-Tor (mit Generation), unter dem **gebündelt** gezählt wurde.
/// `bundledUnder == nil` ist die **Basiszählung** (die sperrbewussten Basisleser, unabhängig von Betriebsart und Schreib-Tor). Die
/// Generation des Lese-Tors steht bewusst nicht im Schlüssel: Ihr Wechsel startet über den Auslöser einen neuen Lauf (`titleListTrigger`).
struct CatalogCountKey: Equatable {
    let sourceID: UUID?
    let kind: ChannelKind
    let bundledUnder: TitleGroupingReleaseGate.Snapshot?

    init(sourceID: UUID?, kind: ChannelKind, star: TitleStarMode?) {
        self.sourceID = sourceID
        self.kind = kind
        bundledUnder = star?.bundles == true ? star?.writeGate : nil
    }

    var base: CatalogCountKey { CatalogCountKey(sourceID: sourceID, kind: kind, star: nil) }
    var isBase: Bool { bundledUnder == nil }
}

/// Die angezeigte Zahl der Zeile: bis zu zwei gehaltene Werte. Die Zahl der Betriebsart (`titles`) hat Vorrang; bis sie da ist (oder wenn
/// ihre Lesung scheiterte), gilt die Basiszählung (`base`). Jede Übernahme setzt genau einen der beiden und leert den anderen.
struct CatalogCountState {
    typealias Held = TitleFavoriteHeld<CatalogCountKey, Int>
    private var titles: Held?
    private var base: Held?
    /// Für welchen **vollen** Auftrag (Basis samt Auslöser: Betriebsart, Lese-Tor-Generation, Sperrzähler, Katalogzähler und -generation;
    /// dazu Favoriten-Abdrücke, Ausblendungen, Heilung, Tick, Import, Quellbestand) die gehaltene Zahl gerechnet wurde. Die Anzeige hängt daran
    /// nicht (kein Flackern: der vorige Wert steht bis zum neuen Ergebnis); nach einem endgültigen Lesefehler gilt der Wert nur, solange der
    /// Auftrag noch **derselbe** ist (`isComputed(for:)`).
    private var subject: CatalogCountSubject?

    init() {}

    /// Ob die gehaltene Zahl für genau diesen vollen Auftrag gerechnet wurde.
    func isComputed(for current: CatalogCountSubject?) -> Bool { current != nil && subject == current }

    mutating func adopt(_ count: Int, key: CatalogCountKey, epoch: ContentLockEpoch, subject: CatalogCountSubject?) {
        let held = Held(key: key, builtFor: epoch, value: count)
        self.subject = subject
        if key.isBase { (titles, base) = (nil, held) } else { (titles, base) = (held, nil) }
    }

    mutating func clear() {
        (titles, base) = (nil, nil)
        subject = nil
    }

    /// Die Zahl von jetzt: Jugendschutz zuerst, dann der Schlüssel (`TitleFavoriteHeld`); `nil`, wenn nichts davon gilt.
    func shown(under now: CatalogCountKey, lockEpoch: ContentLockEpoch) -> Int? {
        if let count = titles?.value(under: now, lockEpoch: lockEpoch) { return count }
        return base?.value(under: now.base, lockEpoch: lockEpoch)
    }
}

/// Das Fachliche eines Zähllaufs: alles, was neben der Basis den Ladeschlüssel (`CatalogGroupLoadTaskID`) verändert.
struct CatalogCountScope: Equatable {
    let sourceIDs: [UUID]
    let importPresented: Bool
    /// Die Abdrücke der Favoritenzeilen (ID, Anker, Kennung, Datum), frisch aus dem Speicher; `nil` bei Lesefehler und nie gleich einem Wert.
    let favorites: [FavoriteRowSignature]?
    let hiddenGroupIDs: Set<UUID>
    let favoriteGroupIDs: Set<UUID>
    let healRevision: Int
    /// Zähler der Ausblendungs-/Favoriten-Kategorien-Saves: Ein zwischenzeitlicher Save ist ein anderer Auftrag, auch bei gleichen IDs.
    let hiddenTick: Int
}

/// **Die vorbereitete Zahl des Quellwechsels:** die Antwort der Gruppenlesung samt Stand, der Schlüssel der Vorbereitung und der fachliche
/// Auftrag. Sie wird erst durch `TitleFavoriteSettle.settle` (`validatePreparedCount`) übernommen; bis dahin ist sie nur ein Wert.
struct PreparedCount {
    let reading: TitleFavoriteGroupReading
    let key: CatalogCountKey
    let scope: CatalogCountScope
    /// Das Lese-Tor samt Generation und der Nutzerschalter, unter denen die Zahl gelesen wurde (vor der Lesung erfasst).
    let readMode: TitleListMode
    /// Die Katalog-Generation der Quelle vor der Lesung: Ein Katalog-Commit danach macht die Zahl ungültig.
    let catalogGeneration: Int
    /// Der Reparaturstand der Titelkennungen vor der Lesung (`TitleKeyRehealStand`): Ein Abschluss danach macht die Zahl ungültig.
    let healStand: Int
}

/// Der Schlüssel, gegen den eine vorbereitete Zahl übernommen wird: Anzeige-Schlüssel, fachlicher Auftrag und der Datenstand der Lesung.
struct PreparedCountKey: Equatable {
    let key: CatalogCountKey
    let scope: CatalogCountScope
    let readMode: TitleListMode
    let catalogGeneration: Int
    let healStand: Int
}

extension PreparedCount {
    /// Die Gruppenlesung der Vorbereitung (Bedarf `.count`). Ein Lesefehler heißt: keine Zahl (`nil`, die Ansicht zählt selbst); ein Abbruch wird
    /// weitergereicht. Die Antwort bleibt bis zur Übernahme in der Ansicht ein Wert (`validatePreparedCount`).
    nonisolated static func read(
        kind: ChannelKind, sourceID: UUID, cache: ChannelCacheRepository, locks: ContentLockScope, star: TitleStarMode
    ) async throws -> TitleFavoriteGroupReading? {
        let request = TitleFavoriteGroupRequest(sourceID: sourceID, kind: kind, locks: locks.snapshot, star: star, demand: .count)
        do {
            #if DEBUG
            try SourceSwitchPreparation.countFault?()
            #endif
            return try await cache.titleFavoriteGroup(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }
}

/// Das Flächenspezifische eines Laufs (`TitleFavoriteRun.extra`): das Fachliche, der Ladezähler der einen Wiederholung und die Lade-Generation
/// (ein neuerer Lauf ersetzt den älteren).
struct CatalogCountExtra: Equatable {
    let scope: CatalogCountScope
    let retryCount: Int
    let loadEpoch: Int
}

/// Der fachliche Auftrag der Wiederholung: Basis und Fachliches, **ohne** Ladezähler und Lade-Generation.
struct CatalogCountSubject: Equatable {
    let basis: TitleFavoriteBasis
    let scope: CatalogCountScope
}

typealias CatalogCountRun = TitleFavoriteRun<CatalogCountExtra>

/// Was ein Zähllauf der Ladung übergibt.
enum CatalogCountResolution {
    /// Die Zahl gilt: `isBase` für die Basiszählung (ohne Betriebsart oder Rückfall).
    case counted(Int, isBase: Bool)
    /// Auch die Basislesung scheiterte: Die Kategorien gelten, die gezeigte Zahl bleibt, wie sie ist.
    case unchanged
    /// Verworfen oder wiederholt: nichts übernehmen.
    case skip
}

extension CatalogGroupContent {
    // MARK: - Auslöser, Basis, Lauf

    /// **Der Auslöser der Zahl:** Betriebsart, Katalogzähler und Katalog-Generation, `nil` ohne Betriebsart und für Live. Die beiden Wecker
    /// stoßen nur das Neuzeichnen an; der Wert kommt aus `TitleListMode.current`.
    var titleListTrigger: TitleListTrigger? {
        _ = observedGroupingSwitch
        #if DEBUG
        _ = observedDebugGate
        #endif
        guard kind != .live else { return nil }
        return TitleListTrigger.current(sourceID: activeSourceID, parentalControl: parentalControl, repair: .shared)
    }

    /// Das Schreib-Tor samt Generation. **Der Wecker (nur Debug):** Der Öffner zählt seine Generation in einer beobachtbaren Box; wer sie im
    /// `body` liest, wird bei einem Wechsel neu ausgewertet. Im Release-Build ist das Tor konstant.
    var countGate: TitleGroupingReleaseGate.Snapshot {
        #if DEBUG
        _ = TitleGroupingReleaseGate.debugWriteWake.generation
        if let gate = probeHooks?.writeGate { return gate() }
        #endif
        return TitleGroupingReleaseGate.snapshot
    }

    private func currentBasis() -> TitleFavoriteBasis? {
        TitleFavoriteBasis.current(sourceID: activeSourceID, kind: kind, parentalControl: parentalControl, gate: { countGate })
    }

    /// Das Fachliche von jetzt, bei jedem Aufruf synchron gelesen.
    func currentCountScope() -> CatalogCountScope {
        CatalogCountScope(
            sourceIDs: sources.map(\.id), importPresented: importController.isPresented, favorites: freshFavoriteSignatures(),
            hiddenGroupIDs: Set(hiddenGroups.map(\.id)), favoriteGroupIDs: Set(favoriteGroups.map(\.id)),
            healRevision: kind == .series ? seriesHealRevision : 0, hiddenTick: countHiddenTick
        )
    }

    /// Die Favoritenzeilen von jetzt aus dem Speicher des Hauptkontexts (nicht aus dem `@Query`, der dem Speichern hinterherläuft).
    private func freshFavoriteSignatures() -> [FavoriteRowSignature]? {
        guard let sourceID = activeSourceID else { return nil }
        let kindRaw = kind.rawValue
        let rows = try? modelContext.fetch(FetchDescriptor<FavoriteChannel>(
            predicate: #Predicate { $0.kindRawValue == kindRaw && $0.sourceID == sourceID }
        ))
        return rows.map(FavoriteRowSignature.signatures)
    }

    private func currentCountExtra() -> CatalogCountExtra {
        CatalogCountExtra(scope: currentCountScope(), retryCount: countRetryCount, loadEpoch: loadEpoch)
    }

    func countRun(lockEpoch: ContentLockEpoch) -> CatalogCountRun? {
        currentBasis().map { CatalogCountRun(basis: $0, extra: currentCountExtra(), lockEpoch: lockEpoch) }
    }

    /// Die Betriebsart, unter der die Zeile jetzt zählen würde. Entspricht der Basis eines Laufs (`TitleFavoriteBasis.star`), aber ohne den
    /// Katalogzähler: Ein Katalog-Commit allein macht die gezeigte Zahl nicht unsichtbar (seine Ladung kommt über die Lese-Epoche).
    var countKey: CatalogCountKey {
        _ = observedGroupingSwitch
        let mode = TitleListMode.current
        let star = kind != .live && mode.isGrouping ? TitleStarMode(mode: mode, writeGate: countGate) : nil
        return CatalogCountKey(sourceID: activeSourceID, kind: kind, star: star)
    }

    /// Die Zahl, die die Zeile zeigt (`nil`: nichts davon gilt, Ladezustand).
    var shownCount: Int? {
        // Bis zum ersten Lauf ist die vorbereitete Zahl nur ein Wert: Sie wird gezeigt, wenn `settle` sie übernähme, sonst nie.
        if let prepared = preparedCount { return preparedOutcome(prepared) }
        return counts.shown(under: countKey, lockEpoch: parentalControl.lockEpoch)
    }

    var favoriteCount: Int { shownCount ?? 0 }

    // MARK: - Lesen und Übernehmen

    /// Die Größen von jetzt für die Übernahme, bei jedem Aufruf frisch gelesen.
    private func settleNow() -> TitleFavoriteSettle.Now<CatalogCountRun.Key?> {
        TitleFavoriteSettle.Now(
            key: { currentBasis().map { CatalogCountRun.Key(basis: $0, extra: currentCountExtra()) } },
            lockEpoch: { parentalControl.lockEpoch },
            mark: { activeSourceID.flatMap(freshHiddenMark) }
        )
    }

    /// Die Ausblendungsmarke von jetzt über den Schlüsselbauer der Lesung; `nil` bei Abruffehler.
    private func freshHiddenMark(_ sourceID: UUID) -> Set<HiddenGroupKey>? {
        #if DEBUG
        if let read = probeHooks?.markRead { return TitleListHiddenMark.fresh(sourceID: sourceID, in: modelContext, read: read) }
        #endif
        return TitleListHiddenMark.fresh(sourceID: sourceID, in: modelContext)
    }

    /// **Die eine Gruppenlesung** (`.count`) auf einem Hintergrund-Repository, als `Result`: Der Fehler geht ungeprüft an `TitleFavoriteSettle`.
    private func readCount(_ run: CatalogCountRun, star: TitleStarMode) async -> Result<TitleFavoriteGroupReading, any Error> {
        let request = TitleFavoriteGroupRequest(
            sourceID: run.basis.sourceID, kind: run.basis.kind, locks: run.lockEpoch.snapshot, star: star, demand: .count
        )
        #if DEBUG
        if let hook = probeHooks?.groupRead {
            do { if let reading = try await hook(request) { return .success(reading) } } catch { return .failure(error) }
        }
        #endif
        let cache = await ChannelCacheRepository.makeBackground(modelContainer: modelContext.container)
        do { return .success(try await cache.titleFavoriteGroup(request)) } catch { return .failure(error) }
    }

    /// Der Zähllauf. Jede Antwort geht durch `TitleFavoriteSettle` (30.r.5): Abbruch, Sperr-Epoche, Schlüssel, Fehler, ungebündelt, Marke.
    /// Marke abweichend: **einmal** eine Wiederholung (Ladezähler +1, Nachfolger im Ladeschlüssel), danach die Basislesung.
    func resolveCount(_ run: CatalogCountRun) async -> CatalogCountResolution {
        let result = await readCount(run, star: run.basis.star)
        #if DEBUG
        await probeHooks?.afterRead?()
        #endif
        let subject = CatalogCountSubject(basis: run.basis, scope: run.extra.scope)
        var retry = countRetry
        let outcome = TitleFavoriteSettle.settle(
            result, runKey: run.key, runEpoch: run.lockEpoch, fach: subject, now: settleNow(), retry: &retry, map: \.count
        )
        // Nur ein aktueller Lauf schreibt den Wiederholungszustand zurück; ein verworfener lässt ihn unberührt.
        if case .discard = outcome {} else { countRetry = retry }
        switch outcome {
        case .adopt(let count):
            notifyCountFinished(.adopted(count))
            return .counted(count, isBase: run.basis.trigger == nil)
        case .retry:
            countRetryCount += 1
            notifyCountFinished(.discarded(.retry))
            return .skip
        case .discard(let reason):
            notifyCountFinished(.discarded(FavoritesDiscard(reason)))
            return .skip
        case .needsBase:
            return await resolveBase(run)
        }
    }

    /// Der Rückfall: **genau eine** Lesung mit `star = .base`. Nach dem zweiten `await` gelten Abbruch, Sperr-Epoche und Schlüssel erneut
    /// (`settleBase`); ein zweiter Lesefehler setzt keine Zahl und keinen Nachfolger.
    private func resolveBase(_ run: CatalogCountRun) async -> CatalogCountResolution {
        let result = await readCount(run, star: .base(run.basis.writeGate))
        #if DEBUG
        await probeHooks?.afterFallback?()
        #endif
        switch TitleFavoriteSettle.settleBase(result, runKey: run.key, runEpoch: run.lockEpoch, now: settleNow(), map: \.count) {
        case .adopt(let count):
            notifyCountFinished(.fallback(count))
            return .counted(count, isBase: true)
        case .discard(.baseFailed), .needsBase, .retry:
            notifyCountFinished(.discarded(.baseFailed))
            return .unchanged
        case .discard(let reason):
            notifyCountFinished(.discarded(FavoritesDiscard(reason)))
            return .skip
        }
    }

    /// Übernimmt die Zahl eines Laufs; die vorbereitete Erfassung gilt danach für nichts mehr (die Zahl gehört zu dieser Ladung).
    func adoptCount(_ count: Int, isBase: Bool, run: CatalogCountRun) {
        let star: TitleStarMode? = isBase ? nil : run.basis.star
        counts.adopt(
            count, key: CatalogCountKey(sourceID: run.basis.sourceID, kind: run.basis.kind, star: star), epoch: run.lockEpoch,
            subject: CatalogCountSubject(basis: run.basis, scope: run.extra.scope)
        )
        preparedIdentity = nil
        preparedCount = nil
    }

    /// Auch die Basislesung scheiterte: Die gehaltene Zahl bleibt nur, wenn sie für den **jetzt** gültigen fachlichen Auftrag gerechnet wurde
    /// (sonst zeigte die Zeile auf Dauer eine Zahl, die der Änderung davor nicht mehr entspricht); andernfalls der leere Basiszustand. Der
    /// nächste echte Auslöser liest neu.
    func keepCountAfterFailure() {
        let now = currentBasis().map { CatalogCountSubject(basis: $0, scope: currentCountScope()) }
        if !counts.isComputed(for: now) { counts.clear() }
    }

    /// Die vorbereitete Zahl von jetzt, geprüft durch `TitleFavoriteSettle.settle` (reine Prüfung, setzt nichts): Abbruch, Sperr-Epoche, Schlüssel
    /// (Anzeige-Schlüssel, fachlicher Auftrag, Lese-Tor samt Generation, Katalog-Generation), Ausblendungsmarke. Eine abweichende Marke wiederholt
    /// nicht, sie lädt.
    private func preparedOutcome(_ prepared: PreparedCount) -> Int? {
        guard let epoch = preparedLockEpoch else { return nil }
        let runKey = PreparedCountKey(
            key: prepared.key, scope: prepared.scope, readMode: prepared.readMode, catalogGeneration: prepared.catalogGeneration,
            healStand: prepared.healStand
        )
        var retry = TitleFavoriteRetry<CatalogCountScope>()
        let now = TitleFavoriteSettle.Now(
            key: {
                PreparedCountKey(
                    key: countKey, scope: currentCountScope(), readMode: TitleListMode.current,
                    catalogGeneration: activeSourceID.map { DetailCatalogGeneration.shared.current(for: $0) } ?? 0,
                    healStand: TitleKeyRehealStand.shared.stand(for: activeSourceID)
                )
            },
            lockEpoch: { parentalControl.lockEpoch },
            mark: { activeSourceID.flatMap(freshHiddenMark) }
        )
        let outcome = TitleFavoriteSettle.settle(
            .success(prepared.reading), runKey: runKey, runEpoch: epoch, fach: prepared.scope, now: now, retry: &retry, map: \.count
        )
        if case .adopt(let count) = outcome { return count }
        return nil
    }

    /// **Die Übernahme der vorbereiteten Zahl** beim ersten Lauf: Die Vorbereitung (Zahl **und** Identität) wird dabei **einmal** verbraucht. Nur
    /// bei erfolgreicher Prüfung wird sie zur gehaltenen Zahl (und die vorbereitete Liste bleibt); sonst zählt die Ansicht selbst. Später prüft
    /// jeder Lauf nur seinen eigenen Auftrag.
    func validatePreparedCount() -> Bool {
        defer { preparedCount = nil }
        guard let prepared = preparedCount, let epoch = preparedLockEpoch, let count = preparedOutcome(prepared) else { return false }
        counts.adopt(
            count, key: prepared.key, epoch: epoch, subject: currentBasis().map { CatalogCountSubject(basis: $0, scope: prepared.scope) }
        )
        return true
    }
}

import Foundation
import IPTVModels

/// Zuordnung Katalogzeile → TMDB, Cache zuerst (B-902, Plan 4) — **nicht verdrahtet** bis PR 4a.
/// Cache- und Rückfalllogik steht nur hier.
///
/// **Reihenfolge, je Identität genau eine Entscheidung:**
/// 1. **Cache** über die eine Leseregel des `TMDBTitleStore`.
/// 2. **Anbieter-Kennung direkt:** `providerTMDBID` *ist* die TMDB-Nummer; ein Aufruf liefert das
///    Werk (es gibt keinen Umweg über eine Fremdnummer). Antwortet TMDB mit „nicht gefunden",
///    gilt die Kennung für die Sitzung als zurückgewiesen (`onRejectedProviderKey`) und es geht
///    mit der Identität **ohne** Kennung weiter. Die Medienart kann nicht abweichen: Film- und
///    Serienabruf sind getrennte Endpunkte.
/// 3. **Titel und Jahr** über `search/movie|tv` mit `TitleMatch`. Welche Treffer angenommen
///    werden, bleibt wie bisher; ob TMDB damit Anbieterdaten verdrängt, sagt die Güte. Findet die
///    Suche in der Gerätesprache nichts und trägt der Katalogname ein fremdes Sprachpräfix
///    („DE - Zurück in die Zukunft“ auf einem englischen Gerät), folgt **eine** Zweitsuche in der
///    Präfixsprache (B-923): Von ihrem Treffer wird nur die Werknummer übernommen, die Daten kommen
///    danach in der Gerätesprache.
///
/// **Fehler werden nie als „kein Treffer" gecacht und nie so gemeldet.** Netz-, Drossel-, 401- und
/// Formatfehler werden geworfen; der Cache wird nur bei Erfolg beschrieben. Ein 401 geht über
/// `TMDBAccess` an den Abholweg. Ein Abbruch bleibt ein Abbruch und wird vor jedem Netzaufruf
/// geprüft.
struct TMDBLookup: Sendable {
    /// Der Zugang entsteht **erst beim Netzversuch** — nach dem Blick in den Cache. Gespeicherte
    /// TMDB-Daten erscheinen deshalb auch ohne Zugangsmittel und offline (Zielbild 1). Fehlt der
    /// Zugang, wirft der Netzversuch `TMDBError.unauthorized`, ohne dass etwas gemeldet wird —
    /// es gibt keinen Schlüssel, den jemand zurückweisen könnte.
    private let makeAccess: @Sendable () -> TMDBAccess?
    let store: TMDBTitleStore
    let language: MetadataContentLanguage

    init(access: TMDBAccess, store: TMDBTitleStore) {
        self.init(makeAccess: { access }, store: store, language: access.language)
    }

    init(
        makeAccess: @escaping @Sendable () -> TMDBAccess?, store: TMDBTitleStore,
        language: MetadataContentLanguage = .current
    ) {
        self.makeAccess = makeAccess
        self.store = store
        self.language = language
    }

    private func requireAccess() throws -> TMDBAccess {
        guard let access = makeAccess() else { throw TMDBError.unauthorized }
        // Die Sprache des Lookups ist maßgeblich (sie steuert auch die Veraltung gespeicherter Zeilen):
        // Ein Zugang in anderer Sprache würde sonst eine Zeile in der falschen Sprache speichern, die der
        // Lookup sofort wieder als veraltet läse.
        return access.withLanguage(language)
    }

    /// Ergebnis eines Durchlaufs.
    struct Resolution: Sendable, Equatable {
        let details: TMDBTitleDetails?
        /// Güte der Verbindung zwischen **diesem** Katalogeintrag und `details`; `nil` ohne Treffer.
        let quality: TMDBMatchQuality?
        /// Reiche Angaben, falls in diesem Durchlauf der Detailabruf lief. Gespeichert werden sie
        /// vom Aufrufer (`storeRichDetail`), weil die Bindung an die Quelle (`sourceID`) dort liegt.
        let rich: TMDBRichDetail?
        /// Gesetzt, wenn TMDB die Kennung des Anbieters nicht kennt — auch dann, wenn das Werk
        /// danach über den Namen gefunden wurde.
        let rejectedProviderKey: EnrichmentIdentity.ProviderKey?
        /// Gesetzt, wenn eine gespeicherte Teil-Zeile vervollständigt werden sollte und das
        /// Nachladen scheiterte (kein Zugang, offline, gedrosselt). `details` ist dann die
        /// gespeicherte Teil-Zeile: Bilder und Texte stehen trotzdem zur Verfügung (Zielbild 1).
        var completionError: TMDBError?
        /// Die Identität, mit der der Durchlauf wirklich gelesen, gesucht und bewertet hat — nach einer
        /// Rückweisung der Kennung ohne sie. Die Güte (`quality`) gilt für **diese** Identität; wer später nachliest
        /// (Fassade nach einem Ergänzungsabruf), muss sie verwenden. `nil`, wo der Durchlauf sie nicht angibt.
        var effectiveIdentity: EnrichmentIdentity?
        /// Nummern, die TMDB in diesem Durchlauf mit 404 beantwortet hat. Nie ein Treffer, nie ein Rückfall.
        var deadTMDBIDs = Set<Int>()
    }

    /// - Parameters:
    ///   - identity: die Katalogzeile (Rohname, Medienart, Kennung).
    ///   - detailTitle: der Panel-Titel der Detailseite, falls er vom Katalognamen abweicht. Ergibt
    ///     den Hauptschlüssel; der Katalogname wird zum Zweitnamen.
    ///   - year: Panel-Jahr der Detailseite. Ohne Angabe gilt das Jahr im Titel.
    ///   - requiresFullDetails: Detailseite — eine Teil-Zeile genügt nicht und wird über ihre
    ///     bekannte `tmdbID` vervollständigt, ohne erneut zu suchen.
    ///   - onRejectedProviderKey: wird in dem Augenblick gerufen, in dem die Kennung als unbekannt
    ///     feststeht — vor der Folgesuche (sonst ginge der Befund bei
    ///     einem Abbruch der Titelsuche verloren).
    func resolve(
        _ identity: EnrichmentIdentity,
        detailTitle: String? = nil,
        year: Int? = nil,
        requiresFullDetails: Bool = false,
        onRejectedProviderKey: (@Sendable (EnrichmentIdentity.ProviderKey) async -> Void)? = nil
    ) async throws -> Resolution {
        let request = Request(identity: identity, detailTitle: detailTitle, year: year, requiresFullDetails: requiresFullDetails)
        var run = Run(identity: identity, onRejected: onRejectedProviderKey)
        return try await resolve(&run, request: request)
    }

    /// Der Durchlauf selbst; `run` bleibt dem Aufrufer, damit er nach einem Fehler weiß, was entschieden war.
    private func resolve(_ run: inout Run, request: Request) async throws -> Resolution {
        var result = try await resolveSteps(&run, request: request)
        result.effectiveIdentity = run.effective
        result.deadTMDBIDs = run.deadTMDBIDs
        return result
    }

    private func resolveSteps(_ run: inout Run, request: Request) async throws -> Resolution {
        if let fromCache = try await resolveFromCache(&run, request: request) { return fromCache }
        if let byID = try await resolveByProviderID(&run, request: request) { return byID }

        // 3) Titel und Jahr. Scheitert die Suche und liegt eine Namens-Teilzeile als Rückfall bereit,
        //    kommt diese mit `completionError` zurück, statt die gespeicherten Daten zu verlieren.
        let found: Fetched?
        do {
            found = try await searchByTitle(request, run: &run)
        } catch let error as TMDBError {
            // Ein Abbruch liefert keinen Rückfall mit `completionError`, auch wenn der Fehler als Netzfehler kam.
            try Task.checkCancellation()
            // Eine eben mit 404 beantwortete Nummer ist kein Rückfall.
            guard let fallback = run.fallbackPartial, !run.deadTMDBIDs.contains(fallback.details.tmdbID) else {
                throw error
            }
            var partial = resolution(fallback, identity: run.effective, request: request, rejected: run.rejectedKey)
            partial.completionError = error
            return partial
        }
        guard let found else {
            if let fallback = run.fallbackPartial, !run.deadTMDBIDs.contains(fallback.details.tmdbID) {
                return resolution(fallback, identity: run.effective, request: request, rejected: run.rejectedKey)
            }
            return Resolution(details: nil, quality: nil, rich: nil, rejectedProviderKey: run.rejectedKey)
        }
        await remember(found.details, request: request)
        return resolution(found, identity: run.effective, request: request, rejected: run.rejectedKey)
    }

    /// Zustand eines Durchlaufs.
    private struct Run {
        let identity: EnrichmentIdentity
        let onRejected: (@Sendable (EnrichmentIdentity.ProviderKey) async -> Void)?
        var effective: EnrichmentIdentity
        var rejectedKey: EnrichmentIdentity.ProviderKey?
        /// Nummern, die TMDB in diesem Durchlauf mit 404 beantwortet hat. Eine Teil-Zeile kann
        /// unter Kennung **und** Namen liegen; ohne diese Menge fragte der Namens-Nachlauf dieselbe
        /// tote Nummer ein zweites Mal (Plan 10.3: zurückgewiesen = 3 Anfragen, mit Präfix-Zweitsuche 4 — B-923).
        var deadTMDBIDs = Set<Int>()
        var triedPartialByName = false
        /// Eine Namens-Teilzeile, die nach einer Zurückweisung der Kennung nicht mehr vervollständigt
        /// wird (Budget Plan 10.3: zurückgewiesen = 3 Anfragen, mit Präfix-Zweitsuche 4), aber als Rückfall bereitsteht.
        var fallbackPartial: Fetched?

        init(identity: EnrichmentIdentity, onRejected: (@Sendable (EnrichmentIdentity.ProviderKey) async -> Void)?) {
            self.identity = identity
            self.onRejected = onRejected
            effective = identity
        }

        /// Die Kennung gilt ab hier als zurückgewiesen; gemeldet wird sofort, vor jeder Folgesuche.
        mutating func reject() async {
            guard rejectedKey == nil, let key = identity.providerKey else { return }
            rejectedKey = key
            effective = identity.droppingProviderID
            await onRejected?(key)
        }
    }

    /// 1) Cache — mit Kennung die Zeile der Kennung, ohne die neueste Namenszeile. Nach einer
    /// Zurückweisung wird unter dem Namen nachgelesen. Eine Teil-Zeile, die volle Details braucht,
    /// wird über ihre `tmdbID` vervollständigt; scheitert das ohne 404, kommt die Teil-Zeile mit
    /// `completionError` zurück.
    private func resolveFromCache(_ run: inout Run, request: Request) async throws -> Resolution? {
        while let hit = try? await store.cached(run.effective, nameKey: request.searchKey, contentLanguage: language),
              !run.deadTMDBIDs.contains(hit.tmdbID) {
            if hit.hasFullDetails || !request.requiresFullDetails {
                await attachNameIfReadByID(hit, identity: run.effective, request: request)
                return resolution(Fetched(details: hit, rich: nil), identity: run.effective, request: request, rejected: run.rejectedKey)
            }
            // Nach einer Zurückweisung der Kennung wird eine Namens-Teilzeile nicht vervollständigt —
            // das wäre eine vierte Anfrage (Plan 10.3). Sie bleibt Rückfall.
            if run.rejectedKey != nil {
                run.fallbackPartial = Fetched(details: hit, rich: nil)
                return nil
            }
            do {
                let full = try await completeFullDetails(of: hit, request: request)
                return resolution(full, identity: run.effective, request: request, rejected: run.rejectedKey)
            } catch TMDBError.notFound {
                // Ein Abbruch vermerkt weder eine tote Nummer noch eine zurückgewiesene Kennung (R1).
                try Task.checkCancellation()
                // Kam die tote Nummer über die Kennung, ist die Kennung zurückgewiesen; kam sie über
                // den Namen, wird frisch gesucht.
                run.deadTMDBIDs.insert(hit.tmdbID)
                guard run.effective.providerTMDBID != nil else {
                    run.triedPartialByName = true
                    return nil
                }
                await run.reject()
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as TMDBError {
                try Task.checkCancellation()
                var partial = resolution(
                    Fetched(details: hit, rich: nil), identity: run.effective, request: request, rejected: run.rejectedKey
                )
                partial.completionError = error
                return partial
            }
        }
        return nil
    }

    /// 2) Anbieter-Kennung direkt (nur, solange sie nicht zurückgewiesen ist).
    private func resolveByProviderID(_ run: inout Run, request: Request) async throws -> Resolution? {
        guard let providerID = run.effective.providerTMDBID, !run.deadTMDBIDs.contains(providerID) else { return nil }
        try Task.checkCancellation()
        let access = try requireAccess()
        do {
            let fetched = try await fetch(tmdbID: providerID, mediaType: run.identity.mediaType, request: request, access: access)
            // Nach dem Rücklauf, vor dem Speichern (R1).
            try Task.checkCancellation()
            await remember(fetched.details, request: request)
            return resolution(fetched, identity: run.effective, request: request, rejected: nil)
        } catch TMDBError.notFound {
            try Task.checkCancellation()
            run.deadTMDBIDs.insert(providerID)
            await run.reject()
            // Danach der Namens-Cache: Eine Vollzeile (oder für die Kachel jede Zeile) gilt sofort.
            // Eine Teil-Zeile wird hier **nicht** vervollständigt — das wäre eine vierte Anfrage
            //  —, sondern als Rückfall gehalten, falls die Suche scheitert.
            guard !run.triedPartialByName,
                  let hit = try? await store.cached(run.effective, nameKey: request.searchKey, contentLanguage: language),
                  !run.deadTMDBIDs.contains(hit.tmdbID) else { return nil }
            if hit.hasFullDetails || !request.requiresFullDetails {
                return resolution(Fetched(details: hit, rich: nil), identity: run.effective, request: request, rejected: run.rejectedKey)
            }
            run.fallbackPartial = Fetched(details: hit, rich: nil)
            return nil
        }
    }

    // MARK: - Cache

    /// Nur ein bereits gespeicherter Treffer, ohne Zugang, Netz oder Schreibvorgang — auch eine
    /// Teil-Zeile (`hasFullDetails == false`): Ihre Bilder und Texte gelten offline genauso
    /// (Zielbild 1). Die Detailseite zeigt so ein bekanntes Bild gleich mit ihrem ersten Zustand.
    func cachedDetails(
        _ identity: EnrichmentIdentity, detailTitle: String? = nil, year: Int? = nil
    ) async -> TMDBMatch? {
        let request = Request(identity: identity, detailTitle: detailTitle, year: year, requiresFullDetails: false)
        guard let hit = try? await store.cached(identity, nameKey: request.searchKey, contentLanguage: language) else {
            return nil
        }
        return TMDBMatch(
            details: hit,
            quality: TMDBMatchQuality.evaluate(identity: identity, catalogYear: request.catalogYear, details: hit)
        )
    }

    /// Zeilen, die über die Kennung kamen, sind unter diesem Namen noch nicht auffindbar.
    private func attachNameIfReadByID(_ hit: TMDBTitleDetails, identity: EnrichmentIdentity, request: Request) async {
        guard identity.providerTMDBID != nil else { return }
        try? await store.attachSearchKey(
            tmdbID: hit.tmdbID, mediaType: hit.mediaType,
            searchKey: request.searchKey, alternateSearchKey: request.alternateSearchKey
        )
    }

    /// Vervollständigt eine gespeicherte Teil-Zeile über ihre bekannte `tmdbID`, ohne erneut zu suchen.
    private func completeFullDetails(of hit: TMDBTitleDetails, request: Request) async throws -> Fetched {
        try Task.checkCancellation()
        let access = try requireAccess()
        let full = try await access.perform { try await $0.fullDetails(id: hit.tmdbID, mediaType: hit.mediaType) }
        // Nach dem Rücklauf, vor dem Speichern (R1).
        try Task.checkCancellation()
        await remember(full.details, request: request)
        return Fetched(details: full.details, rich: full.rich)
    }

    /// Cache-Schreibfehler sind kein Grund, den frisch geladenen Treffer zu verwerfen.
    private func remember(_ details: TMDBTitleDetails, request: Request) async {
        try? await store.store(details, searchKey: request.searchKey, alternateSearchKey: request.alternateSearchKey)
    }

    // MARK: - Netz

    private func fetch(tmdbID: Int, mediaType: TitleMediaType, request: Request, access: TMDBAccess) async throws -> Fetched {
        if request.requiresFullDetails {
            let full = try await access.perform { try await $0.fullDetails(id: tmdbID, mediaType: mediaType) }
            return Fetched(details: full.details, rich: full.rich)
        }
        let details = try await access.perform { try await $0.details(id: tmdbID, mediaType: mediaType) }
        return Fetched(details: details, rich: nil)
    }

    /// Nummern, die TMDB in diesem Durchlauf mit 404 beantwortet hat, werden nicht erneut gewählt;
    /// eine 404 auf den Detailabruf des Treffers wird in `run` vermerkt (R4).
    private func searchByTitle(_ request: Request, run: inout Run) async throws -> Fetched? {
        let dead = run.deadTMDBIDs
        let rawTitle = request.detailTitle ?? request.identity.title
        let cleaned = TitleSanitizer.cleaned(rawTitle)
        guard !cleaned.isEmpty else { return nil }
        let mediaType = request.identity.mediaType

        // Abbruch VOR der Suche prüfen: Ein weggescrollter Aufrufer hat sein `.cancelled` schon
        // beim Cache-Read gemeldet — die Suche würde nur ein zweites liefern.
        try Task.checkCancellation()
        let access = try requireAccess()
        let hits = try await access.perform {
            // Ohne Jahresfilter beim Server: Er schnitte ±1-Treffer ab (Anbieter 2020, Erstausstrahlung
            // 2019), bevor Matcher und Güte sie sehen. Das Jahr wählt lokal.
            try await $0.search(title: cleaned, mediaType: mediaType, year: nil)
        }
        // Nach dem Rücklauf, vor der Trefferauswahl: Eine leere Antwort wäre sonst ein Fehltreffer (R1).
        try Task.checkCancellation()
        guard let hit = TitleMatch.best(query: cleaned, year: request.catalogYear, in: hits.filter { !dead.contains($0.id) }) else {
            // B-923: Kein Treffer in der Gerätesprache — trägt der Name ein fremdes Sprachpräfix,
            // gibt es genau eine Zweitsuche in dieser Sprache.
            return try await searchInPrefixLanguage(request, cleaned: cleaned, run: &run, access: access)
        }
        if request.requiresFullDetails {
            try Task.checkCancellation()
            return try await fetchRecordingDeadID(hit.id, request: request, run: &run, access: access)
        }
        // Der Suchtreffer trägt alles, was die Kachel braucht — kein zweiter Abruf.
        return Fetched(details: partialDetails(from: hit, language: access.language), rich: nil)
    }

    private func partialDetails(from hit: TMDBSearchHit, language: MetadataContentLanguage) -> TMDBTitleDetails {
        TMDBTitleDetails(
            tmdbID: hit.id, mediaType: hit.mediaType,
            posterURL: hit.posterURL, backdropURL: hit.backdropURL,
            plotDeu: language == .german ? hit.overview : nil,
            plotEng: language == .english ? hit.overview : nil,
            year: hit.year, rating: hit.rating, voteCount: hit.voteCount,
            matchedTitle: hit.translatedTitle(language), matchedOriginalTitle: hit.originalTitle,
            hasFullDetails: false, artworkLanguage: language.rawValue
        )
    }

    // MARK: - Hilfen

    private func resolution(
        _ fetched: Fetched, identity: EnrichmentIdentity, request: Request,
        rejected: EnrichmentIdentity.ProviderKey?
    ) -> Resolution {
        Resolution(
            details: fetched.details,
            quality: TMDBMatchQuality.evaluate(identity: identity, catalogYear: request.catalogYear, details: fetched.details),
            rich: fetched.rich,
            rejectedProviderKey: rejected
        )
    }

    private struct Fetched: Sendable {
        let details: TMDBTitleDetails
        let rich: TMDBRichDetail?
    }

    private struct Request: Sendable {
        let identity: EnrichmentIdentity
        let detailTitle: String?
        let year: Int?
        let requiresFullDetails: Bool

        /// Jahr des Katalogeintrags: Panel-Jahr, sonst das Jahr im Titel.
        var catalogYear: Int? {
            TMDBLookup.catalogYear(identity: identity, detailTitle: detailTitle, year: year)
        }

        /// Hauptschlüssel: Detail-Name (sonst Katalogname) **mit dem angegebenen Jahr**. Derselbe
        /// Schlüssel wird gelesen und geschrieben (Dune 1984 gegen 2021).
        var searchKey: String {
            TitleSearchKey.make(title: detailTitle ?? identity.title, mediaType: identity.mediaType, year: year)
                ?? identity.searchKey
        }

        var alternateSearchKey: String? {
            searchKey == identity.searchKey ? nil : identity.searchKey
        }
    }
}

// MARK: - Detailseite (B-902 PR 5a)

extension TMDBLookup {
    /// Ergebnis für die Detailseite: der Lookup bleibt **allein zuständig** für die Wahl von Treffer, bestätigtem
    /// Fehltreffer und zulässigem Rückfall — die Fassade leitet nichts davon selbst ab.
    struct DetailResolution: Sendable {
        /// Treffer oder bestätigter Fehltreffer (`details == nil`); `nil`, wenn der Durchlauf an einem Fehler endete.
        let resolution: Resolution?
        /// Bei einem Fehler: der gespeicherte Stand, der nach den Regeln des Lookups zulässig bleibt (mit
        /// `completionError`) — nie eine Zeile, deren Nummer in diesem Durchlauf 404 lieferte. `nil` ohne.
        let fallback: Resolution?
    }

    /// Wie `resolve`, aber ein Fehler (außer Abbruch) wird nicht geworfen, sondern als `DetailResolution` mit
    /// dem zulässigen Rückfall geliefert — und die Detailseite bekommt ihre reichen Angaben **im selben
    /// Durchlauf**: Liegt nur eine vollständige Werkzeile ohne gültige reiche Angaben im Speicher, holt der
    /// Lookup sie mit **einem** zusätzlichen Detailabruf nach.
    ///
    /// **Anfragebudget (höchstens 5):** Die Auflösung braucht höchstens 4 Anfragen (Plan 10.3; die vierte nur im Fall der Präfix-Zweitsuche, B-923). Der
    /// Ergänzungsabruf entsteht nur nach einem reinen Speichertreffer und höchstens **einmal** je Durchlauf. Eine
    /// 404 darauf gilt wie jede 404 eines Detailabrufs: Die Nummer ist tot, eine aus der Kennung stammende
    /// Kennung gilt als zurückgewiesen (`onRejectedProviderKey`), und die Auflösung läuft über Name und Suche
    /// weiter. Ein weiterer Ergänzungsabruf findet dort nicht mehr statt — ein Speichertreffer ohne reiche
    /// Angaben bleibt dann ohne sie (nie fertig, der nächste Besuch holt sie nach).
    ///
    /// - Parameters:
    ///   - sourceID: bindet die Gültigkeit der reichen Angaben an die Aktualisierung der Quelle.
    ///   - now: Zeitpunkt der Gültigkeitsprüfung der reichen Angaben.
    func resolveForDetail(
        _ identity: EnrichmentIdentity,
        detailTitle: String? = nil,
        year: Int? = nil,
        sourceID: UUID? = nil,
        now: Date = Date(),
        onRejectedProviderKey: (@Sendable (EnrichmentIdentity.ProviderKey) async -> Void)? = nil
    ) async throws -> DetailResolution {
        let request = Request(identity: identity, detailTitle: detailTitle, year: year, requiresFullDetails: true)
        var run = Run(identity: identity, onRejected: onRejectedProviderKey)
        var supplementUsed = false
        do {
            while true {
                let result = try await resolve(&run, request: request)
                guard !supplementUsed, let details = result.details, details.hasFullDetails,
                      result.rich == nil, result.completionError == nil,
                      (try? await store.cachedRichDetail(
                          tmdbID: details.tmdbID, mediaType: details.mediaType, sourceID: sourceID, now: now
                      )) == nil else {
                    return DetailResolution(resolution: result, fallback: nil)
                }
                supplementUsed = true
                switch try await supplement(details, request: request, run: &run) {
                case .done(let supplemented): return DetailResolution(resolution: supplemented ?? result, fallback: nil)
                case .dead: continue
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Ein als Netzfehler gemeldeter Abbruch bleibt ein Abbruch.
            try Task.checkCancellation()
            return DetailResolution(resolution: nil, fallback: await permissibleFallback(run, request: request, error: error))
        }
    }

    private enum Supplement {
        /// Der Abruf ist erledigt: mit Ergebnis (neue Zeile samt reichen Angaben) oder ohne (kein Zugang, Fehler).
        case done(Resolution?)
        /// TMDB kannte die Nummer nicht mehr: Sie ist vermerkt, die Auflösung läuft weiter.
        case dead
    }

    /// Der eine Ergänzungsabruf. Nur eine 404 verändert die Auflösung; jeder andere Fehler lässt den gespeicherten
    /// Stand unverändert stehen (der Zugang meldet ein 401 selbst).
    private func supplement(_ details: TMDBTitleDetails, request: Request, run: inout Run) async throws -> Supplement {
        guard let access = makeAccess()?.withLanguage(language) else { return .done(nil) }
        try Task.checkCancellation()
        do {
            let full = try await access.perform { try await $0.fullDetails(id: details.tmdbID, mediaType: details.mediaType) }
            try Task.checkCancellation()
            await remember(full.details, request: request)
            var result = resolution(
                Fetched(details: full.details, rich: full.rich), identity: run.effective, request: request,
                rejected: run.rejectedKey
            )
            result.effectiveIdentity = run.effective
            result.deadTMDBIDs = run.deadTMDBIDs
            return .done(result)
        } catch TMDBError.notFound {
            try Task.checkCancellation()
            run.deadTMDBIDs.insert(details.tmdbID)
            if run.effective.providerTMDBID == details.tmdbID {
                await run.reject()
            } else {
                run.triedPartialByName = true
            }
            run.fallbackPartial = nil
            return .dead
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return .done(nil)
        }
    }

    /// Der gespeicherte Stand, der nach einem Fehler bleiben darf: die vorgemerkte Namens-Teilzeile oder, was
    /// der Cache unter der wirksamen Identität hält — nie eine tote Nummer.
    private func permissibleFallback(_ run: Run, request: Request, error: any Error) async -> Resolution? {
        let stored: TMDBTitleDetails?
        if let partial = run.fallbackPartial {
            stored = partial.details
        } else {
            stored = try? await store.cached(run.effective, nameKey: request.searchKey, contentLanguage: language)
        }
        guard let stored, !run.deadTMDBIDs.contains(stored.tmdbID) else { return nil }
        var result = resolution(Fetched(details: stored, rich: nil), identity: run.effective, request: request, rejected: run.rejectedKey)
        result.completionError = (error as? TMDBError) ?? .badResponse
        result.effectiveIdentity = run.effective
        result.deadTMDBIDs = run.deadTMDBIDs
        return result
    }

    /// Jahr des Katalogeintrags (Panel-Jahr, sonst das Jahr im Titel) — dieselbe Regel für Lookup und Fassade.
    static func catalogYear(identity: EnrichmentIdentity, detailTitle: String?, year: Int?) -> Int? {
        year ?? TitleSanitizer.yearHint(detailTitle ?? identity.title)
    }
}

// MARK: - Zweitsuche in der Präfixsprache (B-923)

extension TMDBLookup {
    /// Zweitsuche in der Präfixsprache (B-923, Plan 2.4). **Übernommen wird nur die Werknummer:**
    /// Ein Treffer dieser Suche trägt Texte und Bilder in der Präfixsprache und gelangt nie in
    /// `partialDetails(from:language:)` oder den Speicher. Die Daten kommen danach über `fetch` in
    /// der Gerätesprache. Fehler der Zweitsuche und des Abrufs werden geworfen, nie als „kein
    /// Treffer“ gemeldet; eine 404 vermerkt die Nummer als tot.
    private func searchInPrefixLanguage(
        _ request: Request, cleaned: String, run: inout Run, access: TMDBAccess
    ) async throws -> Fetched? {
        // Präfixsprache aus dem Katalognamen, ersatzweise aus dem Panel-Titel.
        guard let searchLanguage = TMDBSearchLanguage(prefixOf: request.identity.title, otherThan: language)
                ?? request.detailTitle.flatMap({ TMDBSearchLanguage(prefixOf: $0, otherThan: language) }) else {
            return nil
        }
        let dead = run.deadTMDBIDs
        let mediaType = request.identity.mediaType

        try Task.checkCancellation()
        let hits = try await access.perform {
            try await $0.search(title: cleaned, mediaType: mediaType, year: nil, language: searchLanguage)
        }
        try Task.checkCancellation()
        guard let hit = TitleMatch.best(query: cleaned, year: request.catalogYear, in: hits.filter { !dead.contains($0.id) }) else {
            return nil
        }
        try Task.checkCancellation()
        return try await fetchRecordingDeadID(hit.id, request: request, run: &run, access: access)
    }

    /// Abruf in Gerätesprache (Kurz- oder Vollabruf je Auftrag); eine 404 vermerkt die Nummer in `run`.
    private func fetchRecordingDeadID(
        _ tmdbID: Int, request: Request, run: inout Run, access: TMDBAccess
    ) async throws -> Fetched {
        do {
            let fetched = try await fetch(tmdbID: tmdbID, mediaType: request.identity.mediaType, request: request, access: access)
            // Der Rückgabewert wird vom Aufrufer gespeichert: Abbruch davor prüfen (R1).
            try Task.checkCancellation()
            return fetched
        } catch TMDBError.notFound {
            try Task.checkCancellation()
            run.deadTMDBIDs.insert(tmdbID)
            throw TMDBError.notFound
        }
    }
}

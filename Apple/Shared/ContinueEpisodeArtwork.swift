import Foundation
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVProviders
import IPTVSync

/// **Bilder der Xtream-Episoden in der Weiterschauen-Reihe** (B-857, Geräteabnahme 2026-10-31).
///
/// Eine Xtream-Episode hat keinen Katalogeintrag, und ihr Fortschritt trägt kein Bild. Ohne
/// Anreicherung blieb die Karte deshalb beim Platzhalter, obwohl die Detailseite ein Bild zeigte. Beide
/// Bilder liegen lokal: das Episodenbild in der gespeicherten Folgenliste, das Cover in der
/// Serienzeile des Katalogs. Dieser Weg fragt nie das Netz.
///
/// **Die Felder der Karte tragen je das passende Format:** Das Episodenbild wird zum Szenenbild für
/// die Querkarte (seit B-898 R3 auf iPhone, iPad und Apple TV, `LandscapeCardImagePlan`: Szenenbild
/// füllt), das Cover zum Plakat — das steht ohne Episodenbild eingepasst und mittig auf der Fläche
/// (der Rückfall der Querkarte). Ein Still im Hochkant-Format wäre beschnitten (B-584), deshalb füllt
/// es das Plakat nur, wenn es kein Cover gibt.
///
/// **B-902 PR 5b — Standbild nur über die Kennung des Anbieters (Nutzerentscheid):** „Weiterschauen" zeigt ein TMDB-Standbild
/// ausschließlich, wenn der Anbieter selbst die TMDB-Kennung der Serie liefert (Xtream, gespeicherte Serienzeile) **und**
/// für genau diese Nummer die Werkzeile und die Staffelzeile gespeichert sind (`TMDBEnrichment.cachedEpisodeStill
/// (providerTMDBID:…)`). Eine Rekonstruktion über den Serientitel gibt es nicht: Gleichnamige Werke könnten sonst ein
/// fremdes Standbild liefern. **Bekannte Einschränkung:** M3U-Serien haben keine Anbieter-Kennung und behalten in
/// „Weiterschauen" das Anbieterbild; ihre Detailseite zeigt das Standbild trotzdem.
struct ContinueEpisodeArtwork: Equatable {
    /// Stand, bei dem das Standbild geprüft wurde — **auch ein gültiges „kein Standbild"**: Solange Sprache und
    /// Schreibzähler der Staffelzeilen (`TMDBStoreEpoch`) gleich sind, wird der Speicher nicht erneut gefragt.
    struct StillBasis: Equatable, Sendable {
        let language: String
        let epoch: Int
        /// Schreibzähler der **gespeicherten Folgenliste des Anbieters** (`SeriesEpisodeListEpoch`): Die TMDB-Kennung
        /// stammt aus ihr; wird sie neu gespeichert, ist ein Ergebnis überholt.
        let listEpoch: Int
    }

    /// Eine Serie des Katalogs mit dem Titel der Episode. Fassungen desselben Titels sind möglich.
    struct SeriesCandidate: Sendable, Equatable {
        let seriesID: String
        let coverURL: String?
    }

    /// `nil` heißt: Die nächste Runde sucht erneut. Eine leere Suche wird nicht gemerkt, der Katalog
    /// kann nachkommen (Import nach dem Fortschritts-Sync), und ein Lesefehler sieht genauso aus.
    var candidates: [SeriesCandidate]?
    var cover: String?
    var episodeImage: String?
    /// B-902 PR 5b: das **gespeicherte** TMDB-Standbild der Folge samt Güte der Serienzuordnung — nur aus dem lokalen
    /// Bestand (eine Staffelzeile gibt es erst, wenn die Detailseite die Staffel nach dem verbindlichen Ergebnis
    /// geholt hat). Die Wahl gegen das Anbieter-Folgenbild trifft `EpisodeImageChoice`.
    var tmdbStill: String?
    var stillQuality: TMDBMatchQuality?
    var stillBasis: StillBasis?
    /// `true`, sobald die Folge in einer Folgenliste gefunden wurde. Bis dahin prüft jeder Durchgang
    /// erneut: Die Liste entsteht erst, wenn die Serie auf diesem Gerät geöffnet wird.
    var isFinal: Bool

    /// - Parameters:
    ///   - still: das gespeicherte TMDB-Standbild samt Güte (`nil` ohne).
    ///   - basis: der Stand der Prüfung (Sprache, Schreibzähler); `nil`, wenn keine Standbild-Suche stattfand.
    static func resolved(
        candidates: [SeriesCandidate], stored: StoredEpisodeImage?,
        still: (url: String, quality: TMDBMatchQuality)? = nil, basis: StillBasis? = nil
    ) -> Self {
        let holder = candidates.first { $0.seriesID == stored?.seriesID }
        return ContinueEpisodeArtwork(
            candidates: candidates.isEmpty ? nil : candidates,
            cover: holder?.coverURL.flatMap(nonEmpty) ?? candidates.lazy.compactMap { nonEmpty($0.coverURL) }.first,
            episodeImage: stored?.imageURL.flatMap(nonEmpty),
            tmdbStill: still?.url, stillQuality: still?.quality, stillBasis: basis,
            isFinal: stored != nil
        )
    }

    /// Gilt das Ergebnis noch? Endgültig **und** (ohne Standbild-Suche oder bei gleicher Sprache und gleichem
    /// Schreibzähler). Sonst prüft die nächste Runde einmal neu — auch ein gefundenes Standbild.
    func isCurrent(
        language: String, epoch: Int, listEpoch: Int = SeriesEpisodeListEpoch.current
    ) -> Bool {
        guard isFinal else { return false }
        guard let stillBasis else { return true }
        return stillBasis == StillBasis(language: language, epoch: epoch, listEpoch: listEpoch)
    }

    /// **Beide Folgenbild-Kandidaten in Gütereihenfolge** (B-902 PR 5b): vertrauenswürdig Standbild vor Anbieterbild,
    /// schwach umgekehrt; tote Adressen fallen aus. Beide reichen bis zur Karte, damit ein endgültiger Ladefehler des
    /// ersten auf den zweiten zurückfällt.
    func episodeCandidates(isUnavailable: (String) -> Bool) -> [String] {
        EpisodeImageChoice.candidates(tmdbStill: tmdbStill, providerImage: episodeImage, quality: stillQuality)
            .filter { !isUnavailable($0) }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        value?.isEmpty == false ? value : nil
    }
}

/// Entscheidungen des Bild-Wegs als Werte, damit sie ohne Bildschirm prüfbar sind (Muster
/// `ContinueBackdropPlan`).
@MainActor
enum ContinueEpisodeArtworkPlan {
    struct Job: Equatable {
        let cardID: String
        let episodeID: String
        let sourceID: UUID
        let seriesTitle: String
        let candidates: [ContinueEpisodeArtwork.SeriesCandidate]?
    }

    /// Offene Xtream-Episoden der Weiterschauen-Reihe. M3U-Episoden bringen ihr Bild selbst mit.
    static func jobs(
        for rails: [HomeRail], known: [String: ContinueEpisodeArtwork], isXtream: (UUID) -> Bool,
        language: String = MetadataContentLanguage.current.rawValue, epoch: Int = TMDBStoreEpoch.current,
        listEpoch: Int = SeriesEpisodeListEpoch.current
    ) -> [Job] {
        guard let rail = rails.first(where: { $0.id == HomeRail.continueRailID }) else { return [] }
        return rail.cards.compactMap { card in
            guard case .episode(let row) = card.target,
                  known[card.id]?.isCurrent(language: language, epoch: epoch, listEpoch: listEpoch) != true,
                  let sourceID = row.sourceID, isXtream(sourceID),
                  let seriesTitle = row.episodeSeriesTitle, !seriesTitle.isEmpty else { return nil }
            return Job(
                cardID: card.id, episodeID: row.streamID, sourceID: sourceID,
                seriesTitle: seriesTitle, candidates: known[card.id]?.candidates
            )
        }
    }

    /// **Die Bildplätze der Karte sind eine reine Funktion von (undekorierter Basis, aktuellem Ergebnis)** (B-902 PR 5b):
    /// ohne Verlauf, wiederholbar, nie eine dekorierte Karte weiter dekoriert. Ein zurückgezogenes oder
    /// ersetztes Standbild — und ein davon abgeleiteter Plakat-Rückfall — verschwindet damit von selbst.
    ///
    /// - Das Plakat füllt nur ein leeres Feld der Basis (ein vorhandenes bleibt).
    /// - **Die Folgenbilder haben Vorrang vor einem eingetragenen Serien-Szenenbild:** Beide Kandidaten stehen in
    ///   Gütereihenfolge auf den zwei Szenenbild-Plätzen der Querkarte (`backdrop`, `providerBackdrop`; beide füllen,
    ///   der Fehlerfall rückt weiter — `LandscapeCardImagePlan`); ein Szenenbild der Basis rückt dahinter, soweit Platz ist.
    /// - Ohne Ergebnis oder ohne Kandidaten ist die Karte die Basis.
    static func decorated(
        _ base: CatalogItem, with artwork: ContinueEpisodeArtwork?, isUnavailable: (String) -> Bool = { _ in false }
    ) -> CatalogItem {
        guard let artwork else { return base }
        let episode = artwork.episodeCandidates(isUnavailable: isUnavailable)
        var item = base
        if item.posterURLString == nil, let poster = artwork.cover ?? episode.first {
            item = item.withPoster(poster)
        }
        guard !episode.isEmpty else { return item }
        var seen = Set<String>()
        let slots = (episode + [base.backdropURLString, base.providerBackdropURLString].compactMap { $0 })
            .filter { seen.insert($0).inserted }
        item = item.withBackdrop(slots[0])
        if slots.count > 1 { item = item.withProviderBackdrop(slots[1]) }
        return item
    }

    /// Die Karte mit dem **aktuellen** Ergebnis — aus ihrer Basis neu zusammengesetzt (`decorated`). Anfangsaufbau und
    /// spätere Zustellung gehen durch diese eine Funktion.
    static func attaching(
        _ artwork: ContinueEpisodeArtwork?, to card: HomeCard, isUnavailable: (String) -> Bool = { _ in false }
    ) -> HomeCard {
        var copy = card
        copy.decorate { decorated($0, with: artwork, isUnavailable: isUnavailable) }
        return copy
    }

    /// Das gespeicherte TMDB-Standbild der Folge — **nur lokale Lesevorgänge**, ausschließlich über die Kennung des
    /// Anbieters (siehe Typ-Doku): Hat die gespeicherte Serienzeile keine TMDB-Kennung, gibt es kein Standbild
    /// (`nil`, Anbieterbild). Die Güte ist durch die Kennung vertrauenswürdig.
    static func storedStill(
        for hit: StoredEpisodeHit?, store: TMDBTitleStore, language: MetadataContentLanguage = .current
    ) async -> (url: String, quality: TMDBMatchQuality)? {
        guard let hit, let providerID = hit.providerTMDBID, let season = hit.seasonNumber,
              let number = hit.episodeNumber,
              let still = await TMDBEnrichment.cachedEpisodeStill(
                  providerTMDBID: providerID, season: season, episode: number, store: store, language: language
              ) else { return nil }
        return (still, .trusted)
    }

    static func deliver(
        _ artwork: ContinueEpisodeArtwork, cardID: String, to rails: inout [HomeRail],
        isUnavailable: (String) -> Bool = { _ in false }
    ) {
        guard let railIndex = rails.firstIndex(where: { $0.id == HomeRail.continueRailID }),
              let cardIndex = rails[railIndex].cards.firstIndex(where: { $0.id == cardID })
        else { return }
        rails[railIndex].cards[cardIndex] = attaching(
            artwork, to: rails[railIndex].cards[cardIndex], isUnavailable: isUnavailable
        )
    }
}

extension HomeContent {
    /// Holt die Bilder der offenen Episoden und stellt sie den Karten zu. Nur lokale Lesevorgänge.
    func loadContinueEpisodeArtwork() async {
        let xtreamSourceIDs = Set(sources.filter { $0.kind == .xtream }.map(\.id))
        let jobs = ContinueEpisodeArtworkPlan.jobs(
            for: shownRailData.homeRails, known: continueEpisodeArtwork,
            isXtream: { xtreamSourceIDs.contains($0) }
        )
        guard !jobs.isEmpty else { return }
        let cache = SeriesEpisodeListCache.make(modelContainer: modelContext.container)
        let tmdbStore = TMDBTitleStore.make(modelContainer: modelContext.container)
        for job in jobs {
            let candidates = job.candidates ?? seriesCandidates(sourceID: job.sourceID, title: job.seriesTitle)
            // Stand **vor** dem Lesen festhalten: Schreibt die Detailseite währenddessen eine Staffel, gilt das Ergebnis
            // als überholt und wird in der nächsten Runde erneut geprüft.
            let basis = ContinueEpisodeArtwork.StillBasis(
                language: MetadataContentLanguage.current.rawValue, epoch: TMDBStoreEpoch.current,
                listEpoch: SeriesEpisodeListEpoch.current
            )
            // Bild, Nummern und Anbieter-Kennung in einem Durchgang (eine Dekodierung der Folgenliste).
            let hit = try? await cache.episodeHit(
                episodeID: job.episodeID, sourceID: job.sourceID, seriesIDs: candidates.map(\.seriesID)
            )
            let still = await ContinueEpisodeArtworkPlan.storedStill(for: hit, store: tmdbStore)
            // Abbruch- und Berechtigungsprüfung **nach** allen asynchronen Lesevorgängen, direkt vor der Zustellung.
            guard isBuildAlive, isRailDataPermitted else { return }
            let artwork = ContinueEpisodeArtwork.resolved(
                candidates: candidates,
                stored: hit.map { StoredEpisodeImage(seriesID: $0.seriesID, imageURL: $0.imageURL) },
                still: still, basis: basis
            )
            guard artwork != continueEpisodeArtwork[job.cardID] else { continue }
            continueEpisodeArtwork[job.cardID] = artwork
            guard mayChangeContinueImage(cardID: job.cardID) else { continue }
            ContinueEpisodeArtworkPlan.deliver(
                artwork, cardID: job.cardID, to: &railData.homeRails,
                isUnavailable: { artworkStore?.isPosterUnavailable($0) ?? false }
            )
        }
    }

    /// Serien dieses Titels in der Quelle. Der Deckel fasst die Fassungen eines Titels, Abfrage wie
    /// beim Antippen der Karte (`fetchUniqueSeriesChannel`).
    private func seriesCandidates(sourceID: UUID, title: String) -> [ContinueEpisodeArtwork.SeriesCandidate] {
        let found = try? ChannelFetch.readConsistently(
            sourceID: sourceID, kind: .series, in: modelContext
        ) { activeGeneration in
            try modelContext.fetch(ChannelFetch.seriesByExactTitle(
                scope: ChannelFetch.Scope(
                    sourceID: sourceID, kind: .series, activeGeneration: activeGeneration
                ),
                title: title, limit: 5
            ))
        }
        return (found ?? []).map { .init(seriesID: $0.streamID, coverURL: $0.logoURL) }
    }
}

/// **Folgenlisten der Weiterschauen-Serien im Hintergrund vorladen** (B-1000, Nutzerentscheid 2026-12-21).
///
/// Das Folgenbild einer Xtream-Episode kommt nur aus der Folgenliste, die **dieses Gerät** gespeichert hat; die Liste wird
/// nicht über iCloud abgeglichen. Wer eine Serie auf dem iPhone schaut, sah auf dem iPad bisher nur das Plakat, bis er die
/// Serie dort einmal öffnete. Dieser Weg holt die Liste nach dem Aufbau der Startseite beim eigenen Anbieter — derselbe
/// Abruf (`SeriesDetailScreen.sharedLoader`) und derselbe Speicher (`SeriesEpisodeListCache.store`) wie die Serienseite.
///
/// **Grenzen:** nur Xtream-Karten der Weiterschauen-Reihe, deren Folge in keiner gespeicherten Liste steht; nur Fassungen
/// ohne lesbare gespeicherte Liste (30 Tage, `SeriesEpisodeListCache.defaultMaxAge`) — eine Serie wird also höchstens einmal
/// in 30 Tagen geholt; je Karte und Durchgang höchstens ein Abruf; je App-Start höchstens
/// `ContinueEpisodeListPrefetchLedger.perLaunchLimit` Abrufe, jede Fassung höchstens einmal, auch nach einem Fehler.
///
/// **Ein Vorladeabruf zur Zeit, app-weit** (das Öffnen einer Serienseite ist davon unabhängig): Den Platz
/// vergibt das Ledger; ein zweites Fenster oder ein überlappender Aufbau wartet, bis der laufende Abruf zurück ist, und prüft danach alles neu. **Der Auftrag gilt an beiden Wirkstellen**
/// (`mayContinue`: Abbruch, Sperr-Epoche, Erfassung): unmittelbar vor dem Abruf und unmittelbar vor dem Speichern — eine
/// Antwort eines überholten Aufbaus wird verworfen, nicht gespeichert. Ohne Verbindung bleibt alles wie ohne Vorladen.
@MainActor
enum ContinueEpisodeListPrefetchPlan {
    /// Die drei Zugriffe eines Durchgangs, ohne Bildschirm prüfbar.
    struct Steps<Payload> {
        /// Gibt es für diese Fassung eine lesbare gespeicherte Liste (30 Tage)?
        let hasStoredList: (UUID, String) async -> Bool
        /// Der Anbieterabruf; `nil` bei jedem Fehler.
        let fetch: (UUID, String) async -> Payload?
        /// Speichert eine Antwort; `true`, wenn der Speicher sie ohne Fehler angenommen hat.
        let store: (Payload, UUID, String) async -> Bool
    }

    struct Target: Equatable {
        let cardID: String
        let sourceID: UUID
        /// Die Fassungen des Serientitels in der Reihenfolge der Bildsuche.
        let seriesIDs: [String]
    }

    /// Karten, deren Folgenbild-Suche ohne Treffer endete, aber Serien im Katalog fand. Läuft nach
    /// `loadContinueEpisodeArtwork`: Erst deren Ergebnis kennt die Fassungen.
    static func targets(
        for rails: [HomeRail], known: [String: ContinueEpisodeArtwork], isXtream: (UUID) -> Bool
    ) -> [Target] {
        guard let rail = rails.first(where: { $0.id == HomeRail.continueRailID }) else { return [] }
        return rail.cards.compactMap { card in
            guard case .episode(let row) = card.target, let sourceID = row.sourceID, isXtream(sourceID),
                  let artwork = known[card.id], !artwork.isFinal,
                  let candidates = artwork.candidates, !candidates.isEmpty else { return nil }
            return Target(cardID: card.id, sourceID: sourceID, seriesIDs: candidates.map(\.seriesID))
        }
    }

    /// Je Karte, **unter dem Abrufplatz**: Auftrag prüfen, die erste Fassung ohne gespeicherte Liste wählen, die in diesem
    /// App-Start noch nicht versucht wurde, abrufen, Auftrag erneut prüfen, speichern, Platz freigeben. Weil die Wahl erst
    /// unter dem Platz fällt, sieht ein wartender Durchgang, was der vorige gerade geholt hat. Ist das Budget
    /// erschöpft oder der Auftrag überholt, endet der Durchgang.
    ///
    /// Die Prüfung vor dem Speichern schützt die **Gültigkeit des Auftrags**, nicht den Inhalt: Gespeichert wird immer die
    /// echte Folgenliste einer noch vorhandenen Quelle, dieselbe, die die Serienseite beim Öffnen ohne solche Prüfung
    /// schreibt. Das Speicherpaket prüft dahinter wie bei jedem Schreiber Quelle und Schreibreihenfolge.
    /// - Returns: die Zahl der angenommenen Antworten.
    static func run<Payload>(
        _ targets: [Target], ledger: ContinueEpisodeListPrefetchLedger, steps: Steps<Payload>,
        mayContinue: () -> Bool
    ) async -> Int {
        var accepted = 0
        for target in targets {
            await ledger.acquireSlot()
            defer { ledger.releaseSlot() }
            guard mayContinue() else { return accepted }
            guard let seriesID = await nextSeries(for: target, ledger: ledger, hasStoredList: steps.hasStoredList) else {
                continue
            }
            let key = ContinueEpisodeListPrefetchLedger.Key(sourceID: target.sourceID, seriesID: seriesID)
            guard mayContinue(), ledger.claim(key) else { return accepted }
            guard let payload = await steps.fetch(target.sourceID, seriesID) else { continue }
            // Wirkstelle Speichern: Eine Antwort für einen überholten Aufbau wird verworfen.
            guard mayContinue() else { return accepted }
            if await steps.store(payload, target.sourceID, seriesID) { accepted += 1 }
        }
        return accepted
    }

    /// Die erste Fassung der Karte, die weder versucht ist noch eine gespeicherte Liste hat.
    private static func nextSeries(
        for target: Target, ledger: ContinueEpisodeListPrefetchLedger, hasStoredList: (UUID, String) async -> Bool
    ) async -> String? {
        for seriesID in target.seriesIDs {
            let key = ContinueEpisodeListPrefetchLedger.Key(sourceID: target.sourceID, seriesID: seriesID)
            guard !ledger.wasAttempted(key) else { continue }
            if await hasStoredList(target.sourceID, seriesID) { continue }
            return seriesID
        }
        return nil
    }
}

/// Abrufbudget und Abrufplatz des Vorladens **für die Lebenszeit der App** (B-1000): Jede Fassung wird höchstens einmal
/// versucht, insgesamt höchstens `perLaunchLimit`-mal, und app-weit läuft höchstens ein Abruf zur Zeit.
/// Ein Neuaufbau der Startseite (jeder gespeicherte Fortschritt löst einen aus) holt damit nichts doppelt.
@MainActor
final class ContinueEpisodeListPrefetchLedger {
    struct Key: Hashable {
        let sourceID: UUID
        let seriesID: String
    }

    static let perLaunchLimit = 10
    static let shared = ContinueEpisodeListPrefetchLedger()

    let limit: Int
    private var attempted: Set<Key> = []
    private var slotTaken = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int = ContinueEpisodeListPrefetchLedger.perLaunchLimit) {
        self.limit = limit
    }

    /// Wie viele Durchgänge gerade auf den Abrufplatz warten (für Tests beobachtbar).
    var waitingCount: Int { waiters.count }

    func wasAttempted(_ key: Key) -> Bool {
        attempted.contains(key)
    }

    /// Belegt einen Abruf. `false`, wenn das Budget erschöpft oder die Fassung schon versucht ist.
    func claim(_ key: Key) -> Bool {
        guard attempted.count < limit, !attempted.contains(key) else { return false }
        attempted.insert(key)
        return true
    }

    /// Wartet, bis kein anderer Vorladeabruf läuft, und belegt den Platz. Jeder Aufrufer gibt ihn mit `releaseSlot`
    /// zurück, auf jedem Ausgang (`defer`). Ein abgebrochener Wartender bekommt den Platz trotzdem und gibt ihn nach seiner
    /// Auftragsprüfung sofort wieder frei.
    func acquireSlot() async {
        guard slotTaken else {
            slotTaken = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    /// Gibt den Platz an den nächsten Wartenden weiter, sonst frei.
    func releaseSlot() {
        guard !waiters.isEmpty else {
            slotTaken = false
            return
        }
        waiters.removeFirst().resume()
    }
}

extension HomeContent {
    /// Holt fehlende Folgenlisten der Weiterschauen-Serien beim Anbieter und stellt danach die Folgenbilder zu (B-1000).
    /// Läuft am Ende des Aufbaus; Grenzen siehe `ContinueEpisodeListPrefetchPlan`.
    func prefetchContinueEpisodeLists(run: RailBuildRun) async {
        var xtreamSources: [UUID: SourceSnapshot] = [:]
        for source in sources where source.kind == .xtream && xtreamSources[source.id] == nil {
            xtreamSources[source.id] = SourceSnapshot(copying: source)
        }
        let snapshots = xtreamSources
        let targets = ContinueEpisodeListPrefetchPlan.targets(
            for: shownRailData.homeRails, known: continueEpisodeArtwork,
            isXtream: { snapshots[$0] != nil }
        )
        guard !targets.isEmpty else { return }
        let cache = SeriesEpisodeListCache.make(modelContainer: modelContext.container)
        let loader = SeriesDetailScreen.sharedLoader
        let accepted = await ContinueEpisodeListPrefetchPlan.run(
            targets, ledger: .shared,
            steps: .init(hasStoredList: { sourceID, seriesID in
                (try? await cache.cached(sourceID: sourceID, seriesID: seriesID)) != nil
            },
            fetch: { sourceID, seriesID -> (info: XtreamSeriesInfo, requestedAt: Date)? in
                guard let source = snapshots[sourceID] else { return nil }
                // Der Start des Abrufs: Der jüngere Ladeauftrag gewinnt im Speicher (wie `CachedSeriesEpisodeLoader`).
                let requestedAt = Date()
                guard let info = try? await loader.loadSeriesInfo(seriesID: seriesID, source: source) else { return nil }
                return (info, requestedAt)
            },
            store: { response, sourceID, seriesID in
                (try? await cache.store(
                    response.info, sourceID: sourceID, seriesID: seriesID, requestedAt: response.requestedAt
                )) != nil
            }),
            mayContinue: { isBuildAlive && isRailDataPermitted && isRailBuildCurrent(run) }
        )
        guard accepted > 0, isRailBuildCurrent(run) else { return }
        await loadContinueEpisodeArtwork()
    }
}

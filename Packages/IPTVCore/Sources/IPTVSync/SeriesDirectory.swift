import Foundation
import SwiftData
import IPTVModels

/// Serien-Zeile für die Gruppen-Grids (B-425) — Sendable-Snapshot des `CachedSeries`-Verzeichnisses.
public struct CachedSeriesSnapshot: Sendable, Equatable, Hashable, Identifiable, Codable {
    public let sourceID: UUID?
    public let groupTitle: String?
    public let seriesKey: String
    public let displayTitle: String
    /// **Der Wert, nach dem diese Seite tatsächlich sortiert wurde** (B-724) — Begründung wie bei
    /// `CachedChannelSnapshot.sortKey`. Die A–Z-Sprungleiste der Apple TV liest ihn.
    public let sortKey: String
    public let logoURL: String?
    public let episodeCount: Int
    /// Trägt die Datumssortierung des Rasters UND das „NEU"-Abzeichen der Karte — direkte Kopie
    /// von `CachedSeries.firstSeenAt` (Bedeutung dort, Name historisch, seit B-726 PR 2 „zuletzt
    /// neue Episode"). Bewusst derselbe Name wie am Kanal-Schnappschuss: dieselbe Aussage, nur an
    /// der Serie statt an der Episode.
    public let firstSeenAt: Date?
    /// B-809: Serienbeschreibung aus der ersten Episodenzeile mit Text.
    public let plot: String?
    /// **Titel-Kennung** (B-908) — siehe `CachedSeries.titleKey`; `String?` gespeichert wie bei
    /// `CachedChannelSnapshot` (alte Snapshots dekodieren weiter). Gilt nur mit aktuellem Stempel
    /// (`ChannelFetch.hasCurrentSeriesDirectoryTitleKeys`).
    private let titleKeyStorage: String?
    public var titleKey: String { titleKeyStorage ?? "" }

    /// **Das Datum, das über das „NEU"-Abzeichen entscheidet** — Pendant zu
    /// `CachedChannelSnapshot.newBadgeDate` und aus demselben Grund hier statt an fünf
    /// Bildschirmen: damit keiner seine eigene Regel baut.
    ///
    /// Kein `providerAddedAt ?? …` wie beim Kanal: Verzeichnis-Zeilen entstehen ausschließlich aus
    /// M3U-Episoden, und die tragen nie ein Anbieterdatum. Eine Xtream-Serie ist eine Kanalzeile
    /// und kommt hier gar nicht vorbei.
    ///
    /// **Der Grund für diese Eigenschaft ist ein Fehler aus PR #368:** Die Rasterkarte las
    /// `firstSeenAt` direkt, während Startseite, Suche und Favoriten über eine geteilte
    /// `newBadgeDate`-Lesart gehen, die Serien nicht kannte. Das Abzeichen war damit nur im Raster
    /// wahr. Eine Regel an einer Stelle, die alle lesen, verhindert die nächste solche Lücke.
    public var newBadgeDate: Date? { firstSeenAt }

    /// **Alle Felder dieses Schnappschusses, die eine Adresse tragen** — siehe
    /// `CachedChannelSnapshot.addressFields`.
    public var addressFields: [String?] { [logoURL] }

    /// Gruppen-Scope gehört zur Identität: derselbe `seriesKey` in zwei
    /// Gruppen (Sprach-/Qualitätsvarianten) sind ZWEI Karten — z.B. nebeneinander im
    /// Favoriten-Grid; ohne Gruppe kollidierten ihre `ForEach`-IDs. Trenner ist das
    /// Steuerzeichen U+001F: Playlist-Gruppennamen können `|` enthalten —
    /// „a|b"+„c" darf nicht mit „a"+„b|c" verschmelzen; Steuerzeichen kommen in Titeln
    /// praktisch nicht vor.
    public var id: String {
        "\(sourceID?.uuidString ?? "-")/series/\(groupTitle ?? "")\u{1F}\(seriesKey)"
    }

    public init(
        sourceID: UUID?, groupTitle: String?, seriesKey: String,
        displayTitle: String, sortKey: String? = nil, logoURL: String?, episodeCount: Int,
        firstSeenAt: Date? = nil, plot: String? = nil, titleKey: String = ""
    ) {
        self.titleKeyStorage = titleKey.isEmpty ? nil : titleKey
        self.sourceID = sourceID
        self.groupTitle = groupTitle
        self.seriesKey = seriesKey
        self.displayTitle = displayTitle
        self.sortKey = sortKey ?? displayTitle
        self.logoURL = logoURL
        self.episodeCount = episodeCount
        self.firstSeenAt = firstSeenAt
        self.plot = plot
    }
}

/// Serien-Verzeichnis-Pflege + Lese-API (B-425):
/// exakt das `CachedChannelGroup`-Muster aus B-410 — beim SCHREIBEN aus den ohnehin im Speicher
/// liegenden DTOs vorberechnet (kein Extra-Scan), beim LESEN nur noch die kleine Verzeichnis-
/// Tabelle. Betroffen sind ausschließlich M3U-`.series`-Einträge (`seriesKey != nil`); Xtream-
/// Serien sind bereits 1 Zeile = 1 Serie und erzeugen keine Verzeichnis-Zeilen.
extension ChannelCacheRepository {
    // MARK: - Lesen

    /// Gedecktes, nach `displayTitle` sortiertes Serien-Fenster einer (sourceID, groupTitle)-
    /// Kombination — Pendant zu `channels(sourceID:kind:groupTitle:limit:offset:)`, nur auf dem
    /// Serien-Verzeichnis. `groupTitle: nil` trifft den „Ohne Gruppe"-Bucket.
    ///
    /// **Dieser Einstieg heilt NICHT** (B-615) — er liest ausschließlich, was im Verzeichnis
    /// steht. Der Voll-Scan gehört in den `SeriesDirectoryHealCoordinator`, damit der
    /// tvOS-Watchdog die App nicht mitten im Heal killt (der Versionsstempel bliebe sonst
    /// dauerhaft ungesetzt). Früher bot die Signatur `healIfNeeded` mit Default `true` an — ein
    /// Angebot, das kein Aufrufer je annahm und das den Coordinator umging.
    ///
    /// **Für Aufrufer heißt das:** Bestands-Installationen können hier leer antworten. Betroffen
    /// sind M3U-`.series`-Kanäle, die VOR dem B-425-Schema-Ausbau importiert wurden — sie tragen
    /// keinen `seriesKey` und haben keine Verzeichnis-Zeilen. Ob das der Fall ist, sagt
    /// `needsSeriesDirectoryHeal(sourceID:)`; die Heilung (Scan NUR über die Serien-Teilmenge
    /// dieser Quelle, Ableitung via `SeriesGrouping`, Backfill der Kanal-Felder +
    /// Verzeichnis-Aufbau) stößt entweder der Coordinator an oder — synchron —
    /// `healSeriesDirectoryIfNeeded(sourceIDs:)`. Danach trifft jeder Aufruf den schnellen Pfad.
    /// Xtream-Quellen (kein `normalizedStreamKey`) brauchen sie nie.
    public func series(
        sourceID: UUID, groupTitle: String?, limit: Int, offset: Int = 0,
        sort: CatalogSortOrder = .nameAsc
    ) async throws -> [CachedSeriesSnapshot] {
        guard limit > 0 else { return [] }
        // Deskriptor-Bau in `SeriesFetch`, dort auch die Legacy-Regel für den leeren Alt-Titel.
        // Die Nachprüfung schützt dieselbe Fehlerklasse wie beim Kanal-Fenster (B-612/B-618):
        // Eine volle, aber leere Seite liest die Pagination als Katalogende.
        return try ChannelFetch.readConsistently(
            sourceID: sourceID, kind: .series, in: modelContext
        ) { activeGeneration in
            try seriesPage(
                sourceID: sourceID, groupTitle: groupTitle,
                page: SeriesFetch.Page(limit: limit, offset: offset), sort: sort, generation: activeGeneration
            )
        }
    }

    /// **Dasselbe Fenster mit Sperr-Urteil** (B-876 PR 7b, Startseite: Entdecken-Serien). `locks` hat
    /// keinen Vorgabewert. Ohne greifende Sperre genau die Fassung oben; unter greifender Sperre fällt
    /// das Urteil über die Kategorie in derselben Klammer wie die Seite (gesperrt: leere Seite). Ein
    /// Lesefehler wirft.
    public func series(
        sourceID: UUID, groupTitle: String?, limit: Int, offset: Int = 0,
        sort: CatalogSortOrder = .nameAsc, locks: ContentLockSnapshot
    ) async throws -> [CachedSeriesSnapshot] {
        guard limit > 0 else { return [] }
        guard locks.isEnforcing else {
            return try await series(
                sourceID: sourceID, groupTitle: groupTitle, limit: limit, offset: offset, sort: sort
            )
        }
        return try lockedSeriesPage(
            read: LockedRead(sourceID: sourceID, kind: .series, locks: locks),
            groupTitle: groupTitle, limit: limit, offset: offset, sort: sort
        )
    }

    /// Mit der gesperrten Lesung als Wert (Testnaht der Marker-Lesung, s. `LockedRead`).
    func lockedSeriesPage(
        read: LockedRead, groupTitle: String?, limit: Int, offset: Int, sort: CatalogSortOrder
    ) throws -> [CachedSeriesSnapshot] {
        if case .lockEverything = read.locks { return [] }
        let sourceID = read.sourceID
        return try read.run(in: modelContext) { generation, filter in
            guard filter.allows(groupTitle: groupTitle) else { return [] }
            return try seriesPage(
                sourceID: sourceID, groupTitle: groupTitle,
                page: SeriesFetch.Page(limit: limit, offset: offset), sort: sort, generation: generation
            )
        }
    }

    /// Die Seite selbst, innerhalb einer offenen Klammer (Generation vom Aufrufer).
    private func seriesPage(
        sourceID: UUID, groupTitle: String?, page: SeriesFetch.Page, sort: CatalogSortOrder, generation: UUID?
    ) throws -> [CachedSeriesSnapshot] {
        // B-724: dasselbe Gate wie beim Kanal-Fenster; das Serien-Verzeichnis wird im
        // selben Vorgang wie die Serien-Kanäle geschrieben und trägt deshalb deren Stempel.
        let usesSortTitle = try ChannelFetch.usesSortTitle(
            sourceID: sourceID, kind: .series, in: modelContext
        )
        let descriptor = SeriesFetch.groupPage(
            scope: SeriesFetch.Scope(sourceID: sourceID, activeGeneration: generation),
            groupTitle: groupTitle, page: page, sort: sort, usesSortTitle: usesSortTitle
        )
        return try modelContext.fetch(descriptor).map {
            CachedSeriesSnapshot(
                sourceID: $0.sourceID, groupTitle: $0.groupTitle, seriesKey: $0.seriesKey,
                displayTitle: $0.displayTitle,
                sortKey: usesSortTitle ? $0.sortTitle : $0.displayTitle,
                logoURL: $0.logoURL, episodeCount: $0.episodeCount,
                firstSeenAt: $0.firstSeenAt, plot: $0.plot, titleKey: $0.titleKey
            )
        }
    }

    /// Sortier-Deskriptoren je `CatalogSortOrder` (B-439) — Muster `ChannelGroupDirectory
    /// .channelSortDescriptors`, auf `CachedSeries.displayTitle`/`importOrder`.
    ///
    /// **Nie nach dem Anbieterdatum, und das bleibt so (B-640):** Ein Quellentyp-Zweig wie bei den
    /// Kanälen wäre hier toter Code — das Verzeichnis entsteht ausschließlich aus den Episoden einer
    /// M3U-Playlist, und die tragen kein Anbieterdatum. Xtream-Serien sind Kanalzeilen und kommen
    /// hier gar nicht vorbei.
    ///
    /// **Entscheidend ist seit B-726 der EIGENE Datums-Stempel des Verzeichnisses
    /// (`CachedSeries.firstSeenAt`, Bedeutung dort), nicht die Playlist-Position.** Die Position
    /// bleibt als Gleichstands-Auflösung darunter stehen, und sie trägt damit weiter den gesamten
    /// ungestempelten Altbestand (`firstSeenAt == nil`).
    ///
    /// **Warum die Position allein nicht reichte — gemessen, nicht geraten** (B-726): Die feste
    /// Annahme „neue Titel stehen vorn" (B-708) stimmt für die Filme beider Testquellen, aber nur
    /// für die Serien der einen. Testanbieter B führt seine Serienlisten alphabetisch und hängt Neuzugänge
    /// UNTEN an — am Ende der Netflix-Serienliste standen *The Bombing of Pan Am 103*, *Thunder 3*,
    /// *GIGN*; oben *1983*, *Arcane*, *Big Mouth*. Testanbieter A macht es umgekehrt.
    ///
    /// **Stempel zuerst, Position nur darunter** (B-726): Gestempelte Neuzugänge beider Anbieter
    /// landen über `firstSeenAt` richtig. Der Positions-Tiebreak trägt den ungestempelten
    /// Altbestand — und dort gilt seit dem Gerätebefund 2026-09-09 (B-712) die **gegenläufige**
    /// Leserichtung zur Film-Regel: „Neueste zuerst" beginnt beim LETZTEN Playlist-Eintrag der
    /// Serie. Testanbieter B und die B-712-Messung (Zuwachs am Serienblock-Ende) decken das; Testanbieter A zahlt den
    /// Preis nur im ungestempelten Rest, gestempelte Serien bleiben datumsrichtig.
    ///
    /// **`nil` sortiert hinter jedem Stempel, und das ist keine Zufälligkeit der Datenbank:** Die
    /// Reihenfolge der leeren Werte ist in `SeriesFirstSeenSortTests
    /// .leereStempelStehenHinterJedemDatum` festgenagelt, weil die ganze Richtung daran hängt.
    ///
    /// **Die tragende Zusage bleibt die Invariante aus B-715:** Die beiden Richtungen sind exakte
    /// Gegensätze, weil jeder Schlüssel gegenläufig gelesen wird — der Stempel über `dateOrder`,
    /// die Position über die *serienspezifische* (umgedrehte) Playlist-Richtung. Beide drehen
    /// gemeinsam; eine gemischte Richtung wäre nicht nur inhaltlich falsch, sie fiele auch aus dem
    /// B-726-Index.
    ///
    /// **`usesSortTitle` entscheidet den Titel, nach dem sortiert wird** (B-724) — Begründung
    /// und Rückfallregel wie bei `channelSortDescriptors`.
    static func seriesSortDescriptors(
        for sort: CatalogSortOrder, usesSortTitle: Bool
    ) -> [SortDescriptor<CachedSeries>] {
        switch sort {
        case .nameAsc:
            return usesSortTitle
                ? [SortDescriptor(\CachedSeries.sortTitle)]
                : [SortDescriptor(\CachedSeries.displayTitle)]
        case .nameDesc:
            return usesSortTitle
                ? [SortDescriptor(\CachedSeries.sortTitle, order: .reverse)]
                : [SortDescriptor(\CachedSeries.displayTitle, order: .reverse)]
        case .recentlyAdded, .oldestAdded:
            guard let direction = sort.playlistPositionDirection,
                  let dateOrder = sort.dateOrder
            else { return [] }
            // Serien-Tiebreak gegenläufig zur Film-/Kanal-Regel (B-712).
            let seriesPosition = direction.flipped.descriptorOrder
            return [
                SortDescriptor(\CachedSeries.firstSeenAt, order: dateOrder),
                SortDescriptor(\CachedSeries.importOrder, order: seriesPosition),
                SortDescriptor(\CachedSeries.displayTitle)
            ]
        }
    }

    /// Vorhandene Staffel-Nummern einer Serie, aufsteigend sortiert — Episoden ohne Marker
    /// (`seasonNumber == nil`) tragen nicht bei; liefert dann `[]` (flache „Folgen"-Liste).
    public func seriesSeasonNumbers(sourceID: UUID, seriesKey: String, groupTitle: String?) throws -> [Int] {
        let episodes = try fetchEpisodes(sourceID: sourceID, seriesKey: seriesKey, groupTitle: groupTitle)
        return Set(episodes.compactMap(\.seasonNumber)).sorted()
    }

    /// Episoden einer Serie (optional auf eine Staffel gefiltert), sortiert nach Staffel →
    /// Folge → Name (markerlose Episoden ans Ende, stabil über den Namen). Sortierung in Swift:
    /// `SortDescriptor` kann keine optionalen Ints, und eine einzelne Serie bleibt klein —
    /// der Fetch selbst ist über den (sourceID, kind, seriesKey)-Index gedeckt.
    /// `groupTitle` grenzt auf die GRUPPE der Verzeichnis-Karte ein:
    /// derselbe `seriesKey` kann in mehreren Gruppen einer Quelle liegen (Sprach-/Qualitäts-
    /// Varianten) — ohne Gruppen-Scope zeigten alle Karten die Episoden ALLER Gruppen.
    public func seriesEpisodes(
        sourceID: UUID, seriesKey: String, groupTitle: String?, seasonNumber: Int?
    ) throws -> [CachedChannelSnapshot] {
        var episodes = try fetchEpisodes(sourceID: sourceID, seriesKey: seriesKey, groupTitle: groupTitle)
        if let seasonNumber {
            episodes = episodes.filter { $0.seasonNumber == seasonNumber }
        }
        let sorted = episodes.sorted { lhs, rhs in
            let left = (lhs.seasonNumber ?? Int.max, lhs.episodeNumber ?? Int.max)
            let right = (rhs.seasonNumber ?? Int.max, rhs.episodeNumber ?? Int.max)
            if left != right { return left < right }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        return sorted.map { CachedChannelSnapshot(copying: $0) }
    }

    private func fetchEpisodes(
        sourceID: UUID, seriesKey: String, groupTitle: String?
    ) throws -> [CachedChannel] {
        // DB-seitig über das indizierte Trio (sourceID, kind, seriesKey) — Deskriptor in
        // `ChannelFetch`. Der Gruppen-Filter läuft hier in Swift: eine vierte Predicate-Bedingung
        // sprengt den Type-Checker, und die Episoden-Menge EINER Serie ist klein. nil-Eimer inkl.
        // leerem Alt-Titel — dieselbe Legacy-Regel wie `groupPage` (Begründung dort).
        // B-612: Ohne Generationsfilter erschiene jede Folge waehrend eines Imports doppelt.
        let episodes = try ChannelFetch.readConsistently(
            sourceID: sourceID, kind: .series, in: modelContext
        ) { activeGeneration in
            try modelContext.fetch(ChannelFetch.episodesOfSeries(
                scope: ChannelFetch.Scope(
                    sourceID: sourceID, kind: .series, activeGeneration: activeGeneration
                ),
                seriesKey: seriesKey
            ))
        }
        if let groupTitle {
            return episodes.filter { $0.groupTitle == groupTitle }
        }
        return episodes.filter { $0.groupTitle == nil || $0.groupTitle == "" }
    }

    // MARK: - Schreib-seitige Pflege (aufgerufen aus `replaceChannels`)

    /// Ersetzt die `CachedSeries`-Zeilen der Quelle aus den DTOs — nur relevant, wenn der
    /// Replace `.series` berührt (`scopedKind` nil oder `.series`); ein reiner Live-/VOD-Replace
    /// lässt das Verzeichnis unangetastet. Erste Episode einer Serie liefert Anzeige-Titel/Logo
    /// (deterministisch über die DTO-Reihenfolge = Playlist-Reihenfolge).
    /// **Seit B-612 PR 2 wird hier weder gestempelt noch gelöscht.** Der Ableitungsstempel liegt im
    /// Marker-`save()` des Umschwenks (Begründung dort: Stempel und Sichtbarkeit müssen im selben
    /// Moment kippen), und der alte Bestand verschwindet erst im Nachlauf. Diese Funktion baut
    /// ausschließlich die Zeilen der Staging-Generation auf.
    ///
    /// `firstSeen` (B-726) trägt die Erst-Sichtungs-Stempel; `nil` heißt **nicht stempeln**
    /// (Erstimport, Playlist-Wechsel, Bestand über dem Deckel). `newcomerSeriesKeys`/
    /// `gracePeriodElapsed` (B-726 PR2) gehen an `SeriesFirstSeenStamping.stamp(for:)` weiter.
    func replaceSeriesDirectory(
        sourceID: UUID, scopedKind: ChannelKind?, channels: [CachedChannelDTO], generation: UUID,
        firstSeen: SeriesFirstSeenStamping? = nil, newcomerSeriesKeys: Set<String> = [],
        gracePeriodElapsed: Bool = false
    ) throws {
        guard scopedKind == nil || scopedKind == .series else { return }
        var order: [SeriesIdentity] = []
        var builders: [SeriesIdentity: SeriesBuilder] = [:]
        for dto in channels where dto.kind == .series {
            guard let seriesKey = dto.seriesKey else { continue }
            let identity = SeriesIdentity(
                groupTitle: Self.foldEmptySeriesGroupTitle(dto.groupTitle), seriesKey: seriesKey
            )
            if var builder = builders[identity] {
                builder.episodeCount += 1
                // B-528 Fall B: die ERSTE Episode liefert oft kein Logo (Provider-Lücke oder
                // leerer String) — eine spätere Episode mit Logo darf die Serie nicht dauerhaft
                // posterlos lassen. Nur nachtragen, solange noch keins feststeht.
                if builder.logoURL == nil, let logo = Self.nonEmptySeriesLogoURL(dto.logoURL) {
                    builder.logoURL = logo
                }
                // B-809: dieselbe Nachtrage-Regel für die Serienbeschreibung.
                if builder.plot == nil, let plot = Self.nonEmptySeriesPlot(dto.plot) {
                    builder.plot = plot
                }
                builders[identity] = builder
            } else {
                order.append(identity)
                builders[identity] = SeriesBuilder(
                    displayTitle: dto.seriesDisplayTitle ?? dto.name,
                    logoURL: Self.nonEmptySeriesLogoURL(dto.logoURL), episodeCount: 1,
                    plot: Self.nonEmptySeriesPlot(dto.plot)
                )
            }
        }
        // B-908: Titel-Kennung je Verzeichniszeile, ein Durchgang über alle Zeilen der Lieferung
        // (Plan 3.3). Der Stempel dazu schwenkt mit dem Marker um (`setActiveChannelGenerations`).
        let titleKeys = Self.directoryTitleKeys(
            displayTitles: order.map { builders[$0]?.displayTitle ?? "" }
        )
        for (offset, identity) in order.enumerated() {
            guard let builder = builders[identity] else { continue }
            // `offset` bildet die erste Sichtung ab — die einzige Position, die die Sortierung
            // seit B-715 braucht. Die Reihenfolge von `order` ist die Playlist-Reihenfolge.
            modelContext.insert(
                CachedSeries(
                    sourceID: sourceID, groupTitle: identity.groupTitle, seriesKey: identity.seriesKey,
                    displayTitle: builder.displayTitle,
                    // B-724: Serien sind nie Live, der kurze Titel gilt immer.
                    sortTitle: TitleSanitizer.catalogTitle(builder.displayTitle, isLive: false),
                    logoURL: builder.logoURL,
                    episodeCount: builder.episodeCount, importOrder: offset,
                    // B-726: Stempeln und Einfügen sind dieselbe Handlung — an dieser Zuweisung
                    // führt kein Weg vorbei (Muster `makeChannel`, dort ausführlich begründet).
                    firstSeenAt: firstSeen?.stamp(for: identity, newcomerSeriesKeys: newcomerSeriesKeys, gracePeriodElapsed: gracePeriodElapsed),
                    generation: generation,
                    plot: builder.plot,
                    titleKey: titleKeys[offset]
                )
            )
        }
        try modelContext.saveUnlessResetting()
    }

    // **`invalidateSeriesDirectory` ist mit B-612 PR 2 ersatzlos entfallen.**
    //
    // Sie war die Antwort auf ein Fenster, das es nicht mehr gibt: Zwischen dem Löschen der
    // Episoden und dem Neuaufbau des Verzeichnisses stand früher kurzzeitig eine Serienkarte ohne
    // ihre Folgen, und ein Abbruch machte diesen Widerspruch dauerhaft. Der Ausweg war, das
    // Verzeichnis samt Ableitungsstempel VORHER zu entwerten — der fehlende Stempel wirkte dann
    // als persistiertes „Import unvollständig"-Signal für die Selbstheilung.
    //
    // Seit der Umschwenk den neuen Bestand daneben aufbaut, entsteht dieses Fenster gar nicht
    // mehr: Kanäle, Kategorien und Verzeichnis werden gemeinsam sichtbar, ein Abbruch lässt den
    // alten, in sich stimmigen Stand vollständig stehen. Der Mechanismus hätte danach nur noch
    // einen Effekt — er würde den intakten alten Bestand wegwerfen, bevor der neue überhaupt
    // geschrieben ist. Genau das soll das Verfahren verhindern.
    //
    // Der Vermerk bleibt hier stehen, weil die zugehörige Begründungskette an mehreren Stellen
    // referenziert ist und ein späterer Leser sonst einen verschwundenen Schutz vermuten müsste.

    /// Räumt alle Verzeichnis-Zeilen einer Quelle — auch aus `removeAll(sourceID:)` gerufen.
    func deleteExistingSeries(sourceID: UUID) throws {
        try modelContext.delete(model: CachedSeries.self, where: #Predicate { $0.sourceID == sourceID })
    }

    // MARK: - Ableitungs-Versionsstempel (B-503, `CachedSeriesDerivation`)
    //
    // Die Selbstheilung selbst (`healSeriesIfNeeded`, `rederiveSeriesChannels`) lebt seit B-528
    // in `SeriesDirectoryReheal.swift` (T-007-Muster, file_length-Cap dieser Datei) — reine
    // Struktur-Aufteilung, keine Verhaltensänderung.

    /// Upsert auf die aktuelle `SeriesGrouping.derivationVersion` — speichert NICHT selbst,
    /// der Aufrufer schließt mit einem `save()` ab.
    func stampDerivationVersion(sourceID: UUID) throws {
        if let existing = try existingDerivation(sourceID: sourceID) {
            existing.version = SeriesGrouping.derivationVersion
        } else {
            modelContext.insert(
                CachedSeriesDerivation(sourceID: sourceID, version: SeriesGrouping.derivationVersion)
            )
        }
    }

    /// Räumt den Stempel einer Quelle — aus `removeAll(sourceID:)` gerufen (Konsistenz:
    /// kein Cache-Rest überlebt eine Quellen-Löschung, analog `removeSourceMeta`).
    func removeDerivationVersion(sourceID: UUID) throws {
        try modelContext.delete(
            model: CachedSeriesDerivation.self, where: #Predicate { $0.sourceID == sourceID }
        )
    }

    /// B-726 PR 1: Räumt die Episoden-Erinnerung einer Quelle — aus `removeAllLocked(sourceID:)`
    /// gerufen. Ohne diese Räumung würde eine später neu angelegte Quelle mit derselben `sourceID`
    /// (z. B. nach Löschen und Neuanlage) fälschlich Erinnerungszeilen der gelöschten Quelle erben
    /// und deren Episoden für ihren eigenen, noch gänzlich neuen Bestand als „schon bekannt"
    /// behandeln. In diesem PR schreibt noch niemand in die Tabelle — die Räumung ist dennoch
    /// bereits vollständig, damit sie mit dem Schreibpfad aus PR 2 sofort greift.
    func removeSeriesEpisodeMemory(sourceID: UUID) throws {
        try modelContext.delete(
            model: CachedSeriesEpisodeMemory.self, where: #Predicate { $0.sourceID == sourceID }
        )
    }

    /// Intern statt private (B-528, Datei-Split): `storedDerivationVersion` in
    /// `SeriesDirectoryReheal.swift` braucht denselben Lookup wie `stampDerivationVersion` hier.
    func existingDerivation(sourceID: UUID) throws -> CachedSeriesDerivation? {
        let descriptor = FetchDescriptor<CachedSeriesDerivation>(
            predicate: #Predicate { $0.sourceID == sourceID }
        )
        return try modelContext.fetch(descriptor).first
    }

    /// Leerer Alt-Titel → nil-Bucket (Legacy-Regel, siehe `ChannelGroupDirectory.foldEmptyGroupTitle`
    /// — dort `private`, also file-gebunden; bewusst kleine Dopplung statt Sichtbarkeits-Aufweitung).
    /// Intern statt private (B-528, Datei-Split): auch `rederiveSeriesChannels`
    /// (`SeriesDirectoryReheal.swift`) faltet Gruppentitel nach derselben Regel.
    static func foldEmptySeriesGroupTitle(_ raw: String?) -> String? {
        raw.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Provider liefern teils `""` statt `nil` für ein fehlendes Episoden-Logo (Muster
    /// `ImportMapping.nonEmpty`, hier lokal dupliziert — dort `private`, also file-gebunden).
    /// B-528 Fall B: „kein Logo" heißt `nil` ODER leerer String. Intern statt private
    /// (Datei-Split): auch der Rederive-Pfad (`SeriesDirectoryReheal.swift`) trägt Logos nach.
    static func nonEmptySeriesLogoURL(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    /// B-809: leere Beschreibungen zählen wie fehlende — analog zum Logo-Nachtrag.
    static func nonEmptySeriesPlot(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Intern statt private (B-528, Datei-Split): auch der Rederive-Pfad
/// (`SeriesDirectoryReheal.swift`) baut/vergleicht Verzeichnis-Identitäten.
struct SeriesIdentity: Hashable {
    let groupTitle: String?
    let seriesKey: String
}

/// Intern statt private (B-528, Datei-Split): auch der Rederive-Pfad
/// (`SeriesDirectoryReheal.swift`) sammelt Verzeichnis-Bausteine in diesem Typ.
struct SeriesBuilder {
    let displayTitle: String
    /// `var` (B-528 Fall B): eine spätere Episode mit Logo darf ein anfangs fehlendes Logo
    /// nachtragen — siehe `replaceSeriesDirectory`/`rederiveSeriesChannels`.
    var logoURL: String?
    var episodeCount: Int
    /// B-809: erste nicht-leere Episodenbeschreibung wird zur Serienbeschreibung.
    var plot: String?
}

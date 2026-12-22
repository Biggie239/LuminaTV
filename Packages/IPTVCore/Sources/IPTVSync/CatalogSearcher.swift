import Foundation
import SwiftData
import IPTVModels

/// Nach Art gruppierte Suchtreffer — Sendable über die Aktor-Grenze (Muster `ImportSummary`).
public struct SearchResults: Sendable, Equatable {
    public let live: [CachedChannelSnapshot]
    public let movies: [CachedChannelSnapshot]
    /// NUR Xtream-Serien: dort IST eine `.series`-Zeile die Serie. M3U-Serien stehen in
    /// `m3uSeries` (B-585) — deren `.series`-Zeilen sind einzelne Episoden-Dateien.
    public let series: [CachedChannelSnapshot]
    /// B-585: M3U-Serien als Verzeichnis-Treffer, eine Karte je Serie — dieselbe Quelle, aus der
    /// auch das Serien-Grid seine Karten baut (`CachedSeries`, B-425).
    public let m3uSeries: [CachedSeriesSnapshot]
    /// B-833: Welche Kanal-Treffer (`CachedChannelSnapshot.id`) Favoriten sind — Live, Filme und
    /// Xtream-Serien. Die Oberfläche markiert damit, ohne das ID-Format nachzubilden.
    public let favoriteChannelIDs: Set<String>
    /// B-833: Welche M3U-Serien-Treffer (`CachedSeriesSnapshot.id`) Favoriten sind.
    public let favoriteSeriesIDs: Set<String>
    /// B-908 P6-1: die Menge ausgeblendeter Kategorien, die dieser Lauf über `TitleListHiddenMark` las — die Lesemarke
    /// der Seite. Nur bei `titleMode` mit `isGrouping == true`, sonst `nil`; auch bei „alles gesperrt“ (dort gibt es
    /// keine Abfrage). Jeder andere Rückweg trägt sie, auch zu kurze Anfrage, keine Quelle und `limitPerKind <= 0`.
    /// Die Seite vergleicht sie vor der Übernahme mit der frisch gelesenen Menge; ein Ausblendungsbuch oder eine
    /// Revision gibt es nicht.
    public let hiddenMark: Set<HiddenGroupKey>?

    public static let empty = SearchResults(live: [], movies: [], series: [], m3uSeries: [])

    /// `m3uSeries` mit Default, damit Bestands-Aufrufer und -Tests unverändert übersetzen.
    public init(
        live: [CachedChannelSnapshot],
        movies: [CachedChannelSnapshot],
        series: [CachedChannelSnapshot],
        m3uSeries: [CachedSeriesSnapshot] = [],
        favoriteChannelIDs: Set<String> = [],
        favoriteSeriesIDs: Set<String> = [],
        hiddenMark: Set<HiddenGroupKey>? = nil
    ) {
        self.live = live
        self.movies = movies
        self.series = series
        self.m3uSeries = m3uSeries
        self.favoriteChannelIDs = favoriteChannelIDs
        self.favoriteSeriesIDs = favoriteSeriesIDs
        self.hiddenMark = hiddenMark
    }

    public var isEmpty: Bool { live.isEmpty && movies.isEmpty && series.isEmpty && m3uSeries.isEmpty }
}

/// Suche über den lokalen Kanal-Cache (Suchen-Tab, Design 2026-07-08): Titel ODER Gruppe,
/// case-insensitiv, quellen-sichtbar. Lebt als @ModelActor im Package (testbar, Bildschirm bleibt
/// dünn) — Bildschirm-`@Query` ist auf feste Filter ausgelegt, Suchtext ändert sich pro Tastendruck.
///
/// **Aufbau (strukturelle Neufassung, PR #213).** Früher lief EINE
/// gemischte Schleife über alle Arten und filterte danach in Swift. Ihre natürliche Bremse war
/// „alle drei Eimer voll" — die starb, als B-585 die M3U-Episoden unterdrückte: Der Serien-Eimer
/// füllt sich dann nie. Ersatzweise eingeführte Scan-Budgets mussten gleichzeitig die Gesamtarbeit
/// deckeln (Regel 7), das Ergebnis schützen („Sichtbarkeit VOR Deckel", PR-#28-Lektion) UND
/// Fairness zwischen den Arten wahren. Diese drei Ziele widersprechen sich, und jede Korrektur
/// erzeugte den nächsten Randfall (Aushungern, Vollscan, Aushungern der Arten untereinander).
///
/// Jetzt gilt: **je eine schmale Abfrage pro (sichtbarer Quelle × Trefferart)**. Dadurch
/// - enthält jeder Ergebnisstrom nur noch Kandidaten der richtigen Art → „Eimer voll" ist wieder
///   eine ehrliche, erreichbare Abbruchbedingung, ganz ohne Ergebnis-Budget;
/// - kann eine Art die andere nicht mehr aushungern (Live-Zeilen kommen in der Filme-Abfrage
///   schlicht nicht vor);
/// - betreten Zeilen fremder Quellen die Schleife nie (`sourceID ==` im Prädikat statt
///   Swift-Filter — das umgeht zugleich das unzuverlässige Array-`contains`, Design-Doc-Warnung);
/// - wandert die B-585-Unterdrückung in die ABFRAGE (`seriesKey == nil` für M3U-Serien) statt
///   nachgelagert Zeilen wegzuwerfen, die nie ein Treffer werden konnten.
///
/// Übrig bleibt `rawScanCap` als Not-Ventil mit genau EINEM Zweck: Es begrenzt die Arbeit, wenn
/// sehr viele Prädikat-Treffer an den Sichtbarkeitsfiltern scheitern. Es ist bewusst eine
/// Trunkierung und kein Ergebnis-Mechanismus (Test `notVentilTrunkiertBewusst`) und liegt weit
/// über jedem realistischen Treffersatz.
///
/// **Favoriten zuerst (B-833).** Passende Favoriten stehen je Art vorn und liegen GARANTIERT im
/// Ergebnis, auch wenn sie hinter dem Deckel lägen; der Deckel gilt innerhalb („alle Favoriten +
/// Nicht-Favoriten, bis `limit` voll"). Ihre Schranke ist die Favoriten-Tabelle selbst, bewusst
/// ohne eigenen Deckel. Details: `CatalogSearcher+Favorites.swift`.
@ModelActor
public actor CatalogSearcher {
    /// Öffentlicher Konstruktor (Muster `FavoriteRepository.make`): die Sichtbarkeit des von
    /// `@ModelActor` synthetisierten `init(modelContainer:)` variiert zwischen Toolchain-Ständen.
    public static func make(modelContainer: ModelContainer) -> CatalogSearcher {
        CatalogSearcher(modelContainer: modelContainer)
    }

    /// Entsteht außerhalb des Hauptthreads (Muster `ChannelCacheRepository.makeBackground`, B-972). Aufrufe aus einer
    /// Ansicht zusätzlich über `CatalogBackgroundRead.detached` führen, sonst liest der Aktor auf dem Hauptthread.
    public static func makeBackground(modelContainer: ModelContainer) async -> CatalogSearcher {
        await Task.detached(priority: .userInitiated) {
            CatalogSearcher(modelContainer: modelContainer)
        }.value
    }

    /// Mindestlänge der (getrimmten) Query — darunter leere Ergebnisse (UI zeigt den Hinweis;
    /// die Regel lebt hier, damit sie getestet ist).
    public static let minimumQueryLength = 2

    /// Not-Ventil je Abfrage (s. Typ-Doku). Bewusst hoch: Ein normales Ergebnis erreicht es nie.
    static let defaultRawScanCap = 20_000

    /// `excludesAdultGroups` (B-838): blendet Treffer aus Erwachsenen-Kategorien aus, auch
    /// Favoriten. Der aktive Weg ist `GenerationLockFilter` (`LockedRead` mit
    /// `alsoExcludesRecognizedAdult`); `adultGroupKeys` hat nur noch einen Testaufrufer. Nur die
    /// Suche kennt diesen Filter.
    ///
    /// `kinds` (B-877): nur diese Arten werden durchsucht; ohne `.series` entfallen auch die
    /// M3U-Serien-Verzeichnistreffer. Standard: alle Arten.
    ///
    /// `locks` (B-876, Schicht B): Gesperrte Kategorien und einzeln gesperrte Sender kommen nie in
    /// den Ergebnisstrom. Das Urteil fällt **in der Konsistenz-Klammer jeder Treffer-Abfrage**
    /// (`GenerationLockFilter`, Generation der Klammer) und wird **vor** dem Deckel angewandt,
    /// verdrängt also keine sichtbaren Treffer; es gibt keine vorab gelesene Ausschlussmenge. Der
    /// Vorgabewert `.off` ist ein striktes No-op (keine zusätzliche Abfrage). Bei greifender Sperre
    /// **gewinnt die Sperre** über den B-838-Schalter (beides wirkt als Vereinigung); bei offener
    /// Sitzung (`.unlocked`) gilt der Schalter wie bisher.
    ///
    /// `m3uSourceIDs` (B-585) markiert die Quellen, deren `.series`-Zeilen EPISODEN sind. Für sie
    /// liefert das Serien-Verzeichnis die Treffer (`m3uSeries`), und die Kanal-Abfrage beschränkt
    /// sich auf Zeilen OHNE `seriesKey` — echte Einzeldateien, die kein Verzeichnis vertreten kann
    /// und die weiterhin direkt abspielbar bleiben müssen (Klasse B-410 Teil 2).
    public func search(
        query: String,
        visibleSourceIDs: [UUID],
        m3uSourceIDs: [UUID] = [],
        limitPerKind: Int = 30,
        excludesAdultGroups: Bool = false,
        kinds: Set<ChannelKind> = Set(ChannelKind.allCases),
        locks: ContentLockSnapshot = .off,
        titleMode: TitleListMode? = nil
    ) throws -> SearchResults {
        try search(
            query: query, visibleSourceIDs: visibleSourceIDs, m3uSourceIDs: m3uSourceIDs,
            limitPerKind: limitPerKind, excludesAdultGroups: excludesAdultGroups,
            kinds: kinds, rawScanCap: Self.defaultRawScanCap, locks: locks, titleMode: titleMode
        )
    }

    /// Testnaht für das Not-Ventil (nicht öffentlich): Nur so lässt sich die bewusste Trunkierung
    /// festhalten, ohne im Test 20 000 Zeilen anzulegen.
    func search(
        query: String,
        visibleSourceIDs: [UUID],
        m3uSourceIDs: [UUID] = [],
        limitPerKind: Int = 30,
        excludesAdultGroups: Bool = false,
        kinds: Set<ChannelKind> = Set(ChannelKind.allCases),
        rawScanCap: Int,
        favoriteChannelFetch: CatalogFavoriteChannelFetch? = nil,
        locks: ContentLockSnapshot = .off,
        generationReader: ChannelFetch.GenerationReader? = nil,
        titleMode: TitleListMode? = nil
    ) throws -> SearchResults {
        // B-908 P6-1: „Aus" hat genau eine Form. Ein Modus mit `isGrouping == false` ist dasselbe wie kein Modus:
        // gleicher Weg, gleiche Karten, keine Lesemarke.
        let titleMode = titleMode.flatMap { $0.isGrouping ? $0 : nil }
        // B-876: „Alles gesperrt" liefert nichts — ohne eine einzige Abfrage, auch ohne Lesemarke (`hiddenMark == nil`).
        if case .lockEverything = locks { return .empty }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= Self.minimumQueryLength, !visibleSourceIDs.isEmpty, limitPerKind > 0 else {
            return try earlyResult(titleMode: titleMode, visibleSourceIDs: visibleSourceIDs)
        }
        // Reihenfolge der Aufrufer beibehalten, Duplikate entfernen — die Zusammenführung sortiert
        // ohnehin nach Namen, aber ein doppelt übergebener Bezeichner darf nicht doppelt abfragen.
        var seenSources = Set<UUID>()
        let sources = visibleSourceIDs.filter { seenSources.insert($0).inserted }
        let m3uVisible = Set(m3uSourceIDs).intersection(Set(sources))
        // B-426: Treffer aus ausgeblendeten Kategorien fallen raus — kleine Tabelle, ein Fetch.
        let hiddenKeys = try hiddenGroupKeys(visibleSourceIDs: Set(sources))
        // B-838 und B-876: Schalter und Sperre fällen ihr Urteil erst in der Klammer der jeweiligen
        // Treffer-Abfrage (`ScanContext.locks`) — Scan, Favoriten und Serien-Verzeichnis prüfen es
        // über `isVisibleEntry`, ohne eigenen Pfad und ohne vorab gelesene Menge.

        var live: [CachedChannelSnapshot] = []
        var movies: [CachedChannelSnapshot] = []
        var series: [CachedChannelSnapshot] = []
        var directory: [CachedSeriesSnapshot] = []
        let scan = ScanContext(
            trimmed: trimmed, hiddenKeys: hiddenKeys, limit: limitPerKind, rawScanCap: rawScanCap,
            favorites: try favoriteKeys(visibleSourceIDs: Set(sources)),
            favoriteChannelFetch: favoriteChannelFetch, locks: locks,
            excludesAdultGroups: excludesAdultGroups, generationReader: generationReader,
            titleMode: titleMode
        )
        for sourceID in sources {
            let isM3U = m3uVisible.contains(sourceID)
            let hits = try kindHits(sourceID: sourceID, isM3U: isM3U, kinds: kinds, scan: scan)
            live += hits.live
            movies += hits.movies
            series += hits.series
            directory += hits.directory
        }
        // `series` und `m3uSeries` speisen EINE „Serien"-Reihe. Getrennt
        // gedeckelt wären es bis zu 2 × `limitPerKind` Einträge, und die Reihenfolge folgte der
        // Verkettung statt den Namen. Deshalb tragen beide Ströme EINEN gemeinsamen Deckel und
        // werden dafür gemeinsam nach Namen geordnet.
        let isFavoriteChannel = scan.favorites.isFavorite(_:) as (CachedChannelSnapshot) -> Bool
        let isFavoriteSeries = scan.favorites.isFavorite(_:) as (CachedSeriesSnapshot) -> Bool
        let seriesKind = mergedSeriesKind(
            series, directory, limit: limitPerKind,
            isFavoriteChannel: isFavoriteChannel, isFavoriteSeries: isFavoriteSeries
        )
        let keptLive = merged(live, limit: limitPerKind, isFavorite: isFavoriteChannel)
        let keptMovies = merged(movies, limit: limitPerKind, isFavorite: isFavoriteChannel)
        return SearchResults(
            live: keptLive,
            movies: keptMovies,
            series: seriesKind.channels,
            m3uSeries: seriesKind.directory,
            favoriteChannelIDs: Set(
                (keptLive + keptMovies + seriesKind.channels).filter(isFavoriteChannel).map(\.id)
            ),
            favoriteSeriesIDs: Set(seriesKind.directory.filter(isFavoriteSeries).map(\.id)),
            hiddenMark: titleMode == nil ? nil : hiddenKeys
        )
    }
}

/// Die Treffer einer Quelle, getrennt nach Art (B-877).
struct KindHits {
    let live: [CachedChannelSnapshot]
    let movies: [CachedChannelSnapshot]
    let series: [CachedChannelSnapshot]
    let directory: [CachedSeriesSnapshot]
}

extension CatalogSearcher {
    /// Die Treffer einer Quelle über die gewünschten Arten. B-877: Ausgeblendete Arten werden gar
    /// nicht erst abgefragt, ohne `.series` entfällt auch das M3U-Serien-Verzeichnis.
    fileprivate func kindHits(
        sourceID: UUID, isM3U: Bool, kinds: Set<ChannelKind>, scan: ScanContext
    ) throws -> KindHits {
        let live = kinds.contains(.live)
            ? try channelHits(sourceID: sourceID, kind: .live, orphanSeriesOnly: false, scan: scan) : []
        let movies = kinds.contains(.vod)
            ? try channelHits(sourceID: sourceID, kind: .vod, orphanSeriesOnly: false, scan: scan) : []
        let series = kinds.contains(.series)
            ? try channelHits(sourceID: sourceID, kind: .series, orphanSeriesOnly: isM3U, scan: scan) : []
        let directory = isM3U && kinds.contains(.series)
            ? try directoryHits(sourceID: sourceID, scan: scan) : []
        return KindHits(live: live, movies: movies, series: series, directory: directory)
    }
}

// MARK: - Eine Abfrage je (Quelle × Art)

/// Was jede Teilabfrage gleichermaßen braucht — gebündelt, damit die Helfer wenige Parameter haben.
struct ScanContext {
    let trimmed: String
    let hiddenKeys: Set<HiddenGroupKey>
    let limit: Int
    let rawScanCap: Int
    /// B-833: Favoriten sichtbarer Quellen (Bestands-Aufrufer ohne Favoriten behalten den Default).
    var favorites: CatalogFavoriteKeys = .empty
    /// B-833: Test-Zugang für einen eingespielten Lesefehler der Favoriten-Auflösung
    /// (Muster `TrendingMatchRehydrator`); `nil` = die echte Abfrage.
    var favoriteChannelFetch: CatalogFavoriteChannelFetch?
    /// B-876: der Sperrstand. Das Urteil fällt je Klammer (`GenerationLockFilter.make`).
    var locks: ContentLockSnapshot = .off
    /// B-838: der Suchschalter „Erwachsenen-Kategorien ausblenden" (wirkt als Vereinigung mit `locks`).
    var excludesAdultGroups = false
    /// Testnaht der Marker-Lesung (`ChannelFetch.readConsistently`); `nil` = die echte Lesung.
    var generationReader: ChannelFetch.GenerationReader?
    /// B-908 P6-1: die Betriebsart der Titel-Listen, einmal je Lauf gelesen. `nil` = der heutige Weg.
    var titleMode: TitleListMode?

    /// Die gesperrte Lesung einer (Quelle × Art): Klammer und Urteil in einem (`LockedRead.run`).
    func lockedRead(sourceID: UUID, kind: ChannelKind) -> LockedRead {
        LockedRead(
            sourceID: sourceID, kind: kind, locks: locks,
            alsoExcludesRecognizedAdult: excludesAdultGroups, generationReader: generationReader
        )
    }
}

// Intern statt `private` seit B-724 (Muster der Datei-Splits in diesem Paket): Die
// Zusammenführung der beiden Serien-Ströme trägt die Ordnung, die die Oberfläche danach
// wiederherstellt — die Fehlerklasse aus PR #213. Sie braucht einen Test, und der kommt aus dem
// Testziel dieses Moduls. Die Sichtbarkeit endet am Modul; öffentlich wird nichts.
extension CatalogSearcher {
    /// Kanal-Treffer EINER Quelle und EINER Art. Terminiert natürlich, sobald der Eimer voll ist —
    /// dafür braucht es kein Ergebnis-Budget mehr (s. Typ-Doku).
    ///
    /// `orphanSeriesOnly` (B-585): Bei M3U-Quellen liefert diese Abfrage nur `.series`-Zeilen OHNE
    /// `seriesKey`. Zeilen MIT Schlüssel vertritt das Verzeichnis (`directoryHits`); sie hier
    /// wegzuwerfen wäre nicht nur unnötige Arbeit, sondern hat in früheren Fassungen auch die
    /// Waisen mitgerissen.
    ///
    /// Kein `fetchLimit`: Der Deckel greift NACH den Sichtbarkeitsfiltern, sonst schneiden
    /// unsichtbare Treffer sichtbare ab (PR-#28-Lektion).
    ///
    /// **Die Konsistenz-Klammer liegt um den GESAMTEN Durchlauf** (B-612), nicht um den Fetch: Der
    /// gebatchte Durchlauf holt seine Seiten nach und nach: Schaltet ein Import mittendrin um,
    /// stammten die späteren Seiten aus einem geräumten Bestand. Die Nachprüfung am Ende deckt
    /// genau dieses Fenster ab.
    ///
    /// **Ein Wurf ist hier die richtige Folge.** Er erreicht die Oberfläche als fehlgeschlagene
    /// Suche; der nächste Tastendruck versucht es erneut. Ein leeres Ergebnis wäre dagegen von
    /// „nichts gefunden" nicht zu unterscheiden — und würde einen laufenden Import als leeren
    /// Katalog ausgeben.
    func channelHits(
        sourceID: UUID, kind: ChannelKind, orphanSeriesOnly: Bool, scan: ScanContext
    ) throws -> [CachedChannelSnapshot] {
        // B-876: das Urteil entsteht in DERSELBEN Klammer und Generation wie die Zeilen unten.
        try scan.lockedRead(sourceID: sourceID, kind: kind).run(in: modelContext) { activeGeneration, lockFilter in
            // B-724: dasselbe Gate wie im Raster. Abfrage-Sortierung UND der Vergleich in
            // `merged`/`mergedSeriesKind` müssen denselben Schlüssel tragen (PR #213) — der
            // Schlüssel reist deshalb im Snapshot mit, statt an zwei Orten neu entschieden zu werden.
            let usesSortTitle = try ChannelFetch.usesSortTitle(
                sourceID: sourceID, kind: kind, in: modelContext
            )
            let descriptor = channelDescriptor(
                scope: ChannelFetch.Scope(
                    sourceID: sourceID, kind: kind, activeGeneration: activeGeneration
                ),
                trimmed: scan.trimmed, orphanSeriesOnly: orphanSeriesOnly,
                usesSortTitle: usesSortTitle
            )
            // B-833: Favoriten dieser (Quelle × Art) zuerst, aus DERSELBEN Generation wie der Scan.
            let favorites = try favoriteChannelHits(
                scope: ChannelFetch.Scope(
                    sourceID: sourceID, kind: kind, activeGeneration: activeGeneration
                ),
                orphanSeriesOnly: orphanSeriesOnly, scan: scan, usesSortTitle: usesSortTitle,
                lockFilter: lockFilter
            )
            // B-908 P6-1: In Betriebsart vertritt eine Karte den Titel; `nil` heißt der Durchlauf unten.
            if let bundled = try bundledChannelHits(
                TitleChannelPass(
                    scope: ChannelFetch.Scope(sourceID: sourceID, kind: kind, activeGeneration: activeGeneration),
                    descriptor: descriptor, usesSortTitle: usesSortTitle, lockFilter: lockFilter,
                    favorites: favorites
                ),
                orphanSeriesOnly: orphanSeriesOnly, scan: scan
            ) { return bundled }
            var hits: [CachedChannelSnapshot] = []
            var inspected = 0
            try modelContext.forEachRowEagerly(descriptor, chunkSize: 64, limit: scan.rawScanCap) { row in
                // Abbruch beobachten: der Aktor ist seriell — eine
                // breite Alt-Suche würde sonst weiterlaufen und die Suche zur neueren Eingabe
                // blockieren, obwohl SwiftUI ihre Task längst abgebrochen hat.
                try Task.checkCancellation()
                inspected += 1
                guard inspected <= scan.rawScanCap else { return .stop }
                // Favoriten stehen schon vorn — hier nicht ein zweites Mal.
                guard !favorites.resolvedStreamIDs.contains(row.streamID) else { return .next }
                guard isVisibleEntry(
                    name: row.name, groupTitle: row.groupTitle, sourceID: sourceID,
                    kind: kind, hiddenKeys: scan.hiddenKeys,
                    streamID: row.streamID, lockFilter: lockFilter
                ) else { return .next }
                hits.append(CachedChannelSnapshot(
                    copying: row, sortKey: usesSortTitle ? row.sortTitle : row.name
                ))
                if hits.count >= scan.limit { return .stop }
                return .next
            }
            return favorites.hits + hits
        }
    }

    /// Serien-Verzeichnis EINER M3U-Quelle (B-425) — dieselbe Quelle, aus der auch das Serien-Grid
    /// seine Karten baut. Titel ODER Gruppe wie die Kanal-Suche: Die Suche nach einem KATEGORIE-
    /// Namen ist bestehendes Verhalten und darf nicht verschwinden, nur weil die Episoden-Zeilen
    /// unterdrückt werden.
    ///
    /// Was der Produktentscheid zu B-585 bewusst aufgibt: ein Begriff, der ausschließlich im
    /// EPISODEN-Namen steht („S01 E05"), liefert keinen Treffer mehr.
    func directoryHits(sourceID: UUID, scan: ScanContext) throws -> [CachedSeriesSnapshot] {
        // Konsistenz-Klammer um den GESAMTEN gebatchten Durchlauf, wie bei `channelHits` (B-612).
        try scan.lockedRead(sourceID: sourceID, kind: .series).run(in: modelContext) { activeGeneration, lockFilter in
            let usesSortTitle = try ChannelFetch.usesSortTitle(
                sourceID: sourceID, kind: .series, in: modelContext
            )
            let descriptor = SeriesFetch.searchCandidates(
                scope: SeriesFetch.Scope(sourceID: sourceID, activeGeneration: activeGeneration),
                trimmed: scan.trimmed, usesSortTitle: usesSortTitle
            )
            // B-908 P6-1: Der Verzeichnis-Stempel wird VOR den Favoriten gelesen: Deren Kennungen liegen im Fenster
            // „Stempel vorher und nachher“ (nur in Betriebsart; sonst keine zusätzliche Abfrage).
            let stampWasCurrent = try bundledDirectoryStampIsCurrent(sourceID: sourceID, scan: scan)
            let favorites = try favoriteDirectoryHits(
                sourceID: sourceID, scan: scan, activeGeneration: activeGeneration,
                usesSortTitle: usesSortTitle, lockFilter: lockFilter
            )
            // In Betriebsart vertritt eine Karte den Titel; `nil` heißt der Durchlauf unten.
            if let bundled = try bundledDirectoryHits(TitleDirectoryPass(
                descriptor: descriptor, sourceID: sourceID, usesSortTitle: usesSortTitle,
                favorites: favorites, lockFilter: lockFilter, stampWasCurrent: stampWasCurrent
            ), scan: scan) { return bundled }
            var hits: [CachedSeriesSnapshot] = []
            var inspected = 0
            try modelContext.forEachRowEagerly(descriptor, chunkSize: 64, limit: scan.rawScanCap) { row in
                try Task.checkCancellation()
                inspected += 1
                guard inspected <= scan.rawScanCap else { return .stop }
                guard !favorites.resolved.contains(CatalogFavoriteKeys.Series(
                    sourceID: sourceID,
                    groupTitle: FavoriteRepository.foldedSeriesGroup(row.groupTitle),
                    seriesKey: row.seriesKey
                )) else { return .next }
                guard isVisibleEntry(
                    name: row.displayTitle, groupTitle: row.groupTitle, sourceID: sourceID,
                    kind: .series, hiddenKeys: scan.hiddenKeys, lockFilter: lockFilter
                ) else { return .next }
                hits.append(CachedSeriesSnapshot(
                    sourceID: sourceID,
                    groupTitle: row.groupTitle,
                    seriesKey: row.seriesKey,
                    displayTitle: row.displayTitle,
                    sortKey: usesSortTitle ? row.sortTitle : row.displayTitle,
                    logoURL: row.logoURL,
                    episodeCount: row.episodeCount,
                    // B-726: Ohne diesen Wert trägt der Treffer kein „NEU" — die Kartenansicht
                    // liest ihn über `newBadgeDate`, und ein weggelassenes Feld sieht dort
                    // genauso aus wie „nicht neu".
                    firstSeenAt: row.firstSeenAt,
                    plot: row.plot,
                    titleKey: row.titleKey
                ))
                if hits.count >= scan.limit { return .stop }
                return .next
            }
            return favorites.hits + hits
        }
    }

    /// Bleibt als benannter Zugang dieses Aktors bestehen; gebaut wird der Deskriptor seit Schritt 6
    /// in `ChannelFetch`, samt Begründung für `includePendingChanges = false` und für die beiden
    /// getrennten Prädikat-Zweige.
    func channelDescriptor(
        scope: ChannelFetch.Scope, trimmed: String, orphanSeriesOnly: Bool, usesSortTitle: Bool
    ) -> FetchDescriptor<CachedChannel> {
        ChannelFetch.searchCandidates(
            scope: scope, trimmed: trimmed, orphanSeriesOnly: orphanSeriesOnly,
            usesSortTitle: usesSortTitle
        )
    }

    /// Quellenübergreifend zusammenführen und auf den Deckel je Art kappen.
    ///
    /// **Dieselbe Ordnung wie die Abfrage**: Die
    /// Teilabfragen schneiden bereits bei `limit` ab. Griffe hier eine ANDERE Vergleichsregel,
    /// wäre die Auswahl nicht mehr die vorderste des angezeigten Bestands — ein Eintrag könnte
    /// dauerhaft verschwinden.
    ///
    /// **Gemessen, nicht angenommen** (Test `abfrageUndZusammenfuehrungTeilenDieselbeOrdnung`):
    /// SwiftData sortiert `SortDescriptor(\.name)` NATÜRLICH — bei „Show 1", „Show 10", „Show 2"
    /// liefert die Abfrage mit `limit: 2` tatsächlich „Show 1", „Show 2", nicht „Show 1",
    /// „Show 10". Ein zeichenweiser `<`-Vergleich wäre hier also die ABWEICHENDE Regel und würde
    /// den Fehler erst erzeugen. Deshalb `localizedStandardCompare`, passend zur Datenbank.
    ///
    /// **B-833:** Nach der Ordnung stehen Favoriten vorn (untereinander in derselben Ordnung), die
    /// übrigen werden auf `limit − Favoriten` gekappt (`favoritesFirst`). Ohne `isFavorite`
    /// entspricht das exakt dem bisherigen Verhalten.
    func merged(
        _ hits: [CachedChannelSnapshot], limit: Int,
        isFavorite: (CachedChannelSnapshot) -> Bool = { _ in false }
    ) -> [CachedChannelSnapshot] {
        Self.favoritesFirst(
            hits.sorted { $0.sortKey.localizedStandardCompare($1.sortKey) == .orderedAscending },
            limit: limit, isFavorite: isFavorite
        )
    }

    /// Beide Serien-Ströme unter EINEN Deckel. Sie speisen dieselbe Reihe:
    /// `channels` sind Waisen-Zeilen ohne `seriesKey` (und Xtream-Serien), `directory` die
    /// Verzeichnis-Treffer. Getrennte Deckel ergäben doppelt so viele Einträge wie versprochen und
    /// eine Reihenfolge, die der Verkettung folgt statt den Namen. Deshalb: gemeinsam nach Namen
    /// ordnen, gemeinsam kappen, danach wieder nach Typ trennen — die Aufteilung ist nur der
    /// Transport, der Deckel gilt der Art.
    ///
    /// **B-833:** Der gemeinsame Deckel gilt für beide Ströme zusammen; Favoriten beider Ströme
    /// stehen vorn, die übrigen füllen den Rest (`favoritesFirst`).
    func mergedSeriesKind(
        _ channels: [CachedChannelSnapshot], _ directory: [CachedSeriesSnapshot], limit: Int,
        isFavoriteChannel: (CachedChannelSnapshot) -> Bool = { _ in false },
        isFavoriteSeries: (CachedSeriesSnapshot) -> Bool = { _ in false }
    ) -> (channels: [CachedChannelSnapshot], directory: [CachedSeriesSnapshot]) {
        enum Entry {
            case channel(CachedChannelSnapshot)
            case series(CachedSeriesSnapshot)
        }
        let combined: [(title: String, entry: Entry)] =
            channels.map { (title: $0.sortKey, entry: Entry.channel($0)) }
            + directory.map { (title: $0.sortKey, entry: Entry.series($0)) }
        var keptChannels: [CachedChannelSnapshot] = []
        var keptDirectory: [CachedSeriesSnapshot] = []
        // Wie in `merged(_:limit:)` — dieselbe (natürliche) Ordnung wie die Abfragen, s. dort.
        let ordered = combined
            .sorted(by: { $0.title.localizedStandardCompare($1.title) == .orderedAscending })
        for item in Self.favoritesFirst(ordered, limit: limit, isFavorite: { item in
            switch item.entry {
            case .channel(let channel): isFavoriteChannel(channel)
            case .series(let series): isFavoriteSeries(series)
            }
        }) {
            switch item.entry {
            case .channel(let channel): keptChannels.append(channel)
            case .series(let series): keptDirectory.append(series)
            }
        }
        return (keptChannels, keptDirectory)
    }

    /// Gemeinsame Sichtbarkeitsregeln für Kanal- UND Verzeichnis-Treffer:
    /// - Leeren Alt-Titel in den `nil`-Bucket falten — dieselbe Legacy-Regel
    ///   wie das Gruppen-Verzeichnis, sonst überleben `""`-Zeilen das Ausblenden von „Ohne Gruppe".
    /// - B-563: `###` ist ein Anbieter-Marker für eine vollständig unsichtbare Kategorie.
    /// Alle Checks liegen VOR dem Deckel, damit verborgene Treffer sichtbare nicht verdrängen
    /// (PR-#28-Lektion).
    ///
    /// B-876: `lockFilter` ist das Urteil der Klammer, aus der die Zeile stammt; mit `streamID` prüft
    /// es zusätzlich die Einzelsperre eines Senders (Verzeichnis-Treffer haben keine und übergeben
    /// nichts).
    func isVisibleEntry(
        name: String, groupTitle: String?, sourceID: UUID, kind: ChannelKind,
        hiddenKeys: Set<HiddenGroupKey>, streamID: String? = nil,
        lockFilter: GenerationLockFilter? = nil
    ) -> Bool {
        let foldedGroupTitle = groupTitle.flatMap { $0.isEmpty ? nil : $0 }
        guard ChannelGroupVisibility.isVisibleGroupTitle(foldedGroupTitle) else { return false }
        guard !hiddenKeys.contains(
            HiddenGroupKey(sourceID: sourceID, kind: kind, groupTitle: foldedGroupTitle)
        ) else { return false }
        if let lockFilter {
            let allowed = streamID.map { lockFilter.allows(streamID: $0, groupTitle: foldedGroupTitle) }
                ?? lockFilter.allows(groupTitle: foldedGroupTitle)
            guard allowed else { return false }
        }
        return ChannelTitleFilter.isVisibleChannelTitle(name)
    }

    /// Ausblende-Menge über alle Kinds (B-426, Muster `ChannelGroupDirectory.hiddenGroupKeys`).
    ///
    /// P6-1: Der Schlüsselbauer ist `TitleListHiddenMark` — dieselbe Menge, die eine Fläche als Lesemarke trägt.
    func hiddenGroupKeys(visibleSourceIDs: Set<UUID>) throws -> Set<HiddenGroupKey> {
        try TitleListHiddenMark.read(in: modelContext, sourceIDs: visibleSourceIDs)
    }
}

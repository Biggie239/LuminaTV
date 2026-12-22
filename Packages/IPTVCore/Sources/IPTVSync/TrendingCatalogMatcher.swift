import Foundation
import SwiftData
import IPTVModels

/// Ergebnis eines Trend-Abgleichs (B-780, Plan Abschnitt 2, Schritt 4) — Sendable, Wert, kein
/// `@Model`-Objekt verlässt je den Aktor. `.xtreamSeries` und `.m3uSeries` sind bewusst getrennte
/// Fälle: Eine Xtream-`.series`-Zeile IST die Serie, eine M3U-Serie kommt aus dem Verzeichnis
/// (`CachedSeries`) — beide Aufrufer der Oberfläche (PR 3) brauchen unterschiedliche Sprungziele.
public enum TrendingResolution: Sendable, Equatable {
    case movie([CachedChannelSnapshot])
    case xtreamSeries([CachedChannelSnapshot])
    case m3uSeries([CachedSeriesSnapshot])
    case miss
}

/// Gleicht einen STAPEL Trend-Einträge gegen EINE Quelle ab (B-780, Plan Abschnitt 2) —
/// `@ModelActor`, Muster `CatalogSearcher`. Kennt weder die Metadatenquelle noch den `TitleEnrichmentStore`: Die
/// Nadeln (Titel, Jahr, Alias-Jahr-Rückfall) baut `TrendingCatalogResolver` (IPTVMetadata) und
/// übergibt sie fertig — dieser Aktor tut ausschließlich den Katalog-Scan und den reinen Abgleich
/// (`TrendingMatchRule`).
///
/// **Ein Scan pro (Quelle, Art, Generation) je Aufruf, nicht je Eintrag** (Plan, Befund B):
/// Zwanzig Trend-Einträge dürfen nicht zwanzig volle Tabellen-Scans auslösen. Statt eines
/// dauerhaften Roh-Zeilen-Speichers (hielt bei ~50.000 Zeilen je Schlüssel
/// zweistellige Megabyte über die gesamte Aktor-Lebensdauer, nie freigegeben) heben die
/// `resolveMovies(entries:sourceID:)`/`resolveSeries(entries:sourceID:)`-Methoden die Auflösung
/// von „ein Eintrag" auf „ein Stapel Einträge": Ein Aufruf scannt GENAU EINMAL und prüft im
/// selben Durchlauf alle Nadeln aller Einträge. Die Roh-Zeilen leben nur für die Dauer dieses
/// einen Aufrufs und werden danach freigegeben — der Aufrufer (Rail-Bau, PR 3) sammelt die
/// Einträge einer Liste VOR dem Aufruf, statt sie einzeln durchzureichen. Die
/// Einzeleintrag-Methoden bleiben als dünne Stapel-von-eins-Hülle erhalten, damit ein Aufrufer
/// mit nur einem Eintrag keine Sonderbehandlung braucht.
///
/// **Eine Konsistenz-Klammer um den GANZEN Aufruf** (B-782): Scan, Abgleich
/// und Materialisierung der Treffer liegen zusammen in einer `readConsistently`-Klammer. Vorher
/// hatten Scan und Materialisierung je eine eigene — zwei für sich konsistente Lesevorgänge, die
/// zusammen keinen konsistenten ergeben. Ein Import mitten im Abgleich ließ die Treffer-Identitäten
/// aus dem einen und die zurückgegebenen Zeilen aus dem anderen Bestand stammen; aus einem Treffer
/// konnte so eine gemeldete Lücke werden. Wer hier eine Abfrage ergänzt, hält sie **innerhalb**
/// dieser Klammer und reicht die `generation` durch, statt sie sich selbst zu holen.
@ModelActor
public actor TrendingCatalogMatcher {
    /// Öffentlicher Konstruktor (Muster `CatalogSearcher.make`): die Sichtbarkeit des von
    /// `@ModelActor` synthetisierten `init(modelContainer:)` variiert zwischen Toolchain-Ständen.
    public static func make(modelContainer: ModelContainer) -> TrendingCatalogMatcher {
        TrendingCatalogMatcher(modelContainer: modelContainer)
    }

    /// Not-Ventil wie `CatalogSearcher.defaultRawScanCap`, aber für die GANZE Scheibe (Plan,
    /// Schritt 2: „hoch genug für die ganze Scheibe, 200.000"). Bewusst eine Trunkierung, kein
    /// Ergebnis-Mechanismus.
    public static let defaultScanCap = 200_000

    /// Deckel je Treffer: höchstens 24 Fassungen desselben Titels werden materialisiert (Plan,
    /// Schritt 3, „wo das schiefgehen kann" Nr. 9 — ein `confirmationDialog` mit mehr Knöpfen
    /// wäre auf tvOS nicht mehr bedienbar).
    public static let maxResolvedVersions = 24

    /// Ein Trend-Film mit seinen Nadeln — Ergebnis von `TrendingCatalogResolver`.
    public struct MovieEntry: Sendable {
        public let needles: Set<TrendingMatchRule.Needle>
        public let expectedYear: Int?
        /// Jahr aus dem Alias-Schlüssel (Befund A) — Rückfall, wenn der Katalogname selbst kein
        /// Jahr trägt.
        public let aliasYearFallback: Int?
        /// B-902 PR 6: Die TMDB-Nummer des Trend-Titels. Trägt eine Katalogzeile **dieselbe** Nummer
        /// (`CachedChannel.providerTMDBID`), ist das ein exakter Treffer — vor jeder Titelregel.
        public let providerTMDBID: Int?

        public init(
            needles: Set<TrendingMatchRule.Needle>, expectedYear: Int?, aliasYearFallback: Int?,
            providerTMDBID: Int? = nil
        ) {
            self.needles = needles
            self.expectedYear = expectedYear
            self.aliasYearFallback = aliasYearFallback
            self.providerTMDBID = providerTMDBID
        }
    }

    /// Eine Trend-Serie mit ihren Nadeln — ohne Jahr (Serien-Regel).
    public struct SeriesEntry: Sendable {
        public let needles: Set<TrendingMatchRule.Needle>
        /// Wie bei `MovieEntry`; gilt nur für Zeilen mit Kennung (Xtream), nicht für das M3U-Verzeichnis.
        public let providerTMDBID: Int?

        public init(needles: Set<TrendingMatchRule.Needle>, providerTMDBID: Int? = nil) {
            self.needles = needles
            self.providerTMDBID = providerTMDBID
        }
    }

    /// Roh-Zeile aus dem Scan — nur die vier Spalten, die der Abgleich braucht. `nameLowercased`
    /// wird EINMAL beim Scannen berechnet: Der Kennwort-Vorfilter lief vorher
    /// je Trend-Eintrag über `row.name.lowercased()` — bei 40 Einträgen × 50.000 Zeilen zwei
    /// Millionen kurzlebige Kopien pro Durchgang. Mit dem Stapel-Abgleich oben entfällt der
    /// Faktor 40 ohnehin; die einmalige Kleinschreibung bleibt trotzdem die billigere Variante.
    fileprivate struct RawTitleRow: Sendable {
        /// `streamID` (Kanal-Scan) oder `seriesKey` (M3U-Verzeichnis-Scan).
        let identity: String
        let groupTitle: String?
        /// Rohname (Kanal) bzw. `displayTitle` (M3U-Serie).
        let name: String
        let nameLowercased: String
        /// Die TMDB-Kennung laut Anbieter (nur Kanal-Zeilen mit brauchbarer Kennung, sonst `nil`).
        var providerTMDBID: Int?
    }

    #if DEBUG
    /// Nur für Tests: wie oft der TEURE Tabellen-Scan tatsächlich lief (nicht die billige
    /// Generations-Lesung). Belegt „ein Stapel von N Einträgen löst genau einen Scan aus" ohne
    /// Rätselraten am Zeitverhalten.
    private(set) var scanCountForTesting = 0

    /// Nur für Tests, **je Instanz**: läuft je inspizierter Scan-Zeile, unmittelbar nach der
    /// Abbruchprüfung — dort, wo ein Abbruch die Schleife ohnehin beendet. Zeigt, auf welchem Thread
    /// der Scan läuft, und gibt Tests einen Haltepunkt. Ohne gesetzten Rückruf ändert sich nichts.
    private var rowObserverForTesting: (@Sendable () -> Void)?

    func setRowObserverForTesting(_ observer: (@Sendable () -> Void)?) {
        rowObserverForTesting = observer
    }
    #endif

    /// Löst EINEN Trend-Film gegen die `.vod`-Zeilen dieser Quelle auf — Stapel-von-eins-Hülle
    /// um `resolveMovies(entries:sourceID:scanCap:)`.
    public func resolveMovie(
        entry: MovieEntry, sourceID: UUID, scanCap: Int = defaultScanCap
    ) throws -> TrendingResolution {
        try resolveMovies(entries: [entry], sourceID: sourceID, scanCap: scanCap)[0]
    }

    /// Löst einen STAPEL Trend-Filme gegen die `.vod`-Zeilen dieser Quelle auf — genau EIN
    /// Tabellen-Scan für den gesamten Stapel, ein Ergebnis je Eintrag in Aufruf-Reihenfolge.
    public func resolveMovies(
        entries: [MovieEntry], sourceID: UUID, scanCap: Int = defaultScanCap
    ) throws -> [TrendingResolution] {
        guard !entries.isEmpty else { return [] }
        return try ChannelFetch.readConsistently(
            sourceID: sourceID, kind: .vod, in: modelContext
        ) { generation in
            let rows = try scanRows(
                sourceID: sourceID, kind: .vod, isDirectory: false,
                generation: generation, scanCap: scanCap
            )
            let byProvider = Self.providerIndex(rows)
            let withoutProviderID = rows.filter { $0.providerTMDBID == nil }
            return entries.map { entry in
                let hits = Self.providerHits(byProvider, id: entry.providerTMDBID)
                    ?? matchingIdentities(
                        rows: Self.fallbackRows(all: rows, withoutID: withoutProviderID, entryID: entry.providerTMDBID),
                        needles: entry.needles
                    ) { row in
                        TrendingMatchRule.matchesMovie(
                            rawName: row.name, needles: entry.needles,
                            expectedYear: entry.expectedYear, aliasYearFallback: entry.aliasYearFallback
                        )
                    }
                guard !hits.isEmpty else { return .miss }
                let snapshots = channelSnapshots(
                    identities: hits.map(\.identity), sourceID: sourceID, kind: .vod,
                    generation: generation
                )
                guard !snapshots.isEmpty else { return .miss }
                return .movie(snapshots)
            }
        }
    }

    /// Löst EINE Trend-Serie gegen diese Quelle auf — Stapel-von-eins-Hülle um
    /// `resolveSeries(entries:sourceID:scanCap:)`.
    public func resolveSeries(
        entry: SeriesEntry, sourceID: UUID, scanCap: Int = defaultScanCap
    ) throws -> TrendingResolution {
        try resolveSeries(entries: [entry], sourceID: sourceID, scanCap: scanCap)[0]
    }

    /// Löst einen STAPEL Trend-Serien gegen diese Quelle auf — Xtream: `.series`-Zeilen (eine
    /// Zeile IST die Serie); alles andere (M3U, Stalker): das Serien-Verzeichnis
    /// (`CachedSeries`), analog zur bestehenden Zweiteilung in
    /// `ChannelGroupDirectory`/`CatalogSearcher`. Genau EIN Tabellen-Scan für den gesamten
    /// Stapel, ein Ergebnis je Eintrag in Aufruf-Reihenfolge.
    public func resolveSeries(
        entries: [SeriesEntry], sourceID: UUID, scanCap: Int = defaultScanCap
    ) throws -> [TrendingResolution] {
        guard !entries.isEmpty else { return [] }
        let sourceKind = try ChannelFetch.sourceKind(sourceID: sourceID, in: modelContext)
        if sourceKind == .xtream {
            return try resolveXtreamSeries(entries: entries, sourceID: sourceID, scanCap: scanCap)
        }
        return try resolveM3USeries(entries: entries, sourceID: sourceID, scanCap: scanCap)
    }

    private func resolveXtreamSeries(
        entries: [SeriesEntry], sourceID: UUID, scanCap: Int
    ) throws -> [TrendingResolution] {
        try ChannelFetch.readConsistently(
            sourceID: sourceID, kind: .series, in: modelContext
        ) { generation in
            let rows = try scanRows(
                sourceID: sourceID, kind: .series, isDirectory: false,
                generation: generation, scanCap: scanCap
            )
            let byProvider = Self.providerIndex(rows)
            let withoutProviderID = rows.filter { $0.providerTMDBID == nil }
            return entries.map { entry in
                let hits = Self.providerHits(byProvider, id: entry.providerTMDBID)
                    ?? matchingIdentities(
                        rows: Self.fallbackRows(all: rows, withoutID: withoutProviderID, entryID: entry.providerTMDBID),
                        needles: entry.needles
                    ) { row in
                        TrendingMatchRule.matchesSeries(rawName: row.name, needles: entry.needles)
                    }
                guard !hits.isEmpty else { return .miss }
                let snapshots = channelSnapshots(
                    identities: hits.map(\.identity), sourceID: sourceID, kind: .series,
                    generation: generation
                )
                guard !snapshots.isEmpty else { return .miss }
                return .xtreamSeries(snapshots)
            }
        }
    }

    private func resolveM3USeries(
        entries: [SeriesEntry], sourceID: UUID, scanCap: Int
    ) throws -> [TrendingResolution] {
        try ChannelFetch.readConsistently(
            sourceID: sourceID, kind: .series, in: modelContext
        ) { generation -> [TrendingResolution] in
            let rows = try scanRows(
                sourceID: sourceID, kind: .series, isDirectory: true,
                generation: generation, scanCap: scanCap
            )
            return try entries.map { entry -> TrendingResolution in
                let hits = matchingIdentities(rows: rows, needles: entry.needles) { row in
                    TrendingMatchRule.matchesSeries(rawName: row.name, needles: entry.needles)
                }
                guard !hits.isEmpty else { return .miss }
                var result: [CachedSeriesSnapshot] = []
                for hit in hits {
                    let descriptor = SeriesFetch.byIdentity(
                        scope: SeriesFetch.Scope(sourceID: sourceID, activeGeneration: generation),
                        seriesKey: hit.identity, groupTitle: hit.groupTitle
                    )
                    guard let row = try modelContext.fetch(descriptor).first else { continue }
                    result.append(CachedSeriesSnapshot(
                        sourceID: row.sourceID, groupTitle: row.groupTitle, seriesKey: row.seriesKey,
                        displayTitle: row.displayTitle, logoURL: row.logoURL, episodeCount: row.episodeCount,
                        firstSeenAt: row.firstSeenAt, plot: row.plot, titleKey: row.titleKey
                    ))
                }
                guard !result.isEmpty else { return .miss }
                return .m3uSeries(result)
            }
        }
    }

    /// Materialisiert Treffer-Identitäten **innerhalb** der bereits offenen Konsistenz-Klammer
    /// (B-782) und deckelt sie auf die anzeigbaren Fassungen.
    private func channelSnapshots(
        identities: [String], sourceID: UUID, kind: ChannelKind, generation: UUID?
    ) -> [CachedChannelSnapshot] {
        var gesehen = Set<String>()
        let unique = identities.filter { gesehen.insert($0).inserted }
        let snapshots = CachedChannelLookup.channels(
            in: modelContext, uniqueStreamIDs: unique, sourceID: sourceID, kind: kind,
            activeGeneration: generation
        ).map { CachedChannelSnapshot(copying: $0) }
        return Array(snapshots.prefix(Self.maxResolvedVersions))
    }

    // MARK: - Scan + Vorfilter

    private func matchingIdentities(
        rows: [RawTitleRow], needles: Set<TrendingMatchRule.Needle>, isMatch: (RawTitleRow) -> Bool
    ) -> [(identity: String, groupTitle: String?)] {
        var hits: [(identity: String, groupTitle: String?)] = []
        for row in rows {
            guard TrendingMatchRule.passesKeywordPrefilter(
                rawNameLowercased: row.nameLowercased, needles: needles
            ) else { continue }
            guard isMatch(row) else { continue }
            hits.append((row.identity, row.groupTitle))
            if hits.count >= Self.maxResolvedVersions { break }
        }
        return hits
    }

    /// Führt den Roh-Scan einer (Quelle, Art, Generation) genau einmal für den ganzen Aufruf aus
    /// (kein dauerhafter Speicher mehr — siehe Typ-Kommentar oben).
    ///
    /// **Die Generation ist ein Parameter, keine eigene Klammer** (B-782).
    /// Bis dahin öffnete diese Funktion ihre eigene `readConsistently`-Klammer, und die
    /// Materialisierung der Treffer lief danach in einer zweiten. Zwei je für sich konsistente
    /// Lesevorgänge sind zusammen aber nicht konsistent: Schaltet ein Import dazwischen um, stammen
    /// die Treffer-Identitäten aus dem einen und die zurückgegebenen Zeilen aus dem anderen
    /// Bestand — im günstigen Fall fehlen Fassungen, im ungünstigen wird aus einem Treffer eine
    /// Lücke. Die Klammer liegt deshalb jetzt bei den `resolve…`-Methoden um den GANZEN Vorgang.
    private func scanRows(
        sourceID: UUID, kind: ChannelKind, isDirectory: Bool, generation: UUID?, scanCap: Int
    ) throws -> [RawTitleRow] {
        isDirectory
            ? try scanSeriesDirectory(sourceID: sourceID, generation: generation, scanCap: scanCap)
            : try scanChannelTitles(sourceID: sourceID, kind: kind, generation: generation, scanCap: scanCap)
    }

    private func scanChannelTitles(
        sourceID: UUID, kind: ChannelKind, generation: UUID?, scanCap: Int
    ) throws -> [RawTitleRow] {
        #if DEBUG
        scanCountForTesting += 1
        #endif
        let descriptor = ChannelFetch.visibleTitles(
            scope: ChannelFetch.Scope(sourceID: sourceID, kind: kind, activeGeneration: generation)
        )
        var rows: [RawTitleRow] = []
        var inspected = 0
        try modelContext.forEachRowEagerly(descriptor, chunkSize: 256, limit: scanCap) { row in
            try Task.checkCancellation()
            #if DEBUG
            rowObserverForTesting?()
            #endif
            inspected += 1
            guard inspected <= scanCap else { return .stop }
            guard isVisible(name: row.name, groupTitle: row.groupTitle) else { return .next }
            rows.append(RawTitleRow(
                identity: row.streamID, groupTitle: row.groupTitle, name: row.name,
                nameLowercased: row.name.lowercased(),
                providerTMDBID: row.providerTMDBID.flatMap { $0 > 0 ? $0 : nil }
            ))
            return .next
        }
        return rows
    }

    private func scanSeriesDirectory(
        sourceID: UUID, generation: UUID?, scanCap: Int
    ) throws -> [RawTitleRow] {
        #if DEBUG
        scanCountForTesting += 1
        #endif
        let descriptor = SeriesFetch.visibleTitles(
            scope: SeriesFetch.Scope(sourceID: sourceID, activeGeneration: generation)
        )
        var rows: [RawTitleRow] = []
        var inspected = 0
        try modelContext.forEachRowEagerly(descriptor, chunkSize: 256, limit: scanCap) { row in
            try Task.checkCancellation()
            #if DEBUG
            rowObserverForTesting?()
            #endif
            inspected += 1
            guard inspected <= scanCap else { return .stop }
            guard isVisible(name: row.displayTitle, groupTitle: row.groupTitle) else { return .next }
            let name = row.displayTitle
            rows.append(RawTitleRow(identity: row.seriesKey, groupTitle: row.groupTitle, name: name, nameLowercased: name.lowercased()))
            return .next
        }
        return rows
    }

    /// Im Aktor bereits ausgeschlossen: ausgeblendete Kategorien (`##`) und Promo-Platzhalter
    /// (Plan, Schritt 2). **Nicht** hier: vom Nutzer ausgeblendete Gruppen (`HiddenGroup`) — die
    /// wendet der Rail-Bau (PR 3) über das vorhandene `hiddenGroupKeys` an, damit ein Ausblenden
    /// keinen neuen Scan auslöst.
    private func isVisible(name: String, groupTitle: String?) -> Bool {
        let foldedGroupTitle = groupTitle.flatMap { $0.isEmpty ? nil : $0 }
        guard ChannelGroupVisibility.isVisibleGroupTitle(foldedGroupTitle) else { return false }
        return ChannelTitleFilter.isVisibleChannelTitle(name)
    }
}

// MARK: - Exakter Abgleich über die Anbieter-Kennung (B-902 PR 6)

extension TrendingCatalogMatcher {
    /// Katalogzeilen nach Anbieter-Kennung (B-902 PR 6) — einmal je Aufruf gebaut, damit der
    /// Nummern-Abgleich je Eintrag ein Wörterbuch-Zugriff statt eines weiteren Scans ist.
    fileprivate typealias ProviderIndex = [Int: [(identity: String, groupTitle: String?)]]

    fileprivate static func providerIndex(_ rows: [RawTitleRow]) -> ProviderIndex {
        var index: ProviderIndex = [:]
        for row in rows {
            guard let id = row.providerTMDBID else { continue }
            index[id, default: []].append((row.identity, row.groupTitle))
        }
        return index
    }

    /// **Exakter Treffer über die Anbieter-Kennung — vor jeder Titelregel.** `nil` ohne Kennung oder
    /// ohne Zeile mit dieser Kennung; dann entscheidet die Titelregel. Gedeckelt wie jeder Treffer.
    /// **Die Zeilen für den Titelrückfall.** Kennt der Eintrag seine TMDB-Nummer, darf der Titel nur
    /// Zeilen **ohne** brauchbare Anbieter-Kennung treffen: Eine Zeile mit einer *anderen* Nummer ist
    /// ein anderes Werk und nie ein Treffer (sonst zeigte die Karte Titel und Plakat von Nummer A und
    /// der Tipp öffnete Nummer B — und der Abgleich speicherte das). Ohne bekannte Nummer gilt jede Zeile.
    fileprivate static func fallbackRows(
        all: [RawTitleRow], withoutID: [RawTitleRow], entryID: Int?
    ) -> [RawTitleRow] {
        guard let entryID, entryID > 0 else { return all }
        return withoutID
    }

    fileprivate static func providerHits(
        _ index: ProviderIndex, id: Int?
    ) -> [(identity: String, groupTitle: String?)]? {
        guard let id, id > 0, let hits = index[id], !hits.isEmpty else { return nil }
        return Array(hits.prefix(maxResolvedVersions))
    }
}

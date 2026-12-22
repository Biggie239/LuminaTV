import Foundation
import SwiftData
import IPTVModels

/// **Die Datumsregel des Katalog-Kopfes** (B-782) — eine Stelle, weil zwei Schichten sie brauchen:
/// der Scan hier für seine Reihenfolge und `CatalogHeroSelection` (IPTVMetadata) für die Töpfe.
/// Zwei Kopien wären genau die stille Abweichung, bei der ein Titel im Topf „neu" landet, aber
/// hinter einem älteren einsortiert wird.
///
/// **Bewusst NICHT `HeroNewBadgeDecision`** (IPTVDesignSystem, 14 Tage): Das NEU-Kapselchen ist eine
/// Aussage an den Nutzer und bleibt an sein eigenes, engeres Fenster gebunden. Der Kopf ist eine
/// Auswahlregel und darf weiter zurückgreifen, ohne dem Nutzer irgendwo „neu" zu versprechen
/// (Plan, Abschnitt 4.2: kein „Neu"-Etikett am Kopf).
public enum CatalogRecency {
    /// Fenster „zuletzt hinzugekommen" — 30 Tage (Nutzerentscheid 2026-09-05).
    public static let window: TimeInterval = 30 * 24 * 3600

    /// Toleranz für leichte Panel-Uhrabweichungen in die Zukunft, Maß und Begründung wie bei
    /// `HeroNewBadgeDecision.futureTolerance`. Alles darüber ist kein ehrliches Signal.
    public static let futureTolerance: TimeInterval = 24 * 3600

    /// **Das Datum, mit dem gerechnet werden darf** — `nil`, wenn es keines gibt ODER wenn es so
    /// weit in der Zukunft liegt, dass nur ein kaputtes Panel es geschrieben haben kann.
    ///
    /// Ein Zukunftsdatum als Wert stehen zu lassen wäre schlimmer als es zu verwerfen: Es sortierte
    /// die kaputte Zeile an die SPITZE der Reihenfolge „neueste zuerst" und stellte sie damit
    /// ausgerechnet an den Anfang des Bildschirms. Als `nil` fällt sie ans Ende — sichtbar bleibt
    /// sie trotzdem, sie ist ja im Katalog.
    public static func effectiveDate(_ date: Date?, now: Date) -> Date? {
        guard let date else { return nil }
        guard now.timeIntervalSince(date) >= -futureTolerance else { return nil }
        return date
    }

    /// Liegt dieses Datum im Fenster? **Die Grenze schließt ein** (Tag 30 zählt noch dazu,
    /// Tag 31 nicht mehr) — ein „30-Tage-Fenster", das den dreißigsten Tag ausschließt, wäre bei
    /// der Abnahmemessung nicht erklärbar. Das Badge (`HeroNewBadgeDecision`) grenzt bewusst
    /// exklusiv ab; die beiden Regeln teilen weder Fenster noch Zweck.
    public static func isRecent(_ date: Date?, now: Date) -> Bool {
        guard let effective = effectiveDate(date, now: now) else { return false }
        return now.timeIntervalSince(effective) <= window
    }
}

/// **Was ein Neuzugangs-Scan zurückgibt** — die Fallunterscheidung, die der Kopf zum Bauen seiner
/// Sprungziele braucht, in derselben Dreiteilung wie `TrendingResolution`: Eine Xtream-`.series`-
/// Zeile IST die Serie, eine M3U-Serie kommt aus dem Verzeichnis (`CachedSeries`).
///
/// Die Reihenfolge ist Teil der Zusage: **neueste zuerst**, undatierte hinten (siehe
/// `RecentAdditionsScanner.recentAdditions`).
public enum RecentCatalogAdditions: Sendable, Equatable {
    case movies([CachedChannelSnapshot])
    case xtreamSeries([CachedChannelSnapshot])
    case m3uSeries([CachedSeriesSnapshot])

    /// Anzahl der Kandidaten, ohne dass der Aufrufer die drei Fälle aufzählen muss.
    public var count: Int {
        switch self {
        case let .movies(rows), let .xtreamSeries(rows): rows.count
        case let .m3uSeries(rows): rows.count
        }
    }

    public var isEmpty: Bool { count == 0 }
}

/// **Ein Scan samt der Generation, aus der er stammt** (B-876 PR 7a). Der Aufrufer des Kopfes
/// vergleicht sie mit der Generation seines Schlüssels: Weicht sie ab, hat ein Import zwischen
/// Schlüssel und Scan umgeschwenkt, und das Ergebnis gehört nicht zu diesem Schlüssel.
public struct RecentAdditionsRead: Sendable, Equatable {
    public let additions: RecentCatalogAdditions
    /// Die Generation, die die Konsistenz-Klammer des Scans gesehen hat (`nil` = noch nie umgeschaltet).
    public let generation: UUID?
    /// B-908 P6-5-1 (Plan §30.b E): die Titel-Kennung je Schnappschuss (`id`), nur in Betriebsart und nur bei aktuellem
    /// Kennungs-Stempel (vor und nach dem Scan in dessen Klammer gelesen). Leer heißt: jede Zeile ist ihr eigener Titel.
    public let bundleKeys: [String: String]
    /// `true`, wenn der Scan in Betriebsart lief, die Kennungen aber ausblieben, weil der Kennungs-Stempel nicht aktuell war
    /// (vor dem Scan oder nach dem Ankerabruf; typisch beim ersten Start nach einem Update, solange `TitleKeyReheal` läuft).
    /// Ein solches Ergebnis ist **ungebündelt** und darf nicht als gebündelt gemerkt oder gespeichert werden.
    public let titleKeysUnavailable: Bool

    public init(
        additions: RecentCatalogAdditions, generation: UUID?, bundleKeys: [String: String] = [:],
        titleKeysUnavailable: Bool = false
    ) {
        self.additions = additions
        self.generation = generation
        self.bundleKeys = bundleKeys
        self.titleKeysUnavailable = titleKeysUnavailable
    }
}

/// **Die neuesten Titel einer (Quelle, Art) — ein gedeckelter Scan, kein Index** (B-782, Plan
/// Abschnitt 3.2). `@ModelActor` nach dem Muster von `TrendingCatalogMatcher`; kein `@Model`-Objekt
/// verlässt je den Aktor.
///
/// **Warum ein Scan und nicht eine Abfrage.** Kein Index dieses Schemas deckt eine ARTWEITE
/// Datumsfrage: `providerAddedAt` steht in allen Indexen hinter `groupTitle`
/// (`CachedChannel.swift`, B-640-Index), `firstSeenAt` in keinem — es ist ausdrücklich als
/// index-freies Feld angelegt. Eine Sortierung im `FetchDescriptor` müsste SQLite deshalb über die
/// ganze Scheibe sortieren lassen; das ist genau der ungedeckelte Lauf, den Architekturregel 7
/// verbietet. Stattdessen läuft **ein** spaltenbegrenzter Durchlauf über die Scheibe, und die
/// Auswahl der besten `limit` Zeilen geschieht dabei im Vorbeigehen (`insert`, unten) — es liegen
/// nie mehr als `limit` Zeilen gleichzeitig im Speicher.
///
/// **Der Scan liefert bewusst nicht nur die Titel im 30-Tage-Fenster.** Die Auswahlregel des Kopfes
/// (Plan Abschnitt 4.1) hat einen Auffüll-Topf 4 „neueste des Katalogs außerhalb des Fensters"; ein
/// Datums-Prädikat im Scan würde ihn leer lassen und einen zweiten Scan erzwingen. Die Fenstergrenze
/// zieht deshalb `CatalogHeroSelection`, nicht dieser Aktor.
///
/// **Nicht hier: vom Nutzer ausgeblendete Gruppen** (`HiddenGroup`) — dieselbe Arbeitsteilung wie
/// bei `TrendingCatalogMatcher`: Ein Ausblenden soll keinen neuen Scan auslösen, der Filter greift
/// erst beim Bauen der Slides.
@ModelActor
public actor RecentAdditionsScanner {
    /// Öffentlicher Konstruktor (Muster `TrendingCatalogMatcher.make`): die Sichtbarkeit des von
    /// `@ModelActor` synthetisierten `init(modelContainer:)` variiert zwischen Toolchain-Ständen.
    public static func make(modelContainer: ModelContainer) -> RecentAdditionsScanner {
        RecentAdditionsScanner(modelContainer: modelContainer)
    }

    /// Not-Ventil wie `TrendingCatalogMatcher.defaultScanCap`, für die GANZE Scheibe. Bewusst eine
    /// Trunkierung, kein Ergebnis-Mechanismus.
    public static let defaultScanCap = 200_000

    /// Wie viele Kandidaten der Kopf höchstens bekommt. Deutlich mehr als die sechs Plätze, weil
    /// zwischen Kandidat und Slide noch drei Filter liegen (ausgeblendete Gruppe, Dublette zum
    /// Trend-Topf, fehlendes Plakat) — und die Plakat-Auflösung reicht der Aufrufer der Reihe nach
    /// durch, nicht für alle auf einmal.
    public static let defaultCandidateLimit = 24

    #if DEBUG
    /// Nur für Tests: wie oft der TEURE Scheiben-Scan tatsächlich lief. Belegt „ein Aufruf, ein
    /// Scan" ohne Rätselraten am Zeitverhalten (Muster `TrendingCatalogMatcher`).
    private(set) var scanCountForTesting = 0
    #endif

    /// Die `limit` neuesten sichtbaren Titel dieser (Quelle, Art), **neueste zuerst**.
    ///
    /// - Parameter kind: `.vod` für Filme, `.series` für Serien. Alles andere ergibt eine leere
    ///   Filmliste — der Kopf gibt es nur über den Filme- und den Serien-Tab.
    /// - Parameter now: Bezugszeit der Zukunfts-Prüfung (`CatalogRecency.effectiveDate`).
    public func recentAdditions(
        kind: ChannelKind,
        sourceID: UUID,
        now: Date = .now,
        limit: Int = defaultCandidateLimit,
        scanCap: Int = defaultScanCap,
        perLanguageLimit: Int = 0,
        languageCode: @escaping @Sendable (String?) -> String? = { _ in nil },
        includeGroup: @escaping @Sendable (String?) -> Bool = { _ in true }
    ) throws -> RecentCatalogAdditions {
        try recentAdditionsRead(
            kind: kind, sourceID: sourceID, now: now, limit: limit, scanCap: scanCap,
            perLanguageLimit: perLanguageLimit, languageCode: languageCode,
            includeGroup: includeGroup, locks: .off
        ).additions
    }

    // MARK: - Scan

    /// Deckel, Scheibengröße und die optionale Sprachreserve eines einzigen Scans.
    struct ScanRequest: Sendable {
        let limit: Int
        let scanCap: Int
        let perLanguageLimit: Int
        let languageCode: @Sendable (String?) -> String?
        let includeGroup: @Sendable (String?) -> Bool
        /// B-876: der Sperrstand; das Urteil fällt in der Klammer des Scans.
        let locks: ContentLockSnapshot
        let generationReader: ChannelFetch.GenerationReader?
        /// B-908 P6-5-1: nur in Betriebsart gesetzt; sonst läuft der Scan wörtlich wie bisher, ohne Abfrage mehr.
        let titleMode: TitleListMode?

        func lockedRead(sourceID: UUID, kind: ChannelKind) -> LockedRead {
            LockedRead(sourceID: sourceID, kind: kind, locks: locks, generationReader: generationReader)
        }
    }

    /// Die Zeilen einer Klammer samt ihrer Generation.
    struct ConsistentRead<Row> {
        let rows: [Row]
        let generation: UUID?
        var bundleKeys: [String: String] = [:]
        var titleKeysUnavailable = false
    }

    /// Eine Zeile, so schmal wie die Reihenfolge sie braucht. `date` ist bereits die **wirksame**
    /// Fassung (`CatalogRecency.effectiveDate`) — ein kaputtes Zukunftsdatum ist hier schon `nil`,
    /// damit die Sortierung weiter unten nicht zweimal dieselbe Regel kennen muss.
    private struct RankedRow {
        let identity: String
        let groupTitle: String?
        let date: Date?
        let importOrder: Int
    }

    /// **Die vollständige Identität einer Katalogzeile** — Adresse UND Gruppe.
    /// Die Adresse allein reicht nicht: `CachedChannelLookup` beschreibt selbst, dass M3U-Duplikate
    /// (dieselbe Stream-Adresse in mehreren Gruppen) als eigene Zeilen erhalten bleiben.
    private struct RowKey: Hashable {
        let streamID: String
        let groupTitle: String?
    }

    /// **Der Scanner reduziert NICHT auf eine Zeile je Adresse**.
    ///
    /// Er hat es eine Runde lang getan, und das war ein Übergriff: Steht derselbe Titel in einer
    /// ausgeblendeten und einer sichtbaren Gruppe und gewinnt die ausgeblendete nach Datum, dann
    /// entschied der Scanner damit vorweg, dass der Titel ganz verschwindet — obwohl der Nutzer nur
    /// eine Kategorie ausgeblendet hat, nicht den Film. Diese Entscheidung braucht den
    /// Nutzerfilter, und den kennt der Scanner ausdrücklich nicht (siehe Typ-Doku).
    ///
    /// Zurück kommt deshalb die reine Rangfolge konkreter Zeilen; `CatalogHeroSelection` filtert
    /// erst die Gruppen und behält danach die beste **verbleibende** Fassung je Adresse.
    ///
    /// **Der Preis, ausdrücklich:** Ein in K Gruppen geführter Titel belegt K der `limit`
    /// Kandidatenplätze. Bei 24 Plätzen für sechs Bühnenplätze ist das reichlich Luft; erst eine
    /// Playlist, die einen Titel in zweistellig vielen Gruppen führt, könnte die Auswahl
    /// aushungern. Das wäre dann ein Deckel-Thema, keine Sichtbarkeitsfrage — und gehört immer noch
    /// nicht hierher.
    private func uniqueIdentities(_ rows: [RankedRow]) -> [String] {
        var gesehen = Set<String>()
        return rows.map(\.identity).filter { gesehen.insert($0).inserted }
    }

    /// **Scan UND Materialisierung in EINER Konsistenz-Klammer**.
    ///
    /// Beide Hälften waren zunächst getrennt: erst die Bestenliste in ihrer Klammer, danach der
    /// Treffer-Lookup in seiner eigenen. Zwei je für sich konsistente Lesevorgänge sind aber
    /// zusammen nicht konsistent — schaltet ein Import dazwischen um, stammen Reihenfolge und
    /// Inhalt aus verschiedenen Beständen, und im schlechten Fall löst keine Identität mehr auf.
    /// Der M3U-Serienweg unten machte es von Anfang an richtig; hier steht jetzt dieselbe Form.
    func channelSnapshots(
        sourceID: UUID, kind: ChannelKind, now: Date, request: ScanRequest
    ) throws -> ConsistentRead<CachedChannelSnapshot> {
        // **Die Gleichstands-Richtung hängt am Quellentyp** (B-708/B-640): Xtream trägt ein echtes
        // Einstelldatum, und dort laufen Datum und `importOrder` gemeinsam absteigend — ein später
        // eingetragener Titel ist der neuere. Eine M3U-Playlist hat kein Datum; dort gilt die feste
        // Annahme „neue Einträge stehen vorn", also aufsteigende Position zuerst. Dieselbe
        // Zweiteilung wie in `ChannelGroupDirectory.channelSortDescriptors`.
        let sourceKind = try ChannelFetch.sourceKind(sourceID: sourceID, in: modelContext)
        let positionOrder: SortOrder = sourceKind == .xtream ? .reverse : .forward
        // B-876: das Urteil entsteht in DERSELBEN Klammer und Generation wie der Scan — und wirkt
        // vor dem Deckel.
        return try request.lockedRead(sourceID: sourceID, kind: kind).run(in: modelContext) { generation, lockFilter in
            #if DEBUG
            scanCountForTesting += 1
            #endif
            // B-908 P6-5-1: Der Kennungs-Stempel wird VOR dem Scan gelesen (und danach erneut), beides in dieser Klammer.
            let stampedBefore = try titleStampIsCurrent(sourceID: sourceID, kind: kind, mode: request.titleMode)
            let scope = ChannelFetch.Scope(sourceID: sourceID, kind: kind, activeGeneration: generation)
            let descriptor = ChannelFetch.recentCandidates(scope: scope)
            var best = BoundedRanking(limit: request.limit, positionOrder: positionOrder)
            var supplements: [String: BoundedRanking] = [:]
            var inspected = 0
            try modelContext.forEachRowEagerly(descriptor, chunkSize: 256, limit: request.scanCap) { row in
                try Task.checkCancellation()
                inspected += 1
                guard inspected <= request.scanCap else { return .stop }
                guard Self.isVisible(name: row.name, groupTitle: row.groupTitle) else { return .next }
                guard request.includeGroup(row.groupTitle) else { return .next }
                guard lockFilter.allows(streamID: row.streamID, groupTitle: row.groupTitle) else { return .next }
                let ranked = RankedRow(
                    identity: row.streamID,
                    groupTitle: row.groupTitle,
                    // Dieselbe geteilte Regel wie am Modell (`CachedChannel.newBadgeDate`):
                    // Anbieterdatum gewinnt, sonst der eigene Beobachtungszeitpunkt.
                    date: CatalogRecency.effectiveDate(
                        row.providerAddedAt ?? row.firstSeenAt, now: now
                    ),
                    importOrder: row.importOrder
                )
                best.insert(ranked)
                Self.noteLanguage(
                    ranked, request: request, positionOrder: positionOrder, into: &supplements
                )
                return .next
            }
            // Noch in DERSELBEN Klammer materialisieren, mit genau der Generation, die der Scan
            // gesehen hat.
            //
            // **Eine Stream-Adresse ist in diesem Modell KEINE Katalogzeile**.
            // Eine M3U-Playlist führt dieselbe Adresse gern in mehreren Gruppen; erst
            // (Adresse, Gruppe) benennt die Zeile, die die Rangfolge tatsächlich gewählt hat. Wer
            // hier nur nach der Adresse zurückschlägt, bekommt irgendeine ihrer Gruppen: Der
            // Lookup liefert Playlist-Reihenfolge, nicht die Rangfolge dieser Auswahl. Der Kopf zeigte dann
            // die falsche Kategorie, und schlimmer: Ist die zufällig getroffene Gruppe vom Nutzer
            // ausgeblendet, fällt der Kandidat später weg, obwohl seine Gewinnerzeile sichtbar ist.
            let ranked = Self.appendingLanguageSupplements(primary: best.rows, supplements: supplements)
            guard !ranked.isEmpty else { return ConsistentRead(rows: [], generation: generation) }
            let snapshots = CachedChannelLookup.channels(
                in: modelContext, uniqueStreamIDs: uniqueIdentities(ranked), sourceID: sourceID,
                kind: kind, activeGeneration: generation
            ).map { CachedChannelSnapshot(copying: $0) }
            // Ein Stapel-Lookup und danach der genaue Paar-Abgleich, statt bis zu 24 Punktabfragen:
            // Der Stapel holt zwar auch die übrigen Gruppen derselben Adresse mit, aber gewählt wird
            // ausschließlich das Paar aus der Rangfolge. Die Playlist-Ordnung des Lookups (B-934) ersetzt diese
            // Rangfolge nicht — sie wird nicht gelesen.
            let byRow = Dictionary(
                snapshots.map { (RowKey(streamID: $0.streamID, groupTitle: $0.groupTitle), $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let rows = ranked.compactMap { byRow[RowKey(streamID: $0.identity, groupTitle: $0.groupTitle)] }
            let keys = try channelBundleKeys(rows: rows, scope: scope, filter: lockFilter, stampedBefore: stampedBefore)
            return ConsistentRead(
                rows: rows, generation: generation, bundleKeys: keys.keys,
                titleKeysUnavailable: keys.unavailable(mode: request.titleMode, rows: rows.count)
            )
        }
    }

    func seriesSnapshots(
        sourceID: UUID, now: Date, request: ScanRequest
    ) throws -> ConsistentRead<CachedSeriesSnapshot> {
        try request.lockedRead(sourceID: sourceID, kind: .series).run(in: modelContext) { generation, lockFilter in
            #if DEBUG
            scanCountForTesting += 1
            #endif
            let stampedBefore = try directoryStampIsCurrent(sourceID: sourceID, mode: request.titleMode)
            let scope = SeriesFetch.Scope(sourceID: sourceID, activeGeneration: generation)
            // Serien-Tiebreak gegenläufig zur Film-Regel (B-712): ungestempelter Altbestand
            // liest vom Fuß — dieselbe Richtung wie `seriesSortDescriptors` für `.recentlyAdded`
            // / `discoverRail`. Gestempelte Serien bleiben über `firstSeenAt` datumsrichtig.
            var best = BoundedRanking(limit: request.limit, positionOrder: .reverse)
            var supplements: [String: BoundedRanking] = [:]
            var inspected = 0
            try modelContext.forEachRowEagerly(
                SeriesFetch.recentCandidates(scope: scope), chunkSize: 256, limit: request.scanCap
            ) { row in
                try Task.checkCancellation()
                inspected += 1
                guard inspected <= request.scanCap else { return .stop }
                guard Self.isVisible(name: row.displayTitle, groupTitle: row.groupTitle) else { return .next }
                guard request.includeGroup(row.groupTitle) else { return .next }
                guard lockFilter.allows(groupTitle: row.groupTitle) else { return .next }
                let ranked = RankedRow(
                    identity: row.seriesKey,
                    groupTitle: row.groupTitle,
                    date: CatalogRecency.effectiveDate(row.firstSeenAt, now: now),
                    importOrder: row.importOrder
                )
                best.insert(ranked)
                Self.noteLanguage(
                    ranked, request: request, positionOrder: .reverse, into: &supplements
                )
                return .next
            }
            // Materialisierung in DERSELBEN Konsistenz-Klammer wie der Scan (Muster
            // `TrendingCatalogMatcher.resolveM3USeries`): Ein Quellenwechsel mitten im Lauf darf
            // keine Zeilen der falschen Generation nachliefern.
            var result: [CachedSeriesSnapshot] = []
            let ranked = Self.appendingLanguageSupplements(primary: best.rows, supplements: supplements)
            for hit in ranked {
                let descriptor = SeriesFetch.byIdentity(
                    scope: scope, seriesKey: hit.identity, groupTitle: hit.groupTitle
                )
                guard let row = try modelContext.fetch(descriptor).first else { continue }
                result.append(CachedSeriesSnapshot(
                    sourceID: row.sourceID, groupTitle: row.groupTitle, seriesKey: row.seriesKey,
                    displayTitle: row.displayTitle, logoURL: row.logoURL,
                    episodeCount: row.episodeCount, firstSeenAt: row.firstSeenAt, plot: row.plot,
                    titleKey: row.titleKey
                ))
            }
            let keys = try directoryBundleKeys(rows: result, sourceID: sourceID, stampedBefore: stampedBefore)
            return ConsistentRead(
                rows: result, generation: generation, bundleKeys: keys.keys,
                titleKeysUnavailable: keys.unavailable(mode: request.titleMode, rows: result.count)
            )
        }
    }

    /// Im Aktor bereits ausgeschlossen: vom ANBIETER ausgeblendete Kategorien (`##`) und
    /// Promo-Platzhalter — wortgleich zu `TrendingCatalogMatcher.isVisible`.
    private static func isVisible(name: String, groupTitle: String?) -> Bool {
        let foldedGroupTitle = groupTitle.flatMap { $0.isEmpty ? nil : $0 }
        guard ChannelGroupVisibility.isVisibleGroupTitle(foldedGroupTitle) else { return false }
        return ChannelTitleFilter.isVisibleChannelTitle(name)
    }

    /// Hängt je Sprachmarke die besten Zeilen an, die der Primärdeckel nicht schon enthält.
    ///
    /// Dieselbe Scheibe, kein zweiter Scan. Die Spitze bleibt „neueste zuerst"; dahinter folgen
    /// die Nachzüge, alphabetisch nach Marke, damit eine Pille wie „DE" nicht leer bleibt, wenn
    /// die neuesten Titel alle einer anderen Kategorie gehören.
    private nonisolated static func noteLanguage(
        _ row: RankedRow,
        request: ScanRequest,
        positionOrder: SortOrder,
        into supplements: inout [String: BoundedRanking]
    ) {
        guard request.perLanguageLimit > 0, let code = request.languageCode(row.groupTitle) else { return }
        var bucket = supplements[code] ?? BoundedRanking(
            limit: request.perLanguageLimit, positionOrder: positionOrder
        )
        bucket.insert(row)
        supplements[code] = bucket
    }

    private nonisolated static func appendingLanguageSupplements(
        primary: [RankedRow], supplements: [String: BoundedRanking]
    ) -> [RankedRow] {
        guard !supplements.isEmpty else { return primary }
        var ranked = primary
        var seen = Set(primary.map { RowKey(streamID: $0.identity, groupTitle: $0.groupTitle) })
        for code in supplements.keys.sorted() {
            for row in supplements[code]?.rows ?? [] {
                let key = RowKey(streamID: row.identity, groupTitle: row.groupTitle)
                if seen.insert(key).inserted { ranked.append(row) }
            }
        }
        return ranked
    }

    // MARK: - Bestenliste im Vorbeigehen

    /// Hält die besten `limit` Zeilen, während der Scan läuft — der Grund, warum ein Bestand mit
    /// 50.000 Filmen nicht als 50.000 Zeilen im Speicher landet, nur um danach 24 davon zu behalten.
    ///
    /// Bei `limit` in der Größenordnung von zwei Dutzend ist das lineare Einsortieren billiger als
    /// jede Halde; entscheidend ist nicht die Einfügekosten, sondern der Speicher.
    private struct BoundedRanking {
        let limit: Int
        let positionOrder: SortOrder
        private(set) var rows: [RankedRow] = []

        init(limit: Int, positionOrder: SortOrder) {
            self.limit = limit
            self.positionOrder = positionOrder
            rows.reserveCapacity(limit)
        }

        mutating func insert(_ candidate: RankedRow) {
            if rows.count == limit, let last = rows.last, !isOrderedBefore(candidate, last) { return }
            let index = rows.firstIndex { isOrderedBefore(candidate, $0) } ?? rows.count
            rows.insert(candidate, at: index)
            if rows.count > limit { rows.removeLast() }
        }

        /// **Neueste zuerst, undatierte hinten** — dieselbe Reihenfolge, die
        /// `seriesSortDescriptors` / `channelSortDescriptors` für „Neueste zuerst" in der
        /// Datenbank erzeugen, nur hier von Hand, weil kein Index sie artweit tragen kann.
        /// `nil` sortiert hinter JEDEN Stempel; die Position löst danach den Gleichstand auf
        /// (`positionOrder`: Filme/M3U vorwärts, Serien rückwärts seit B-712), und der Bezeichner
        /// macht die Ordnung total — ohne ihn hinge die Reihenfolge zweier gleichwertiger Zeilen
        /// an der Scan-Reihenfolge und wäre nicht prüfbar.
        private func isOrderedBefore(_ lhs: RankedRow, _ rhs: RankedRow) -> Bool {
            switch (lhs.date, rhs.date) {
            case let (left?, right?) where left != right:
                return left > right
            case (nil, .some):
                return false
            case (.some, nil):
                return true
            default:
                break
            }
            if lhs.importOrder != rhs.importOrder {
                return positionOrder == .forward
                    ? lhs.importOrder < rhs.importOrder
                    : lhs.importOrder > rhs.importOrder
            }
            return lhs.identity < rhs.identity
        }
    }
}

extension RecentAdditionsScanner {
    /// **Der Scan für Aufrufer auf dem Hauptakteur**: Erzeugung und Aufruf des Scanners liegen in
    /// einer abgekoppelten Task.
    ///
    /// **Anlass.** Am Apple TV 4K (2. Generation, tvOS 27.2) stand die App beim Öffnen von
    /// Filme/Serien 3,2 bis 3,8 Sekunden still; der Hauptthread war in dieser Zeit im
    /// Scheiben-Scan (Instruments-Zeitprofil 2026-10-07, vier von sieben Läufen). Der Aufrufer
    /// war der `@MainActor`-Store des Kopfes, der `recentAdditions` direkt rief.
    ///
    /// **Beobachtet, nicht zugesichert.** Im iOS-26.5-Simulator mit In-Memory-Container lief ein
    /// vom Hauptakteur direkt gerufener Scan auf dem Hauptthread — auch dann, wenn der Scanner
    /// selbst abseits erzeugt worden war; aus einer abgekoppelten Task gerufen lief er abseits.
    /// Das ist eine Beobachtung auf dieser Laufzeit, kein Vertrag von SwiftData. Dieser Einstieg
    /// hängt deshalb nicht an ihr: Er verlegt beides, Erzeugung und Aufruf.
    ///
    /// **Abbruch** reicht durch. Die abgekoppelte Task erbt ihn nicht von selbst, deshalb gibt ihn
    /// der Handler weiter; die Scan-Schleifen prüfen ihn je Zeile.
    public static func scanOffCallerExecutor(
        modelContainer: ModelContainer,
        kind: ChannelKind,
        sourceID: UUID,
        now: Date = .now,
        limit: Int = defaultCandidateLimit,
        scanCap: Int = defaultScanCap,
        perLanguageLimit: Int = 0,
        languageCode: @escaping @Sendable (String?) -> String? = { _ in nil },
        includeGroup: @escaping @Sendable (String?) -> Bool = { _ in true },
        locks: ContentLockSnapshot,
        titleMode: TitleListMode? = nil
    ) async throws -> RecentAdditionsRead {
        try Task.checkCancellation()
        let scan = Task.detached(priority: .userInitiated) {
            // Zwischen der Prüfung oben und dem Start dieser Task kann der Abbruch eintreffen.
            try Task.checkCancellation()
            let scanner = RecentAdditionsScanner(modelContainer: modelContainer)
            return try await scanner.recentAdditionsRead(
                kind: kind, sourceID: sourceID, now: now, limit: limit, scanCap: scanCap,
                perLanguageLimit: perLanguageLimit, languageCode: languageCode,
                includeGroup: includeGroup, locks: locks, titleMode: titleMode
            )
        }
        return try await withTaskCancellationHandler {
            try await scan.value
        } onCancel: {
            scan.cancel()
        }
    }
}

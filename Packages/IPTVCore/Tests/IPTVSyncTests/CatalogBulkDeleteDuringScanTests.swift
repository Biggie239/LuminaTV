import Foundation
import SwiftData
import Synchronization
import Testing
import IPTVModels
@testable import IPTVSync

/// B-999: Ein Import räumt die alte Katalog-Generation per Massenlöschung, während ein
/// Hintergrund-Leser sie noch durchläuft. Vorher lud der Leser seine Zeilen stückweise nach
/// (`fetch(_:batchSize:)`) und traf dabei gelöschte Zeilen — SwiftData beendete den Prozess
/// (TestFlight 2.0 (42), 2026-12-21, Trend-Abgleich).
///
/// Die Massenlöschung läuft hier über einen eigenen Kontext mitten im Durchlauf, genau wie der
/// Import-Aktor es tut (`reclaimSpaceAfterCatalogSwap`).
@Suite("Katalog · Massenlöschung während eines Durchlaufs (B-999)")
struct CatalogBulkDeleteDuringScanTests {

    private static func seed(
        rows: Int, kind: ChannelKind = .vod, sourceKind: SourceKind = .m3uURL
    ) throws -> (ModelContainer, UUID) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        let context = ModelContext(container)
        let source = Source(kind: sourceKind, displayName: "Test")
        source.id = sourceID
        context.insert(source)
        for index in 0..<rows {
            context.insert(CachedChannel(
                streamID: String(format: "s%04d", index), name: "Titel \(index)", groupTitle: "Gruppe",
                kind: kind, sourceID: sourceID
            ))
        }
        try context.save()
        return (container, sourceID)
    }

    /// Löscht alle Kanäle der Quelle so, wie der Import es tut: Massenlöschung im Store, eigener Kontext.
    private static func bulkDeleteChannels(sourceID: UUID, in container: ModelContainer) throws {
        let context = ModelContext(container)
        try context.delete(model: CachedChannel.self, where: #Predicate { $0.sourceID == sourceID })
        try context.save()
    }

    private static func descriptor(sourceID: UUID) -> FetchDescriptor<CachedChannel> {
        var descriptor = FetchDescriptor<CachedChannel>(
            predicate: #Predicate { $0.sourceID == sourceID },
            sortBy: [SortDescriptor(\.streamID)]
        )
        descriptor.propertiesToFetch = [\.streamID, \.name]
        descriptor.includePendingChanges = false
        return descriptor
    }

    // MARK: - Der Lesebaustein

    @Test func liefertAlleZeilenInDerReihenfolgeDesDeskriptorsUeberStueckgrenzenHinweg() throws {
        let (container, sourceID) = try Self.seed(rows: 23)
        var seen: [String] = []

        try ModelContext(container).forEachRowEagerly(Self.descriptor(sourceID: sourceID), chunkSize: 4) { row in
            seen.append(row.streamID)
            return .next
        }

        #expect(seen == (0..<23).map { String(format: "s%04d", $0) })
    }

    @Test func stopBeendetDenDurchlauf() throws {
        let (container, sourceID) = try Self.seed(rows: 10)
        var seen = 0

        try ModelContext(container).forEachRowEagerly(Self.descriptor(sourceID: sourceID), chunkSize: 3) { _ in
            seen += 1
            return seen == 5 ? .stop : .next
        }

        #expect(seen == 5)
    }

    /// Das Lesebudget des Aufrufers deckelt schon die Kennungs-Abfrage, nicht erst
    /// den Durchlauf — eine breite Suche mit kleinem Deckel liest nicht den ganzen Bestand vorab.
    @Test func dasLesebudgetDeckeltSchonDieKennungen() throws {
        let (container, sourceID) = try Self.seed(rows: 30)
        let context = ModelContext(container)
        var seen: [String] = []

        let chunks = try context.eagerChunks(Self.descriptor(sourceID: sourceID), chunkSize: 4, limit: 7)
        try context.forEachRowEagerly(Self.descriptor(sourceID: sourceID), chunkSize: 4, limit: 7) { row in
            seen.append(row.streamID)
            return .next
        }

        #expect(chunks.identifiers.count == 7)
        #expect(seen == (0..<7).map { String(format: "s%04d", $0) })
    }

    /// Kein Deckelwert beendet den Prozess. Null und negative Budgets lesen nichts,
    /// `Int.max` läuft beim „eine Zeile mehr" nicht über.
    @Test(arguments: [0, -1, Int.min])
    func einBudgetVonNullOderDarunterLiestNichts(limit: Int) throws {
        let (container, sourceID) = try Self.seed(rows: 5)
        var seen = 0

        try ModelContext(container).forEachRowEagerly(Self.descriptor(sourceID: sourceID), chunkSize: 2, limit: limit) { _ in
            seen += 1
            return .next
        }

        #expect(seen == 0)
    }

    @Test func dasBudgetEineZeileMehrLaeuftNichtUeber() {
        #expect(ModelContext.overBudgetProbe(10) == 11)
        #expect(ModelContext.overBudgetProbe(.max) == .max)
    }

    /// Vor B-999 endeten Trend-Scans mit negativem Deckel am Zeilenzähler ohne Kandidaten; das
    /// bleibt so, statt am neuen Lesebudget abzustürzen.
    @Test func derTrendAbgleichMitNegativemDeckelFindetNichtsUndStuerztNichtAb() async throws {
        let (container, sourceID) = try Self.seed(rows: 3, kind: .series, sourceKind: .xtream)
        let entry = TrendingCatalogMatcher.SeriesEntry(
            needles: [try #require(TrendingMatchRule.Needle(rawTitle: "Titel 1"))]
        )

        let results = try await TrendingCatalogMatcher.resolveSeriesOffCallerExecutor(
            modelContainer: container, entries: [entry], sourceID: sourceID, scanCap: -1
        )

        #expect(results == [TrendingResolution.miss])
    }

    /// Der Kern: Nach der Massenlöschung liefert der Durchlauf nur noch das bereits geladene Stück
    /// und endet geordnet — kein Nachladen, kein Absturz.
    @Test func eineMassenloeschungMittenImDurchlaufUeberspringtDieGeloeschtenZeilen() throws {
        let (container, sourceID) = try Self.seed(rows: 20)
        var seen: [String] = []

        try ModelContext(container).forEachRowEagerly(Self.descriptor(sourceID: sourceID), chunkSize: 4) { row in
            if seen.isEmpty { try Self.bulkDeleteChannels(sourceID: sourceID, in: container) }
            // Nur Felder aus `propertiesToFetch` — beide sind nach der Löschung noch lesbar.
            seen.append("\(row.streamID)/\(row.name)")
            return .next
        }

        #expect(seen == ["s0000/Titel 0", "s0001/Titel 1", "s0002/Titel 2", "s0003/Titel 3"])
    }

    // MARK: - Die Lesewege (der gemeldete Absturz und seine Geschwister)

    /// Zählt die Zeilen des Rückrufs und löscht beim ersten Aufruf den Katalog.
    private final class DeletingProbe: Sendable {
        private let rows = Mutex(0)
        private let container: ModelContainer
        private let sourceID: UUID

        init(container: ModelContainer, sourceID: UUID) {
            self.container = container
            self.sourceID = sourceID
        }

        func observe() {
            let isFirst = rows.withLock { count in
                count += 1
                return count == 1
            }
            guard isFirst else { return }
            try? CatalogBulkDeleteDuringScanTests.bulkDeleteChannels(sourceID: sourceID, in: container)
        }

        var seen: Int { rows.withLock { $0 } }
    }

    /// Der gemeldete Absturz: Xtream-Serien-Abgleich, mehr Zeilen als ein Stück.
    @Test func derTrendAbgleichUeberstehtDasRaeumenMittenImScan() async throws {
        let (container, sourceID) = try Self.seed(rows: 600, kind: .series, sourceKind: .xtream)
        let probe = DeletingProbe(container: container, sourceID: sourceID)
        let entry = TrendingCatalogMatcher.SeriesEntry(
            needles: [try #require(TrendingMatchRule.Needle(rawTitle: "Gesuchte Serie"))]
        )

        let results = try await TrendingCatalogMatcher.resolveSeriesOffCallerExecutor(
            modelContainer: container, entries: [entry], sourceID: sourceID,
            rowObserver: { probe.observe() }
        )

        #expect(results == [TrendingResolution.miss])
        #expect(probe.seen < 600, "die gelöschten Zeilen werden übersprungen, nicht nachgeladen")
    }
}

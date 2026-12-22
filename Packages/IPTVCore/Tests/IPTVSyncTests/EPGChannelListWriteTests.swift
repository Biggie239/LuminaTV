import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// **Schreibseite der Kennungsliste gegen einen echten Store** (B-905 Stufe 2, Plan §21.3, §21.4).
///
/// Zentrale Eigenschaft (W1, C28, C32): Nach jedem Produktionsschreibweg deckt die Listenzeile der
/// Staging-Generation **jede** geschriebene Sendungszeile — ihr Eintrag existiert und trägt ein Ende,
/// das nicht vor dem der Zeile liegt. Hier geht es um die Zeilen; die Marke prüft `EPGChannelListMarkTests`.
@Suite struct EPGChannelListWriteTests {
    typealias Fixture = EPGIconFixture
    private static let day = "20990701"

    /// `<programme>` auf einem Sendetag; Zeiten als `HHMMSS`, optionales Ende und Versatz.
    static func programme(
        _ channel: String, from start: String, to stop: String?, zone: String = "+0000"
    ) -> String {
        let stopAttribute = stop.map { " stop=\"\(day)\($0) \(zone)\"" } ?? ""
        return "<programme channel=\"\(channel)\" start=\"\(day)\(start) \(zone)\"\(stopAttribute)><title>T</title></programme>"
    }

    static func feed(_ programmes: [String], channels: [String] = []) -> String {
        let definitions = channels.map { "<channel id=\"\($0)\"><display-name>\($0)</display-name></channel>" }
        return "<tv>\(definitions.joined())\(programmes.joined())</tv>"
    }

    // MARK: - Lesehilfen

    static func listRows(_ container: ModelContainer, source: UUID) throws -> [CachedEPGChannelList] {
        try ModelContext(container).fetch(
            FetchDescriptor<CachedEPGChannelList>(predicate: #Predicate { $0.sourceID == source })
        )
    }

    static func programmeRows(
        _ container: ModelContainer, source: UUID, generation: UUID
    ) throws -> [CachedProgramme] {
        try ModelContext(container).fetch(FetchDescriptor<CachedProgramme>(
            predicate: #Predicate { $0.sourceID == source && $0.generation == generation }
        ))
    }

    static func reader(of row: CachedEPGChannelList) -> EPGChannelList? {
        EPGChannelList(formatVersion: row.formatVersion, entryCount: row.entryCount, entries: row.entries)
    }

    /// Die Obermengen-Eigenschaft: genau eine gültige Liste für (Quelle, aktive Generation), und
    /// jede Sendungszeile dieser Generation ist von ihr gedeckt (Grenze knapp unter dem Ende). Gibt
    /// die Zeilen und die Liste für weitere Prüfungen zurück.
    @discardableResult
    static func expectListCoversEveryRow(
        _ fx: Fixture, sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> (rows: [CachedProgramme], list: EPGChannelList) {
        let generation = try #require(try fx.activeGeneration(), sourceLocation: sourceLocation)
        let lists = try listRows(fx.container, source: fx.sourceID).filter { $0.generation == generation }
        #expect(lists.count == 1, "genau eine Listenzeile für die Staging-Generation", sourceLocation: sourceLocation)
        let row = try #require(lists.first, sourceLocation: sourceLocation)
        let list = try #require(reader(of: row), "die Zeile ist gültig", sourceLocation: sourceLocation)
        let rows = try programmeRows(fx.container, source: fx.sourceID, generation: generation)
        for programme in rows {
            let justBefore = Date(timeIntervalSinceReferenceDate: programme.stop.timeIntervalSinceReferenceDate.nextDown)
            #expect(
                list.mayHaveRows(programme.channelTvgID, after: justBefore),
                "Zeile \(programme.channelTvgID) ist gedeckt", sourceLocation: sourceLocation
            )
        }
        return (rows, list)
    }

    // MARK: - Obermenge je Schreibweg

    @Test func oneFeedListCoversEveryRowAndTheLatestEndWins() async throws {
        let fx = try Fixture()
        // Wechselnde Zeitreihenfolge je Kennung, fehlendes Ende und ein Versatz.
        let xml = Self.feed([
            Self.programme("ard.de", from: "100000", to: "110000"),
            Self.programme("zdf.de", from: "090000", to: "100000"),
            Self.programme("ard.de", from: "120000", to: "130000"),
            Self.programme("ard.de", from: "080000", to: "090000"),
            Self.programme("kein-ende.de", from: "140000", to: nil),
            Self.programme("versatz.de", from: "150000", to: "160000", zone: "+0200"),
            Self.programme("zdf.de", from: "100000", to: "113000")
        ])
        try await fx.importFeeds([xml], batchSize: 2)

        let (rows, list) = try Self.expectListCoversEveryRow(fx)
        #expect(rows.count == 7)
        #expect(list.entryCount == 4)
        // Das späteste Ende von ard.de ist 13:00 — Ende gleich Grenze ergibt nein, knapp davor ja.
        let latest = try #require(rows.filter { $0.channelTvgID == "ard.de" }.map(\.stop).max())
        #expect(!list.mayHaveRows("ard.de", after: latest))
        #expect(list.mayHaveRows("ard.de", after: latest.addingTimeInterval(-1)))
        // Der geschriebene Wert zählt: Ein fehlendes Ende steht als Start in der Zeile und in der Liste.
        let noEnd = try #require(rows.first { $0.channelTvgID == "kein-ende.de" })
        #expect(noEnd.stop == noEnd.start)
        #expect(!list.mayHaveRows("kein-ende.de", after: noEnd.stop))
    }

    @Test func severalFeedsMakeOneListAndOnlyInsertedRowsAreCollected() async throws {
        let fx = try Fixture()
        let first = Self.feed([
            Self.programme("a.de", from: "100000", to: "110000"),
            Self.programme("b.de", from: "100000", to: "110000")
        ], channels: ["a.de", "b.de"])
        // Feed 2 liefert a.de erneut (später) — „erster Feed gewinnt": übersprungen, nicht gesammelt.
        let second = Self.feed([
            Self.programme("a.de", from: "200000", to: "230000"),
            Self.programme("c.de", from: "100000", to: "120000")
        ], channels: ["a.de", "c.de"])
        try await fx.importFeeds([first, second])

        let (rows, list) = try Self.expectListCoversEveryRow(fx)
        #expect(Set(rows.map(\.channelTvgID)) == ["a.de", "b.de", "c.de"])
        #expect(list.entryCount == 3)
        let aStop = try #require(rows.first { $0.channelTvgID == "a.de" }?.stop)
        #expect(!list.mayHaveRows("a.de", after: aStop), "die übersprungene Sendung des zweiten Feeds ist nicht gesammelt")
    }

    @Test func anExternalImportWithTruncationCollectsOnlyWhatIsInserted() async throws {
        let fx = try Fixture()
        let xml = Self.feed([
            Self.programme("a.de", from: "100000", to: "110000"),
            Self.programme("b.de", from: "100000", to: "110000"),
            Self.programme("c.de", from: "100000", to: "110000"),
            Self.programme("a.de", from: "120000", to: "130000")
        ])
        let url = try fx.writeFeed(xml)
        defer { try? FileManager.default.removeItem(at: url) }
        var limits = EPGExternalLimits()
        limits.programmeCount = 2
        limits.previewSpan = 1e11
        let options = ChannelCacheRepository.StreamingWriteOptions(
            dedupChannelIDLimit: 100, epgOrigin: .unchanged, retainingFrom: nil,
            external: ChannelCacheRepository.ExternalStreamingOptions(
                rules: EPGExternalStreamRules(limits: limits, now: Date())
            )
        )
        let result = try await fx.cache.replaceProgrammesStreaming(
            sourceID: fx.sourceID, streamingFromFeeds: [url], batchSize: 2000, onBatch: nil, options: options
        )
        #expect(result.written == 2 && result.truncated)

        let (rows, list) = try Self.expectListCoversEveryRow(fx)
        #expect(Set(rows.map(\.channelTvgID)) == ["a.de", "b.de"])
        #expect(list.entryCount == 2, "die gekürzten Sendungen stehen nicht in der Liste")
        #expect(!list.mayHaveRows("c.de", after: .distantPast))
    }

    @Test func theArrayPathWritesAListThatCoversEveryRow() async throws {
        let fx = try Fixture()
        let base = Date(timeIntervalSince1970: 4_000_000_000)
        let dtos = [
            CachedProgrammeDTO(channelTvgID: "ARD.de", title: "A", start: base, stop: base.addingTimeInterval(900)),
            CachedProgrammeDTO(channelTvgID: "ard.de", title: "B", start: base, stop: base.addingTimeInterval(3_600)),
            CachedProgrammeDTO(channelTvgID: "zdf.de", title: "C", start: base, stop: base.addingTimeInterval(60)),
            CachedProgrammeDTO(channelTvgID: "ard.de", title: "D", start: base, stop: base.addingTimeInterval(1_800))
        ]
        try await fx.cache.replaceProgrammes(sourceID: fx.sourceID, dtos)

        let (rows, list) = try Self.expectListCoversEveryRow(fx)
        #expect(rows.count == 4)
        #expect(list.entryCount == 2)
        #expect(!list.mayHaveRows("ard.de", after: base.addingTimeInterval(3_600)))
    }

    /// Leerpfad und Räumen laufen über denselben Array-Weg: leere Liste mit `entryCount` 0.
    @Test func theEmptyPathWritesAValidEmptyList() async throws {
        let fx = try Fixture()
        try await fx.cache.replaceProgrammes(sourceID: fx.sourceID, [])

        let (rows, list) = try Self.expectListCoversEveryRow(fx)
        #expect(rows.isEmpty && list.entryCount == 0)
        let row = try #require(try Self.listRows(fx.container, source: fx.sourceID).first)
        #expect(row.entryCount == 0 && row.entries.isEmpty && row.formatVersion == 1)
        #expect(!list.mayHaveRows("ard.de", after: .distantPast))
    }

    @Test func aFeedWithoutProgrammesWritesAValidEmptyList() async throws {
        let fx = try Fixture()
        try await fx.importFeeds([Self.feed([], channels: ["a.de"])])
        let (rows, list) = try Self.expectListCoversEveryRow(fx)
        #expect(rows.isEmpty && list.entryCount == 0)
    }

    // MARK: - Deckel (W7)

    @Test func anOverflowWritesNoListRowButTheProgrammesStayStreaming() async throws {
        let fx = try Fixture()
        let xml = Self.feed(["a.de", "b.de", "c.de"].map { Self.programme($0, from: "100000", to: "110000") })
        try await ChannelCacheRepository.$channelListLimitForTest.withValue(2) {
            try await fx.importFeeds([xml])
        }
        let generation = try #require(try fx.activeGeneration())
        #expect(try Self.programmeRows(fx.container, source: fx.sourceID, generation: generation).count == 3)
        #expect(try Self.listRows(fx.container, source: fx.sourceID).isEmpty)
    }

    @Test func anOverflowWritesNoListRowButTheProgrammesStayArray() async throws {
        let fx = try Fixture()
        let base = Date(timeIntervalSince1970: 4_000_000_000)
        let dtos = ["a.de", "b.de", "c.de"].map {
            CachedProgrammeDTO(channelTvgID: $0, title: "T", start: base, stop: base.addingTimeInterval(60))
        }
        try await ChannelCacheRepository.$channelListLimitForTest.withValue(2) {
            try await fx.cache.replaceProgrammes(sourceID: fx.sourceID, dtos)
        }
        let generation = try #require(try fx.activeGeneration())
        #expect(try Self.programmeRows(fx.container, source: fx.sourceID, generation: generation).count == 3)
        #expect(try Self.listRows(fx.container, source: fx.sourceID).isEmpty)
    }

    /// Genau am Deckel entsteht noch eine Liste.
    @Test func exactlyTheCapStillWritesAList() async throws {
        let fx = try Fixture()
        let xml = Self.feed(["a.de", "b.de"].map { Self.programme($0, from: "100000", to: "110000") })
        try await ChannelCacheRepository.$channelListLimitForTest.withValue(2) {
            try await fx.importFeeds([xml])
        }
        let (_, list) = try Self.expectListCoversEveryRow(fx)
        #expect(list.entryCount == 2)
    }

    // MARK: - Zeile, Generation, Marke

    /// W2 und W3: Die Zeile trägt die Staging-Generation (= nach dem Umschwenk die aktive), der
    /// Nachlauf räumt die der Vorgängerin, und die Marke folgt dem Marker (Teil B).
    @Test func theListRowCarriesTheStagingGenerationAndTheNextImportReplacesIt() async throws {
        let fx = try Fixture()
        try await fx.importFeeds([Self.feed([Self.programme("a.de", from: "100000", to: "110000")])])
        let first = try #require(try fx.activeGeneration())
        #expect(try Self.listRows(fx.container, source: fx.sourceID).map(\.generation) == [first])

        try await fx.importFeeds([Self.feed([Self.programme("b.de", from: "100000", to: "110000")])])
        let second = try #require(try fx.activeGeneration())
        #expect(second != first)
        #expect(try Self.listRows(fx.container, source: fx.sourceID).map(\.generation) == [second])
        let meta = try ModelContext(fx.container).fetch(FetchDescriptor<CachedSourceMeta>())
        #expect(meta.allSatisfy { $0.programmeChannelListGeneration == second }, "die Marke folgt dem Marker")
    }

    /// Ein gescheiterter Lauf hinterlässt keine Listenzeile seiner Staging-Generation (B19-Vorstufe:
    /// kein Zustand aus einem verworfenen Lauf).
    @Test func aFailedImportLeavesNoListRowOfItsStagingGeneration() async throws {
        let fx = try Fixture()
        try await fx.importFeeds([Self.feed([Self.programme("alt.de", from: "100000", to: "110000")])])
        let before = try Self.listRows(fx.container, source: fx.sourceID)
        #expect(before.count == 1)

        // Der Fehler im Rest des Feeds wirft nach dem Parser; die Listenzeile entsteht nie.
        let broken = Self.feed([Self.programme("neu.de", from: "100000", to: "110000")]) + "<programme"
        await #expect(throws: (any Error).self) { try await fx.importFeeds([broken]) }

        let after = try Self.listRows(fx.container, source: fx.sourceID)
        #expect(after.map(\.generation) == before.map(\.generation))
        // Ein Fehler NACH dem Schreiben der Liste: Der Löschweg der Staging-Generation räumt sie.
        let marker = try #require(try fx.activeGeneration())
        let source = fx.sourceID
        await #expect(throws: EPGIconTestError.self) {
            try await fx.cache.swapForTest(sourceID: source) { context, generation in
                context.insert(CachedEPGChannelList(
                    sourceID: source, generation: generation, formatVersion: 1, entryCount: 0, entries: Data()
                ))
                try context.save()
                throw EPGIconTestError.injected
            }
        }
        #expect(try Self.listRows(fx.container, source: fx.sourceID).map(\.generation) == [marker])
    }
}

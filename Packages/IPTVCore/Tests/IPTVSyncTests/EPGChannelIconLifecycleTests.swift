import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// **Löschwege und Sichtbarkeit der Senderlogos** (B-904, Plan §2.3 und Grenzliste Nr. 9 und 10).
///
/// Jeder Weg, der `CachedEPGChannelName` räumt, räumt auch die Logos. Jeder der sieben Wege hat
/// hier einen eigenen Test, und jeder ist so gebaut, dass er **nur dann** besteht, wenn genau
/// dieser Weg die Logos erfasst — die anderen Wege können ihn nicht stellvertretend erfüllen.
@Suite struct EPGChannelIconLifecycleTests {
    private typealias Fixture = EPGIconFixture

    private func guide(_ id: String, icon: String) -> String {
        Fixture.feed(channels: [EPGIconChannel(id: id, names: [id], icon: icon)], programmesOn: [id])
    }

    private func insert(
        _ rows: [(id: String, generation: UUID?)], source: UUID, in container: ModelContainer
    ) throws {
        let context = ModelContext(container)
        for row in rows {
            context.insert(CachedEPGChannelIcon(
                channelTvgID: row.id, iconURL: "https://l.example/\(row.id).png",
                sourceID: source, generation: row.generation
            ))
        }
        try context.save()
    }

    // MARK: - Die sieben Löschwege

    /// Weg 1 — Reste OHNE Marker: Eine Quelle, die noch nie umgeschwenkt hat, räumt fremde
    /// Generationen zu Beginn des nächsten Imports. Der Rest ist vor dem Import unsichtbar.
    @Test func way1AbandonedRowsWithoutAMarkerAreCleared() async throws {
        let fx = try Fixture()
        try insert([(id: "waise", generation: UUID())], source: fx.sourceID, in: fx.container)
        #expect(try await fx.visibleIcon(forID: "waise") == nil)

        try await fx.importFeeds([guide("neu", icon: "https://l.example/neu.png")])

        #expect(try fx.allIconRows().map(\.channelTvgID) == ["neu"])
    }

    /// Weg 2 — Reste MIT Marker, beide Prädikate (`NULL != 'G'`). Der Import scheitert danach,
    /// damit weder der Nachlauf (Weg 3) noch die Quellen-Löschung ihn stellvertretend erfüllen:
    /// Nur das Räumen zu Beginn kann die Reste entfernt haben.
    @Test func way2AbandonedRowsWithAMarkerAreClearedAtTheStartOfTheNextImport() async throws {
        let fx = try Fixture()
        try await fx.importFeeds([guide("alt", icon: "https://l.example/alt.png")])
        try insert([(id: "ohne-generation", generation: nil), (id: "fremde-generation", generation: UUID())],
                   source: fx.sourceID, in: fx.container)
        #expect(try fx.allIconRows().count == 3)

        let kaputt = guide("neu", icon: "https://l.example/neu.png") + "<programme"
        await #expect(throws: (any Error).self) { try await fx.importFeeds([kaputt]) }

        #expect(try fx.allIconRows().map(\.channelTvgID) == ["alt"])
    }

    /// Weg 3 — der Nachlauf nach dem Umschwenk räumt die vorige Generation.
    @Test func way3TheReclaimAfterTheSwapClearsThePreviousGeneration() async throws {
        let fx = try Fixture()
        try await fx.importFeeds([guide("alt", icon: "https://l.example/alt.png")])
        let first = try #require(try fx.activeGeneration())
        #expect(try fx.allIconRows().map(\.generation) == [first])

        try await fx.importFeeds([guide("neu", icon: "https://l.example/neu.png")])

        let rows = try fx.allIconRows()
        #expect(rows.map(\.channelTvgID) == ["neu"])
        #expect(rows.first?.generation != first)
    }

    /// Weg 3, beide Prädikate: Der Nachlauf allein (ohne Vorlauf) räumt fremde Generationen UND
    /// generationslose Reste bei gesetztem Marker, lässt aber die aktive Generation stehen.
    @Test func way3TheReclaimClearsForeignAndGenerationlessRowsButKeepsTheActiveOne() async throws {
        let fx = try Fixture()
        let active = UUID()
        try insert([
            (id: "aktiv", generation: active), (id: "fremd", generation: UUID()),
            (id: "ohne", generation: nil)
        ], source: fx.sourceID, in: fx.container)

        await fx.cache.reclaimForTest(sourceID: fx.sourceID, activeGeneration: active)

        #expect(try fx.allIconRows().map(\.channelTvgID) == ["aktiv"])
    }

    /// Weg 4 — Staging nach Fehler: steht in `EPGChannelIconImportTests` (`aFailureAfterTheIconsWereWritten…`),
    /// hier ergänzt um die zweite Quelle: Das Räumen trifft nur die eigene Quelle.
    @Test func way4TheStagingClearingLeavesOtherSourcesAlone() async throws {
        let fx = try Fixture()
        let other = UUID()
        try seedSource(sourceID: other, in: fx.container)
        try insert([(id: "fremd", generation: UUID())], source: other, in: fx.container)

        await #expect(throws: EPGIconTestError.self) {
            try await fx.cache.swapForTest(sourceID: fx.sourceID) { context, generation in
                context.insert(CachedEPGChannelIcon(
                    channelTvgID: "eigen", iconURL: "https://l.example/e.png",
                    sourceID: fx.sourceID, generation: generation
                ))
                try context.save()
                throw EPGIconTestError.injected
            }
        }

        #expect(try fx.allIconRows().isEmpty)
        #expect(try fx.allIconRows(of: other).map(\.channelTvgID) == ["fremd"])
    }

    /// Weg 5 — `deleteExistingProgrammes`, die Leerung. Nur diese Quelle, alle Generationen.
    @Test func way5ClearingTheExistingGuideRemovesAllIconsOfTheSource() async throws {
        let fx = try Fixture()
        let other = UUID()
        try seedSource(sourceID: other, in: fx.container)
        try await fx.importFeeds([guide("a", icon: "https://l.example/a.png")])
        try insert([(id: "waise", generation: UUID())], source: fx.sourceID, in: fx.container)
        try insert([(id: "fremd", generation: UUID())], source: other, in: fx.container)

        try await fx.cache.clearExistingProgrammesForTest(sourceID: fx.sourceID)

        #expect(try fx.allIconRows().isEmpty)
        #expect(try fx.allIconRows(of: other).map(\.channelTvgID) == ["fremd"])
    }

    /// Weg 6 — Quellen-Löschung (`removeAll`).
    @Test func way6RemovingTheSourceClearsEveryGenerationOfIcons() async throws {
        let fx = try Fixture()
        let other = UUID()
        try seedSource(sourceID: other, in: fx.container)
        try await fx.importFeeds([guide("a", icon: "https://l.example/a.png")])
        try insert([(id: "waise", generation: UUID())], source: fx.sourceID, in: fx.container)
        try insert([(id: "fremd", generation: UUID())], source: other, in: fx.container)

        try await fx.cache.removeAll(sourceID: fx.sourceID)

        #expect(try fx.allIconRows().isEmpty)
        #expect(try fx.allIconRows(of: other).map(\.channelTvgID) == ["fremd"])
    }

    /// Weg 7 — App-Reset: Beide Partitionen (`deleteAll`, `deleteCatalog`) räumen die Logos.
    @Test func way7TheAppResetCoverageDeletesTheIcons() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let source = UUID()
        try insert([(id: "a", generation: UUID()), (id: "b", generation: nil)], source: source, in: container)

        let all = ModelContext(container)
        try AppResetLocalCoverage.deleteAll(in: all)
        try all.save()
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<CachedEPGChannelIcon>()) == 0)

        try insert([(id: "c", generation: UUID())], source: source, in: container)
        let catalog = ModelContext(container)
        try AppResetLocalCoverage.deleteCatalog(in: catalog)
        try catalog.save()
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<CachedEPGChannelIcon>()) == 0)
        #expect(AppResetLocalCoverage.catalogTypes.contains(ObjectIdentifier(CachedEPGChannelIcon.self)))
    }

    // MARK: - Grenzliste Nr. 10: fremde Generationen sind unsichtbar

    @Test func anOrphanedGenerationIsInvisibleThroughTheReadPath() async throws {
        let fx = try Fixture()
        try await fx.importFeeds([guide("a", icon: "https://l.example/a.png")])
        try insert([
            (id: "waise", generation: UUID()),
            (id: "ohne", generation: nil)
        ], source: fx.sourceID, in: fx.container)

        #expect(try await fx.visibleIcon(forID: "a") == "https://l.example/a.png")
        #expect(try await fx.visibleIcon(forID: "waise") == nil)
        #expect(try await fx.visibleIcon(forID: "ohne") == nil)
    }

    /// Vor dem ersten Umschwenk (kein Marker) sind genau die generationslosen Zeilen sichtbar.
    @Test func withoutAMarkerOnlyRowsWithoutAGenerationAreVisible() async throws {
        let fx = try Fixture()
        try insert([(id: "alt", generation: nil), (id: "fremd", generation: UUID())],
                   source: fx.sourceID, in: fx.container)
        #expect(try await fx.visibleIcon(forID: "alt") == "https://l.example/alt.png")
        #expect(try await fx.visibleIcon(forID: "fremd") == nil)
    }

    @Test func theSameIdentifierInAnotherSourceIsNeverReturned() async throws {
        let fx = try Fixture()
        let other = UUID()
        try seedSource(sourceID: other, in: fx.container)
        try insert([(id: "geteilt", generation: nil)], source: other, in: fx.container)
        #expect(try await fx.visibleIcon(forID: "geteilt") == nil)
    }
}

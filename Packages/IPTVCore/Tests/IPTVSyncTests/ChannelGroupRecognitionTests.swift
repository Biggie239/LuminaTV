import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-906 PR C: `ChannelGroupSummary.isRecognized` — die Erkennung je gefaltetem Schlüssel, die die
/// Kontextmenüs der Tabs übernehmen. Dieselbe Schlüsselmenge wie Lesefilter und Übersicht, auch bei
/// Altbestand mit doppelten Gruppenzeilen (`nil` und `""`).
@MainActor
@Suite struct ChannelGroupRecognitionTests {
    private let source = UUID()

    struct Row {
        let title: String?
        let count: Int
        let adult: Int

        init(_ title: String?, _ count: Int, _ adult: Int) {
            self.title = title
            self.count = count
            self.adult = adult
        }
    }

    private func container(_ rows: [Row], kind: ChannelKind = .vod) throws -> ModelContainer {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        for row in rows {
            container.mainContext.insert(CachedChannelGroup(
                sourceID: source, kind: kind, groupTitle: row.title, channelCount: row.count,
                adultChannelCount: row.adult
            ))
        }
        try container.mainContext.save()
        return container
    }

    private func open(
        recognized: Bool = true, exempt: Set<HiddenGroupKey> = []
    ) -> ContentLockScope {
        let list = ContentLockList(locksRecognizedAdult: recognized, exemptGroups: exempt)!
        return ContentLockScope(snapshot: .unlocked, marking: list)
    }

    private func listing(
        _ container: ModelContainer, _ scope: ContentLockScope, kind: ChannelKind = .vod
    ) async throws -> [ChannelGroupSummary] {
        try await ChannelCacheRepository.make(modelContainer: container)
            .groupListing(sourceIDs: [source], kind: kind, locks: scope).summaries
    }

    private func key(_ title: String?) -> HiddenGroupKey {
        HiddenGroupKey(sourceID: source, kind: .vod, groupTitle: title)
    }

    @Test func providerMajorityFlagMarksARecognizedCategoryWithoutASuspiciousName() async throws {
        let container = try container([Row("Kino", 10, 0), Row("Abend", 10, 8), Row("Wenig", 10, 4)])
        let summaries = try await listing(container, open())
        #expect(summaries.first { $0.groupTitle == "Abend" }?.isRecognized == true)
        #expect(summaries.first { $0.groupTitle == "Kino" }?.isRecognized == false)
        // Genau die Hälfte ist keine Mehrheit.
        #expect(summaries.first { $0.groupTitle == "Wenig" }?.isRecognized == false)
    }

    @Test func recognitionDoesNotDependOnARelease() async throws {
        let container = try container([Row("XXX Movies", 10, 0)])
        let summaries = try await listing(container, open(exempt: [key("XXX Movies")]))
        #expect(summaries.first?.isRecognized == true)
        // Freigegeben heißt: nicht markiert gesperrt — die Erkennung bleibt trotzdem.
        #expect(summaries.first?.isLocked == false)
    }

    @Test func nothingIsRecognizedWhenDetectionIsOffOrThereIsNoLockScope() async throws {
        let container = try container([Row("XXX Movies", 10, 0), Row("Abend", 10, 9)])
        let off = try await listing(container, .off)
        #expect(off.allSatisfy { !$0.isRecognized })
        let switchedOff = try await listing(container, open(recognized: false))
        #expect(switchedOff.allSatisfy { !$0.isRecognized })
    }

    /// Altbestand mit mehreren Gruppenzeilen desselben gefalteten Schlüssels. Das einzige Signal
    /// (Anbieter-Mehrheit) liegt auf einer Zeile, die die Anzeige nicht trägt: bei `nil` neben `""`
    /// (zwei Anzeigezeilen, eine ohne Signal) oder bei einem echten Duplikat (die Anzeige behält die
    /// erste Zeile, das Signal steht auf der verworfenen).
    static let legacyShapes: [[Row]] = [
        [Row(nil, 10, 0), Row("", 10, 8)],
        [Row("", 10, 0), Row(nil, 10, 8)],
        [Row(nil, 10, 0), Row(nil, 10, 8)],
        [Row("", 10, 0), Row("", 10, 8)],
        [Row(nil, 10, 8), Row(nil, 10, 0)]
    ]

    @Test(arguments: 0..<5)
    func legacyDuplicateRowsOfOhneGruppeShareOneRecognition(shape: Int) async throws {
        let container = try container(Self.legacyShapes[shape])
        let summaries = try await listing(container, open())
        #expect(!summaries.isEmpty)
        // Jede angezeigte Zeile des gefalteten Schlüssels gilt als erkannt, auch die ohne eigenes Signal.
        #expect(summaries.allSatisfy { $0.isRecognized })
        // Die Übersicht urteilt über denselben Schlüssel gleich.
        let overview = try await ChannelCacheRepository.make(modelContainer: container).contentOverview(
            sourceID: source, kind: .vod, locks: open(), offset: 0, limit: 100
        )
        #expect(overview.rows.count == 1)
        #expect(overview.rows.first?.isRecognized == true)
    }

    @Test func theRecognizedSummaryOpensWithOneStepRelease() async throws {
        let container = try container([Row(nil, 10, 0), Row("", 10, 8)])
        let summary = try #require(try await listing(container, open()).first { $0.groupTitle == nil })
        let rig = try ParentalControlModelTests.Rig(existingPIN: "1234")
        await rig.model.load()
        #expect(await rig.model.verify(ParentalPIN("1234")!) == .verified)
        let ohneGruppe = key(nil)
        #expect(rig.model.isLockClosed(group: ohneGruppe, isRecognized: summary.isRecognized))
        #expect(await rig.model.openLock(group: ohneGruppe, isRecognized: summary.isRecognized))
        #expect(rig.model.lockList.exemptGroups == [ohneGruppe])
        #expect(rig.model.lockList.lockedGroups.isEmpty)
    }
}

import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

@Suite struct ChannelGroupHealGateRevalidationTests {
    /// B-634 Folgefund: Das Quellen-Tor kann den Commit NACH der ersten Token-Prüfung anhalten.
    /// Läuft während dieses Wartens ein kompletter Import, darf der alte Scan beim Eintritt nicht
    /// mehr seine Gruppen zurückschreiben. Der Test hält genau dieses Tor statt eine Uhr zu nutzen.
    @Test func groupHealRevalidatesAfterWaitingForTheSourceGate() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try seedChannels(container: container, sourceID: sourceID, kind: .live, groups: ["Alt": 3])

        let persisted = ModelContext(container)
        persisted.insert(CachedChannelGroup(
            sourceID: sourceID, kind: .live, groupTitle: "Frisch", channelCount: 99
        ))
        try persisted.save()

        let holderMayFinish = TestSignal()
        let holderHasEntered = TestSignal()
        let holder = Task {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID) {
                await holderHasEntered.open()
                await holderMayFinish.wait()
            }
        }
        await holderHasEntered.wait()

        let heal = Task { try await repo.healForTest(sourceID: sourceID, kind: .live) }
        await waitUntil("der Heal wartet nach dem Scan am Quellentor") {
            await SourceWriteGate.shared.state(sourceID: sourceID).waiting == 1
        }

        ImportActivityRegistry.shared.begin(sourceID: sourceID)
        ImportActivityRegistry.shared.end(sourceID: sourceID)
        await holderMayFinish.open()
        try await holder.value

        let result = try await heal.value
        let after = ModelContext(container)
        let rows = try after.fetch(FetchDescriptor<CachedChannelGroup>(
            predicate: #Predicate { $0.sourceID == sourceID }
        ))
        #expect(rows.map(\.groupTitle) == ["Frisch"])
        #expect(rows.map(\.channelCount) == [99])
        #expect(result.map(\.groupTitle) == ["Frisch"])
        #expect(result.map(\.channelCount) == [99])
    }

    private func seedChannels(
        container: ModelContainer, sourceID: UUID, kind: ChannelKind, groups: [String: Int]
    ) throws {
        let context = ModelContext(container)
        var order = 0
        for (group, count) in groups.sorted(by: { $0.key < $1.key }) {
            for index in 0..<count {
                context.insert(CachedChannel(
                    streamID: "\(group)-\(index)", name: "\(group) \(index)", logoURL: nil,
                    groupTitle: group, kind: kind, sourceID: sourceID,
                    normalizedStreamKey: "key-\(group)-\(index)", importOrder: order
                ))
                order += 1
            }
        }
        try context.save()
    }
}

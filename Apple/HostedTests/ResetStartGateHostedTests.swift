import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// Die Startsperren von Import und Quellenwechsel (B-728).
///
/// Sie leben in der App, nicht im Paket — deshalb hier, im gehosteten Bündel.
/// Ohne diesen Test könnte `recordResetRefusal` an den beiden `start`/`request`-
/// Türen entfallen, und die Paket-Suite bliebe grün.
@Suite struct ResetStartGateHostedTests {
    @MainActor
    @Test func importStartRecordsARefusalWhileAResetIsRunning() throws {
        let gate = ActivityQuiesce()
        gate.engage(.resetIncomplete)
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let source = SourceSnapshot(
            id: UUID(), kind: .m3uURL, displayName: "Reset",
            credentialRef: UUID(), createdAt: Date()
        )
        let controller = ImportFlowController()
        ActivityQuiesce.$current.withValue(gate) {
            controller.start(source: source, container: container)
        }
        #expect(controller.lastStartRefusal?.reason == .resetIncomplete)
        #expect(!controller.isPresented)
        controller.clearStartRefusal()
        #expect(controller.lastStartRefusal == nil)
    }

    @MainActor
    @Test func importQueueStartRecordsARefusalWhileAResetIsRunning() throws {
        let gate = ActivityQuiesce()
        gate.engage(.resetIncomplete)
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let first = SourceSnapshot(
            id: UUID(), kind: .m3uURL, displayName: "Erste",
            credentialRef: UUID(), createdAt: Date()
        )
        let second = SourceSnapshot(
            id: UUID(), kind: .xtream, displayName: "Zweite",
            credentialRef: UUID(), createdAt: Date()
        )
        let controller = ImportFlowController()
        ActivityQuiesce.$current.withValue(gate) {
            controller.start(sources: [first, second], container: container)
        }
        #expect(controller.lastStartRefusal?.reason == .resetIncomplete)
        #expect(!controller.isPresented)
        #expect(controller.queuePosition == nil)
    }

    @MainActor
    @Test func sourceSwitchRequestRecordsARefusalAndDoesNotRewriteTheActiveSource() throws {
        let gate = ActivityQuiesce()
        gate.engage()
        let domain = "de.lokalwerk.iptv.reset-switch-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let previous = UUID()
        ActiveSourceStore.setStoredID(previous, defaults)
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let target = SourceSnapshot(
            id: UUID(), kind: .xtream, displayName: "Andere",
            credentialRef: UUID(), createdAt: Date()
        )
        ActivityQuiesce.$current.withValue(gate) {
            SourceSwitchCoordinator.shared.request(
                authorization: .system(.activeSourceReconciliation), target: target, committedSourceID: previous, container: container
            )
        }
        #expect(SourceSwitchCoordinator.shared.lastStartRefusal?.reason == .resetInProgress)
        #expect(ActiveSourceStore.storedID(defaults) == previous)

        SourceSwitchCoordinator.shared.clearStartRefusal()
        #expect(SourceSwitchCoordinator.shared.lastStartRefusal == nil)
    }

    @MainActor
    @Test func cancelInFlightWorkClearsAStaleSourceSwitchRefusal() async throws {
        let gate = ActivityQuiesce()
        gate.engage()
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let target = SourceSnapshot(
            id: UUID(), kind: .xtream, displayName: "Andere",
            credentialRef: UUID(), createdAt: Date()
        )
        ActivityQuiesce.$current.withValue(gate) {
            SourceSwitchCoordinator.shared.request(
                authorization: .system(.activeSourceReconciliation), target: target, committedSourceID: UUID(), container: container
            )
        }
        #expect(SourceSwitchCoordinator.shared.lastStartRefusal != nil)
        await SourceSwitchCoordinator.shared.cancelInFlightWork()
        #expect(SourceSwitchCoordinator.shared.lastStartRefusal == nil)
    }
}

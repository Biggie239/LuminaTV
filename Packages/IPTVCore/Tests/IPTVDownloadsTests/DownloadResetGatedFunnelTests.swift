import Foundation
import IPTVModels
import SwiftData
import Testing
@testable import IPTVDownloads
@testable import IPTVSync

/// Der Download-Trichter der Reset-Sperre. Aus `IPTVSyncTests/ResetGatedFunnelTests`
/// herausgelöst (B-771), weil `DownloadRegistry` im Download-Modul liegt; die übrigen Trichter
/// und die Gegenprobe ohne Sperre bleiben dort.
@Suite struct DownloadResetGatedFunnelTests {
    private func engagedGate() -> ActivityQuiesce {
        let gate = ActivityQuiesce()
        gate.engage()
        return gate
    }

    private func count<T: PersistentModel>(_ type: T.Type, in container: ModelContainer) throws -> Int {
        try ModelContext(container).fetchCount(FetchDescriptor<T>())
    }

    @Test func downloadRegistryRefusesToEnqueue() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let registry = DownloadRegistry(modelContainer: container)
        await ActivityQuiesce.$current.withValue(engagedGate()) {
            await #expect(throws: ActivityQuiesced.self) {
                _ = try await registry.enqueue(
                    streamID: "1", sourceID: UUID(), kind: .vod, displayTitle: "Film"
                )
            }
        }
        #expect(try count(OfflineDownload.self, in: container) == 0)
    }
}

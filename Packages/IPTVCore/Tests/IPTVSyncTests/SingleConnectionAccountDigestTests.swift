import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-860: `singleConnectionAccountDigests()` entscheidet, ob sich ein Gerät in der
/// Präsenz-Zone registriert. Es zählt nur eine **gelesene** Grenze 1 mit Konto-Abdruck.
@Suite(.serialized) struct SingleConnectionAccountDigestTests {
    private func insertMeta(
        in container: ModelContainer, digest: String?, maxConnections: Int?
    ) throws {
        let context = ModelContext(container)
        let meta = CachedSourceMeta(sourceID: UUID(), lastRefreshedAt: .now)
        meta.accountDigest = digest
        meta.maxConnections = maxConnections
        context.insert(meta)
        try context.save()
    }

    @Test func onlyAccountsWithAReadLimitOfOneCount() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        try insertMeta(in: container, digest: "eins-a", maxConnections: 1)
        // Playlist- und Xtream-Fassung desselben Kontos: ein Abdruck.
        try insertMeta(in: container, digest: "eins-a", maxConnections: 1)
        try insertMeta(in: container, digest: "eins-b", maxConnections: 1)
        try insertMeta(in: container, digest: "mehr", maxConnections: 4)
        try insertMeta(in: container, digest: nil, maxConnections: 1)
        try insertMeta(in: container, digest: "ungelesen", maxConnections: nil)

        let cache = ChannelCacheRepository.make(modelContainer: container)

        #expect(try await cache.singleConnectionAccountDigests() == ["eins-a", "eins-b"])
    }

    @Test func anEmptyCacheHasNoSingleConnectionAccount() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)

        #expect(try await cache.singleConnectionAccountDigests().isEmpty)
    }
}

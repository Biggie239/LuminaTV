import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-906 PR A, Plan 9b, Zeile 24: Ein Nicht-Ereignis ist nie ein verbindlicher Beginn. Die beiden
/// Beweise, auf die der Trichter sich stützt, an den echten Bausteinen.
@Suite struct SourceMutationNoOpProofTests {
    @Test func cacheRemovalReportsWhetherRowsWereActuallyDeleted() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        #expect(try await repo.removeAll(sourceID: sourceID) == false, "leerer Cache: Nicht-Ereignis")
        try await repo.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(streamID: "a1", name: "A1", groupTitle: "DE", kind: .live)
        ])
        #expect(try await repo.removeAll(sourceID: sourceID) == true, "Zeilen waren da und sind weg")
        #expect(try await repo.removeAll(sourceID: sourceID) == false, "zweiter Lauf ist wieder ein Nicht-Ereignis")
    }

    @Test func cacheRemovalRefusedByTheGrantReportsNothingAndChangesNothing() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await repo.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(streamID: "a1", name: "A1", groupTitle: "DE", kind: .live)
        ])
        await #expect(throws: ParentalSensitiveRefusal.self) {
            try await repo.removeAll(sourceID: sourceID, proceed: { false })
        }
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<CachedChannel>()) == 1)
    }

    @Test func credentialRemovalSeparatesRemovedFromNotFound() {
        // Standardumsetzung über `peek` (In-Memory-Fake ohne eigene Überschreibung).
        let store = FunnelMemoryStore()
        let ref = UUID()
        #expect(store.removeReporting(credentialRef: ref) == .notFound)
        try? store.save(credentialRef: ref, secret: Data("x".utf8))
        #expect(store.removeReporting(credentialRef: ref) == .removed)
        #expect(store.removeReporting(credentialRef: ref) == .notFound)
        try? store.save(credentialRef: ref, secret: Data("x".utf8))
        store.failRemovals(true)
        #expect(store.removeReporting(credentialRef: ref) == .failed)
    }

    @Test func fallbackStoreReportsRemovedIfEitherSideHeldTheEntry() throws {
        let primary = FunnelMemoryStore()
        let secondary = FunnelMemoryStore()
        let store = FallbackCredentialStore(primary: primary, secondary: secondary)
        let ref = UUID()
        #expect(store.removeReporting(credentialRef: ref) == .notFound)
        try secondary.save(credentialRef: ref, secret: Data("x".utf8))
        #expect(store.removeReporting(credentialRef: ref) == .removed)
        #expect(secondary.value(ref) == nil)
    }
}

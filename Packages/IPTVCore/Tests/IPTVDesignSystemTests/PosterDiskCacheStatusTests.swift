import Foundation
import Testing
@testable import IPTVDesignSystem

@Suite struct PosterDiskCacheStatusTests {

    private func makeRoot() throws -> URL {
        let root = URL.temporaryDirectory.appending(path: "poster-status-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @MainActor
    @Test func refreshReadsTheOccupiedBytesFromTheStore() async throws {
        let store = PosterDiskStore(root: try makeRoot())
        await store.store(Data(repeating: 7, count: 80), for: URL(string: "https://example.com/a.jpg")!)
        let status = PosterDiskCacheStatus(store: store)

        await status.refresh()

        #expect(status.occupiedBytes == 80)
        #expect(status.isClearing == false)
    }

    @MainActor
    @Test func clearEmptiesTheStoreAndRemeasures() async throws {
        let store = PosterDiskStore(root: try makeRoot())
        await store.store(Data(repeating: 7, count: 80), for: URL(string: "https://example.com/a.jpg")!)
        let status = PosterDiskCacheStatus(store: store)
        await status.refresh()

        await status.clear()

        #expect(status.occupiedBytes == 0)
        #expect(status.isClearing == false)
        #expect(await store.data(for: URL(string: "https://example.com/a.jpg")!) == nil)
    }

    @MainActor
    @Test func anUnmeasuredStatusDoesNotClaimZeroBytes() {
        let status = PosterDiskCacheStatus(store: PosterDiskStore(root: URL.temporaryDirectory))
        #expect(status.occupiedBytes == nil)
    }
}

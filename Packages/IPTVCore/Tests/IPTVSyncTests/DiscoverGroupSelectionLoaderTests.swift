import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

@Suite struct DiscoverGroupSelectionLoaderTests {
    private enum TestError: Error {
        case fetchFailed
    }

    private actor SelectionProbe {
        private(set) var storedReadCount = 0
        private(set) var persistedTitles: [String?] = []

        func storedSelection() -> DiscoverGroupSelectionState {
            storedReadCount += 1
            return .selected(groupTitle: "Alt")
        }

        func persist(_ title: String?) {
            persistedTitles.append(title)
        }
    }

    @Test func failedGroupsFetchReturnsFailureWithoutResolvingOrPersisting() async {
        let probe = SelectionProbe()
        let sourceID = UUID()
        let loader = DiscoverGroupSelectionLoader(
            fetchGroups: { _, _ in throw TestError.fetchFailed },
            loadStoredSelection: { _, _, _ in await probe.storedSelection() },
            persistSelection: { title, _, _ in await probe.persist(title) }
        )

        let result = await loader.load(sourceID: sourceID, kind: .vod)

        #expect(result == .failed)
        #expect(await probe.storedReadCount == 0)
        #expect(await probe.persistedTitles.isEmpty)
    }
}

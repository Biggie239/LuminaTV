import Foundation
import Testing
@testable import IPTVSync

@Suite struct SourceSwitchActivityRegistryTests {
    @Test func remainsActiveUntilEverySceneFinishesItsImport() {
        let first = UUID()
        let second = UUID()
        var registry = SourceSwitchActivityRegistry()

        registry.setActive(true, sceneID: first)
        registry.setActive(true, sceneID: second)
        registry.setActive(false, sceneID: first)

        #expect(registry.hasActiveScene)
        registry.setActive(false, sceneID: second)
        #expect(!registry.hasActiveScene)
    }

    @Test func duplicateSceneUpdatesAreIdempotent() {
        let sceneID = UUID()
        var registry = SourceSwitchActivityRegistry()

        let firstActivation = registry.setActive(true, sceneID: sceneID)
        let duplicateActivation = registry.setActive(true, sceneID: sceneID)
        let deactivation = registry.setActive(false, sceneID: sceneID)

        #expect(firstActivation)
        #expect(!duplicateActivation)
        #expect(deactivation)
        #expect(!registry.hasActiveScene)
    }
}

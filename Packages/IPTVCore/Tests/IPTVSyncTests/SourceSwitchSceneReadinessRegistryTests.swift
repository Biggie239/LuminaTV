import Foundation
import Testing
@testable import IPTVSync

@Suite struct SourceSwitchSceneReadinessRegistryTests {
    private let firstSceneID = UUID(uuidString: "00000000-0000-0000-0000-000000000011")!
    private let secondSceneID = UUID(uuidString: "00000000-0000-0000-0000-000000000012")!

    @Test func waitsForEveryRegisteredSceneInCurrentGeneration() {
        var registry = SourceSwitchSceneReadinessRegistry()
        registry.register(sceneID: firstSceneID)
        registry.register(sceneID: secondSceneID)
        registry.begin(generation: 4)

        #expect(registry.isReady == false)
        let firstPublished = registry.publish(sceneID: firstSceneID, generation: 4)
        #expect(firstPublished)
        #expect(registry.isReady == false)
        let secondPublished = registry.publish(sceneID: secondSceneID, generation: 4)
        #expect(secondPublished)
        #expect(registry.isReady)
    }

    @Test func ignoresPublicationFromStaleGeneration() {
        var registry = SourceSwitchSceneReadinessRegistry()
        registry.register(sceneID: firstSceneID)
        registry.begin(generation: 7)

        let stalePublishWasAccepted = registry.publish(sceneID: firstSceneID, generation: 6)
        #expect(stalePublishWasAccepted == false)
        #expect(registry.isReady == false)
    }

    @Test func identifiesOnlyCurrentPreparationGeneration() {
        var registry = SourceSwitchSceneReadinessRegistry()
        registry.begin(generation: 7)

        #expect(registry.isCurrent(generation: 7))
        #expect(registry.isCurrent(generation: 6) == false)
    }

    @Test func addedSceneBlocksCurrentGenerationUntilItPublishes() {
        var registry = SourceSwitchSceneReadinessRegistry()
        registry.register(sceneID: firstSceneID)
        registry.begin(generation: 2)
        registry.publish(sceneID: firstSceneID, generation: 2)
        #expect(registry.isReady)

        let wasAdded = registry.register(sceneID: secondSceneID)
        #expect(wasAdded)
        #expect(registry.isReady == false)
        registry.publish(sceneID: secondSceneID, generation: 2)
        #expect(registry.isReady)
    }

    @Test func removedSceneNoLongerBlocksCurrentGeneration() {
        var registry = SourceSwitchSceneReadinessRegistry()
        registry.register(sceneID: firstSceneID)
        registry.register(sceneID: secondSceneID)
        registry.begin(generation: 3)
        registry.publish(sceneID: firstSceneID, generation: 3)

        let wasRemoved = registry.remove(sceneID: secondSceneID)
        #expect(wasRemoved)
        #expect(registry.isReady)
    }

    @Test func newGenerationInvalidatesEveryEarlierPublication() {
        var registry = SourceSwitchSceneReadinessRegistry()
        registry.register(sceneID: firstSceneID)
        registry.register(sceneID: secondSceneID)
        registry.begin(generation: 8)
        registry.publish(sceneID: firstSceneID, generation: 8)
        registry.publish(sceneID: secondSceneID, generation: 8)
        #expect(registry.isReady)

        registry.begin(generation: 9)

        #expect(registry.isReady == false)
        let stalePublishWasAccepted = registry.publish(sceneID: firstSceneID, generation: 8)
        #expect(stalePublishWasAccepted == false)
        registry.publish(sceneID: firstSceneID, generation: 9)
        registry.publish(sceneID: secondSceneID, generation: 9)
        #expect(registry.isReady)
    }

    @Test func emptySceneSetStaysPendingUntilSomeoneParticipates() {
        var registry = SourceSwitchSceneReadinessRegistry()

        registry.begin(generation: 1)

        #expect(registry.isReady == false)
        registry.register(sceneID: firstSceneID)
        #expect(registry.isReady == false)
        let published = registry.publish(sceneID: firstSceneID, generation: 1)
        #expect(published)
        #expect(registry.isReady)
    }

    @Test func backgroundSceneDoesNotBlockCurrentGeneration() {
        var registry = SourceSwitchSceneReadinessRegistry()
        registry.register(sceneID: firstSceneID)
        registry.register(sceneID: secondSceneID)
        registry.begin(generation: 5)
        let firstPublished = registry.publish(sceneID: firstSceneID, generation: 5)
        #expect(firstPublished)
        #expect(registry.isReady == false)

        let didLeave = registry.setActive(false, sceneID: secondSceneID)
        #expect(didLeave)
        #expect(registry.isReady)
    }

    @Test func sceneReturningFromBackgroundBlocksUntilItPublishes() {
        var registry = SourceSwitchSceneReadinessRegistry()
        registry.register(sceneID: firstSceneID)
        registry.register(sceneID: secondSceneID)
        registry.begin(generation: 6)
        _ = registry.publish(sceneID: firstSceneID, generation: 6)
        _ = registry.setActive(false, sceneID: secondSceneID)
        #expect(registry.isReady)

        let didReturn = registry.setActive(true, sceneID: secondSceneID)
        #expect(didReturn)
        #expect(registry.isReady == false)
        let secondPublished = registry.publish(sceneID: secondSceneID, generation: 6)
        #expect(secondPublished)
        #expect(registry.isReady)
    }

    @Test func lastActiveSceneGoingBackgroundKeepsGenerationPending() {
        var registry = SourceSwitchSceneReadinessRegistry()
        registry.register(sceneID: firstSceneID)
        registry.begin(generation: 7)

        let didLeave = registry.setActive(false, sceneID: firstSceneID)
        #expect(didLeave)
        #expect(registry.hasParticipants == false)
        #expect(registry.isReady == false)

        let didReturn = registry.setActive(true, sceneID: firstSceneID)
        #expect(didReturn)
        #expect(registry.hasParticipants)
        #expect(registry.isReady == false)
        let published = registry.publish(sceneID: firstSceneID, generation: 7)
        #expect(published)
        #expect(registry.isReady)
    }

    @Test func lastReadySceneLeavingAbandonsTheQuorum() {
        var registry = SourceSwitchSceneReadinessRegistry()
        registry.register(sceneID: firstSceneID)
        registry.begin(generation: 8)
        let didPublish = registry.publish(sceneID: firstSceneID, generation: 8)
        #expect(didPublish)
        #expect(registry.isReady)
        #expect(registry.hasParticipants)

        let didLeave = registry.setActive(false, sceneID: firstSceneID)
        #expect(didLeave)
        #expect(registry.hasParticipants == false)
        #expect(registry.isReady == false)
        #expect(registry.shouldAbortInFlightWork)
    }
}

import Foundation
import Testing
@testable import IPTVSync

@Suite struct SourceSwitchPresentedReconciliationTests {
    private let oldSourceID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    private let newSourceID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    private let otherSourceID = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!

    @Test func tracksPreviousDeletionWithoutFailingALivingTarget() {
        var state = SourceSwitchState()
        state.begin(from: oldSourceID, to: newSourceID)

        let decision = state.presentedReconciliation(
            availableSourceIDs: [newSourceID, otherSourceID]
        )

        #expect(decision == .trackPrevious(exists: false))
        #expect(state.phase == .preparing(.categories))
    }

    @Test func failsWhenTheTargetDisappearsBeforeCommit() {
        var state = SourceSwitchState()
        state.begin(from: oldSourceID, to: newSourceID)

        let decision = state.presentedReconciliation(availableSourceIDs: [oldSourceID])

        #expect(decision == .failMissingTarget(previousExists: true))
    }

    @Test func revertsThePersistedValueWhenTheCommittedTargetDisappears() throws {
        var state = SourceSwitchState()
        state.begin(from: oldSourceID, to: newSourceID)
        _ = try state.complete(.categories)
        _ = try state.complete(.home)
        _ = try state.complete(.images)

        let decision = state.presentedReconciliation(availableSourceIDs: [oldSourceID])

        #expect(decision == .failMissingTarget(previousExists: true))
        #expect(state.fail(previousExists: true) == oldSourceID.uuidString)
    }

    @Test func alreadyFailedSwitchOnlyRefreshesPreviousAvailability() {
        var state = SourceSwitchState()
        state.begin(from: oldSourceID, to: newSourceID)
        _ = state.fail(previousExists: true)

        let missingPrevious = state.presentedReconciliation(availableSourceIDs: [newSourceID])
        #expect(missingPrevious == .trackPrevious(exists: false))
        #expect(state.phase == .failed)

        let missingTargetToo = state.presentedReconciliation(availableSourceIDs: [otherSourceID])
        #expect(missingTargetToo == .trackPrevious(exists: false))
        #expect(state.phase == .failed)
    }

    @Test func restoreAbortsWhenThePreviousSourceDisappears() {
        var state = SourceSwitchState()
        state.begin(from: oldSourceID, to: newSourceID)
        _ = state.fail(previousExists: true)
        let didRestore = state.beginRestore()
        #expect(didRestore)

        let decision = state.presentedReconciliation(availableSourceIDs: [newSourceID])
        #expect(decision == .abortRestore)
    }

    @Test func readyRestartStillRevertsPersistWhenTheTargetDisappears() throws {
        var state = SourceSwitchState()
        state.begin(from: oldSourceID, to: newSourceID)
        _ = try state.complete(.categories)
        _ = try state.complete(.home)
        _ = try state.complete(.images)
        state.restartHomePreparation()
        #expect(state.phase == .preparing(.home))
        #expect(state.targetWasCommitted)

        let decision = state.presentedReconciliation(availableSourceIDs: [oldSourceID])
        #expect(decision == .failMissingTarget(previousExists: true))
        #expect(state.fail(previousExists: true) == oldSourceID.uuidString)
    }

    @Test func missingTargetBeforeCommitDoesNotTouchPersist() {
        var state = SourceSwitchState()
        state.begin(from: oldSourceID, to: newSourceID)

        #expect(state.fail(previousExists: true) == nil)
    }

    @Test func missingTargetAfterCommitRestoresPreviousOrClears() throws {
        var withPrevious = SourceSwitchState()
        withPrevious.begin(from: oldSourceID, to: newSourceID)
        try commit(&withPrevious)

        var withoutPrevious = SourceSwitchState()
        withoutPrevious.begin(from: oldSourceID, to: newSourceID)
        try commit(&withoutPrevious)

        #expect(withPrevious.fail(previousExists: true) == oldSourceID.uuidString)
        #expect(withoutPrevious.fail(previousExists: false) == "")
    }

    private func commit(_ state: inout SourceSwitchState) throws {
        _ = try state.complete(.categories)
        _ = try state.complete(.home)
        _ = try state.complete(.images)
    }

    @Test func restoreIgnoresAMissingTargetWhilePreviousStillExists() {
        var state = SourceSwitchState()
        state.begin(from: oldSourceID, to: newSourceID)
        _ = state.fail(previousExists: true)
        let didRestore = state.beginRestore()
        #expect(didRestore)

        let decision = state.presentedReconciliation(availableSourceIDs: [oldSourceID])
        #expect(decision == .trackPrevious(exists: true))
        #expect(state.phase == .restoringPrevious)
    }
}

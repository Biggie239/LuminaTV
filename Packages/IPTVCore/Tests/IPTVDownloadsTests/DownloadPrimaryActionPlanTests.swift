import Foundation
import IPTVModels
import Testing
@testable import IPTVSync
@testable import IPTVDownloads

@Suite struct DownloadPrimaryActionPlanTests {
    @Test func aCancelledDownloadUsesTheRetryTransition() {
        #expect(DownloadPrimaryActionPlan.action(status: .cancelled, failureReason: nil) == .retry)
    }

    @Test func aPermanentlyMissingSourceIsRemovalOnly() {
        #expect(DownloadPrimaryActionPlan.action(
            status: .failed, failureReason: .sourceUnavailable
        ) == .remove)
    }

    @Test func aRetryRequiresPermissionForANewAttempt() {
        #expect(DownloadPrimaryActionPlan.action(
            status: .cancelled, failureReason: nil, allowsNewAttempt: false
        ) == .remove)
        #expect(DownloadPrimaryActionPlan.action(
            status: .failed, failureReason: .timedOut, allowsNewAttempt: false
        ) == .remove)
        #expect(DownloadPrimaryActionPlan.action(
            status: .interrupted, failureReason: .transferInterrupted, allowsNewAttempt: false
        ) == .remove)
    }

    @Test func managementActionsRemainAvailableWithoutANewAttempt() {
        #expect(DownloadPrimaryActionPlan.action(
            status: .downloading, failureReason: nil, allowsNewAttempt: false
        ) == .cancel)
        #expect(DownloadPrimaryActionPlan.action(
            status: .completed, failureReason: nil, allowsNewAttempt: false
        ) == .remove)
    }

    @Test func activeCompletedAndFailureStatesKeepTheirExistingActions() {
        #expect(DownloadPrimaryActionPlan.action(status: nil, failureReason: nil) == .start)
        #expect(DownloadPrimaryActionPlan.action(status: .downloading, failureReason: nil) == .cancel)
        #expect(DownloadPrimaryActionPlan.action(status: .completed, failureReason: nil) == .remove)
        #expect(DownloadPrimaryActionPlan.action(status: .failed, failureReason: .timedOut) == .retry)
        #expect(DownloadPrimaryActionPlan.action(
            status: .interrupted, failureReason: .unsupportedFormat
        ) == .remove)
    }

    @Test func aSuspendedDownloadIsResumedThroughTheRetryIntent() {
        // „Jetzt fortsetzen" (B-859) ist die Absicht `retry`; ohne Erlaubnis für einen neuen
        // Versuch bleibt nur das Entfernen, wie bei jeder anderen ruhenden Zeile.
        #expect(DownloadPrimaryActionPlan.action(status: .suspended, failureReason: nil) == .retry)
        #expect(DownloadPrimaryActionPlan.action(
            status: .suspended, failureReason: nil, allowsNewAttempt: false
        ) == .remove)
    }

    @Test func aRowWaitingForOwnPlaybackOffersNoResumeButOnlyCancel() {
        // B-859 PR 2: Sie setzt von selbst fort; „Jetzt fortsetzen" gäbe es nur für `accessContended`.
        #expect(DownloadPrimaryActionPlan.action(
            status: .suspended, failureReason: nil, suspensionReason: .ownPlayback
        ) == .cancel)
        #expect(DownloadPrimaryActionPlan.action(
            status: .suspended, failureReason: nil, suspensionReason: .accessContended
        ) == .retry)
    }

    @Test func aRowWaitingForAnotherDeviceOffersOnlyCancel() {
        // B-860: Die Fremdbelegung endet von selbst; „Jetzt fortsetzen" liefe ins Leere.
        #expect(DownloadPrimaryActionPlan.action(
            status: .suspended, failureReason: nil, suspensionReason: .remoteDevice
        ) == .cancel)
        #expect(DownloadPrimaryActionPlan.action(
            status: .suspended, failureReason: nil, suspensionReason: .remoteDevice,
            allowsNewAttempt: false
        ) == .cancel)
    }

    @Test func onlyCompletedRowsBecomePlaybackButtons() {
        for status in DownloadStatus.allCases {
            let expected: DownloadRowInteractionPlan.Mode = status == .completed
                ? .playable
                : .actionsOnly
            #expect(DownloadRowInteractionPlan.mode(for: status) == expected)
        }
    }

    @Test func aNewDownloadRequiresTheMatchingLiveSource() {
        let sourceID = UUID()

        #expect(DownloadControlAvailabilityPlan.canStart(
            expectedSourceID: sourceID, availableSourceID: sourceID
        ))
        #expect(!DownloadControlAvailabilityPlan.canStart(
            expectedSourceID: sourceID, availableSourceID: nil
        ))
        #expect(!DownloadControlAvailabilityPlan.canStart(
            expectedSourceID: sourceID, availableSourceID: UUID()
        ))
    }

    @Test func anExistingDownloadKeepsItsControlWithoutAStartSource() {
        #expect(DownloadControlAvailabilityPlan.showsControl(
            hasExistingDownload: true, canStart: false
        ))
        #expect(!DownloadControlAvailabilityPlan.showsControl(
            hasExistingDownload: false, canStart: false
        ))
        #expect(DownloadControlAvailabilityPlan.showsControl(
            hasExistingDownload: false, canStart: true
        ))
    }
}

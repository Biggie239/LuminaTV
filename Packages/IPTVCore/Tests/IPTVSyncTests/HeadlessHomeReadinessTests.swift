import Foundation
import Testing
@testable import IPTVSync

/// B-877 §3.3: Wer meldet die Bereitschaft eines Quellenwechsels, wenn der Start ausgeblendet ist.
@Suite struct HeadlessHomeReadinessTests {
    private let target = UUID()
    private let previous = UUID()

    private func report(_ phase: SourceSwitchState.Phase, homeVisible: Bool) -> UUID? {
        HeadlessHomeReadiness.sourceIDToReport(
            phase: phase, targetID: target, previousID: previous, homeVisible: homeVisible
        )
    }

    @Test func visibleHomeReportsItself() {
        for phase in [SourceSwitchState.Phase.preparing(.categories), .preparing(.home), .restoringPrevious] {
            #expect(report(phase, homeVisible: true) == nil)
        }
    }

    @Test func preparationReportsTheTargetWithoutHome() {
        #expect(report(.preparing(.categories), homeVisible: false) == target)
        #expect(report(.preparing(.home), homeVisible: false) == target)
        #expect(report(.preparing(.images), homeVisible: false) == target)
    }

    @Test func restoringReportsThePreviousSourceWithoutHome() {
        #expect(report(.restoringPrevious, homeVisible: false) == previous)
    }

    @Test func otherPhasesReportNothing() {
        for phase in [SourceSwitchState.Phase.idle, .ready, .failed] {
            #expect(report(phase, homeVisible: false) == nil)
        }
    }

    @Test func missingIDsReportNothing() {
        #expect(HeadlessHomeReadiness.sourceIDToReport(
            phase: .preparing(.home), targetID: nil, previousID: previous, homeVisible: false
        ) == nil)
        #expect(HeadlessHomeReadiness.sourceIDToReport(
            phase: .restoringPrevious, targetID: target, previousID: nil, homeVisible: false
        ) == nil)
    }
}

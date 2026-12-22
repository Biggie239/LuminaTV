import Foundation
import Testing
@testable import IPTVSync

@Suite struct SourceSwitchStateTests {
    private let oldSourceID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    private let newSourceID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!

    @Test func keepsCommittedSourceUntilEveryStageIsComplete() throws {
        var state = SourceSwitchState()

        state.begin(from: oldSourceID, to: newSourceID)
        #expect(state.effectiveSourceID == newSourceID)
        #expect(state.committedSourceID == oldSourceID)
        #expect(state.phase == .preparing(.categories))

        #expect(try state.complete(.categories) == false)
        #expect(state.phase == .preparing(.home))
        #expect(state.committedSourceID == oldSourceID)

        #expect(try state.complete(.home) == false)
        #expect(state.phase == .preparing(.images))
        #expect(state.committedSourceID == oldSourceID)

        #expect(try state.complete(.images) == true)
        #expect(state.phase == .ready)
        #expect(state.committedSourceID == newSourceID)
    }

    @Test func hardFailureReturnsPresentationToPreviousSource() {
        var state = SourceSwitchState()
        state.begin(from: oldSourceID, to: newSourceID)

        #expect(state.fail(previousExists: true) == nil)

        #expect(state.phase == .failed)
        #expect(state.effectiveSourceID == oldSourceID)
        #expect(state.committedSourceID == oldSourceID)
    }

    @Test func retryStartsAgainAtCategoriesWithoutCommittingTarget() throws {
        var state = SourceSwitchState()
        state.begin(from: oldSourceID, to: newSourceID)
        _ = try state.complete(.categories)
        _ = state.fail(previousExists: true)

        state.retry()

        #expect(state.phase == .preparing(.categories))
        #expect(state.effectiveSourceID == newSourceID)
        #expect(state.committedSourceID == oldSourceID)
    }

    @Test func restoreKeepsOverlayOnPreviousSourceUntilReset() {
        var state = SourceSwitchState()
        state.begin(from: oldSourceID, to: newSourceID)
        _ = state.fail(previousExists: true)

        let didRestore = state.beginRestore()

        #expect(didRestore)
        #expect(state.phase == .restoringPrevious)
        #expect(state.effectiveSourceID == oldSourceID)
        #expect(state.committedSourceID == oldSourceID)
        #expect(state.targetWasCommitted == false)

        state.reset(committedSourceID: oldSourceID)
        #expect(state.phase == .idle)
        #expect(state.effectiveSourceID == oldSourceID)
    }

    @Test func restoreIsRefusedWithoutPreviousSource() {
        var state = SourceSwitchState()
        state.begin(from: nil, to: newSourceID)
        _ = state.fail(previousExists: false)

        let didRestore = state.beginRestore()
        #expect(didRestore == false)
        #expect(state.phase == .failed)
    }

    @Test func restoreIsRefusedWhileStillPreparing() {
        var state = SourceSwitchState()
        state.begin(from: oldSourceID, to: newSourceID)

        let didRestore = state.beginRestore()
        #expect(didRestore == false)
        #expect(state.phase == .preparing(.categories))
    }

    /// Nur der Wechselstart reißt den Home-Stack ab. Wiederholung und Rückweg tun es NICHT:
    /// Von dort bis hierher stand das Overlay ununterbrochen, es kann nichts gepusht worden sein
    /// — und auf dem Rückweg würde der Abriss den laufenden Wiederaufbau unter dem
    /// 4-Sekunden-Sicherheitsnetz verwerfen.
    @Test func onlySwitchStartAdvancesRevealGeneration() {
        var state = SourceSwitchState()
        #expect(state.homeRevealGeneration == 0)

        state.begin(from: oldSourceID, to: newSourceID)
        #expect(state.homeRevealGeneration == 1)

        _ = state.fail(previousExists: true)
        state.retry()
        #expect(state.phase == .preparing(.categories))
        #expect(state.homeRevealGeneration == 1)

        _ = state.fail(previousExists: true)
        let didRestore = state.beginRestore()
        #expect(didRestore)
        #expect(state.phase == .restoringPrevious)
        #expect(state.homeRevealGeneration == 1)
    }

    /// **Der Verlust der LETZTEN Quelle raeumt die Inhalts-Tabs ebenfalls ab.**
    ///
    /// Dieser Weg ist der unangenehmste: Danach gibt es gar keine Quelle mehr. Ohne den Abriss
    /// bliebe eine offene Detailseite in Filme, Serien oder Live sichtbar und bedienbar, mit
    /// einer leeren App dahinter. `reset` allein bewegt die Generation NICHT — deshalb steht
    /// dieser Test hier und nicht nur im Vertrauen auf die Aufrufstelle.
    @Test func losingTheLastSourceAdvancesRevealGeneration() {
        var state = SourceSwitchState()
        state.begin(from: oldSourceID, to: newSourceID)
        let nachWechsel = state.homeRevealGeneration

        state.revealHomeRoot()
        state.reset(committedSourceID: nil)

        #expect(state.homeRevealGeneration == nachWechsel + 1)
        #expect(state.phase == .idle)
    }

    /// `reset` fuer sich raeumt NICHT ab. Die Zusicherung haelt fest, dass der Abriss eine
    /// eigene Aussage ist und nicht als Nebenwirkung des Zuruecksetzens mitkommt — sonst
    /// koennte der Test darueber gruen bleiben, ohne etwas zu belegen.
    @Test func resetAloneDoesNotAdvanceRevealGeneration() {
        var state = SourceSwitchState()
        state.begin(from: oldSourceID, to: newSourceID)
        let nachWechsel = state.homeRevealGeneration

        state.reset(committedSourceID: nil)

        #expect(state.homeRevealGeneration == nachWechsel)
    }

    /// Ein Wechsel auf die bereits aktive Quelle ist kein Wechsel — er darf den Stack nicht abräumen.
    @Test func refusedBeginDoesNotAdvanceRevealGeneration() {
        var state = SourceSwitchState()

        state.begin(from: newSourceID, to: newSourceID)

        #expect(state.phase == .idle)
        #expect(state.homeRevealGeneration == 0)
    }

    /// Der Import-Abschluss mit Quellwechsel läuft an der Vorbereitung vorbei und braucht
    /// deshalb seinen eigenen Weg zur Home-Wurzel.
    @Test func importCommitRevealsHomeRoot() {
        var state = SourceSwitchState()

        state.revealHomeRoot()

        #expect(state.homeRevealGeneration == 1)
        #expect(state.phase == .idle)
    }

    @Test func restoreIsReachedOnlyThroughFailed() {
        var state = SourceSwitchState()
        state.begin(from: oldSourceID, to: newSourceID)
        #expect(state.phase == .preparing(.categories))
        let refusedWhilePreparing = state.beginRestore()
        #expect(refusedWhilePreparing == false)

        _ = state.fail(previousExists: true)
        #expect(state.phase == .failed)

        let didRestore = state.beginRestore()
        #expect(didRestore)
        #expect(state.phase == .restoringPrevious)
    }

    @Test func restoreIsNotOverwrittenByLateFailuresOrRetries() {
        var state = SourceSwitchState()
        state.begin(from: oldSourceID, to: newSourceID)
        _ = state.fail(previousExists: true)
        let didRestore = state.beginRestore()
        #expect(didRestore)

        #expect(state.fail(previousExists: true) == nil)
        #expect(state.phase == .restoringPrevious)

        state.retry()
        #expect(state.phase == .restoringPrevious)

        state.restartHomePreparation()
        #expect(state.phase == .restoringPrevious)
    }

    @Test func rejectsOutOfOrderCompletion() {
        var state = SourceSwitchState()
        state.begin(from: oldSourceID, to: newSourceID)

        #expect(throws: SourceSwitchState.Error.outOfOrder) {
            try state.complete(.home)
        }
        #expect(state.phase == .preparing(.categories))
    }

    @Test func duplicateTargetDoesNotStartASecondSwitch() {
        var state = SourceSwitchState()
        state.begin(from: oldSourceID, to: oldSourceID)

        #expect(state.phase == .idle)
        #expect(state.effectiveSourceID == oldSourceID)
        #expect(state.committedSourceID == oldSourceID)
    }

    @Test func failureAfterCommitHandsBackThePreviousIDAndConsumesTheNote() throws {
        var state = SourceSwitchState()
        state.begin(from: oldSourceID, to: newSourceID)

        #expect(state.targetWasCommitted == false)
        _ = try state.complete(.categories)
        _ = try state.complete(.home)
        _ = try state.complete(.images)
        #expect(state.targetWasCommitted)

        #expect(state.fail(previousExists: true) == oldSourceID.uuidString)
        #expect(state.phase == .failed)
        // Genau einmal zurücknehmen: Ein zweiter Fehlschlag darf nichts mehr überschreiben.
        #expect(state.targetWasCommitted == false)

        state.reset(committedSourceID: oldSourceID)
        #expect(state.targetWasCommitted == false)
    }

    @Test func retryAfterAPostCommitFailureDoesNotResurrectTheNote() throws {
        var state = SourceSwitchState()
        state.begin(from: oldSourceID, to: newSourceID)
        _ = try state.complete(.categories)
        _ = try state.complete(.home)
        _ = try state.complete(.images)
        _ = state.fail(previousExists: true)

        state.retry()

        #expect(state.phase == .preparing(.categories))
        #expect(state.targetWasCommitted == false)
    }

    @Test func repeatedWindowChangesDuringReadyKeepTheCommitNote() throws {
        var state = SourceSwitchState()
        state.begin(from: oldSourceID, to: newSourceID)
        _ = try state.complete(.categories)
        _ = try state.complete(.home)
        _ = try state.complete(.images)

        state.restartHomePreparation()
        state.restartHomePreparation()

        #expect(state.phase == .preparing(.home))
        #expect(state.targetWasCommitted)
        #expect(state.fail(previousExists: true) == oldSourceID.uuidString)
    }

    @Test func catalogChangeRestartsFromCategoriesAndKeepsTheCommitNote() throws {
        var state = SourceSwitchState()
        state.begin(from: oldSourceID, to: newSourceID)
        _ = try state.complete(.categories)
        _ = try state.complete(.home)
        _ = try state.complete(.images)
        state.restartHomePreparation()

        state.restartPreparation()

        #expect(state.phase == .preparing(.categories))
        #expect(state.previousSourceID == oldSourceID)
        #expect(state.targetSourceID == newSourceID)
        #expect(state.targetWasCommitted)
    }

    @Test func catalogRestartIsIgnoredWithoutARunningSwitch() {
        var state = SourceSwitchState()

        state.restartPreparation()

        #expect(state.phase == .idle)
    }

    @Test func windowChangeRestartsHomePreparationFromImagesWithoutCommit() throws {
        var state = SourceSwitchState()
        state.begin(from: oldSourceID, to: newSourceID)
        _ = try state.complete(.categories)
        _ = try state.complete(.home)
        #expect(state.phase == .preparing(.images))

        state.restartHomePreparation()

        #expect(state.phase == .preparing(.home))
        #expect(state.targetWasCommitted == false)
        #expect(state.committedSourceID == oldSourceID)
    }

    @Test func newParticipantDuringReadyRestartsHomeAndKeepsTheCommit() throws {
        var state = SourceSwitchState()
        state.begin(from: oldSourceID, to: newSourceID)
        _ = try state.complete(.categories)
        _ = try state.complete(.home)
        _ = try state.complete(.images)
        #expect(state.phase == .ready)
        #expect(state.targetWasCommitted)

        state.restartHomePreparation()

        #expect(state.phase == .preparing(.home))
        #expect(state.targetWasCommitted)
        #expect(state.effectiveSourceID == newSourceID)
    }
}

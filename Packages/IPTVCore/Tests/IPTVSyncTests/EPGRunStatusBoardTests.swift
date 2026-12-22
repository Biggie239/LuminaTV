import Foundation
import Testing
@testable import IPTVSync

/// B-905 PR 5b, K6/K-22/K-23 (Plan §23.11): Besitzerkennung und erlaubte Phasenübergänge des Statusbretts.
@Suite struct EPGRunStatusBoardTests {
    private let target = EPGRefreshTarget.external(entryID: UUID())
    private let runA = UUID()
    private let runB = UUID()

    private func board(_ changes: EPGRunStatusBoard.Change...) -> EPGRunStatusBoard {
        var board = EPGRunStatusBoard()
        for change in changes { board.apply(change) }
        return board
    }

    @Test func aRunWalksWaitingRunningFinished() {
        var board = EPGRunStatusBoard()
        let applied1 = board.apply(.begin(target, runID: runA))
        #expect(applied1)
        #expect(board.statuses[target]?.phase == .waiting)
        let applied2 = board.apply(.start(target, runID: runA))
        #expect(applied2)
        let applied3 = board.apply(.progress(target, runID: runA, count: 5))
        #expect(applied3)
        #expect(board.statuses[target]?.phase == .running(count: 5))
        let applied4 = board.apply(.finish(target, runID: runA, .updated(count: 9, truncated: true)))
        #expect(applied4)
        #expect(board.statuses[target]?.phase == .finished(.updated(count: 9, truncated: true)))
    }

    @Test func aLateProgressAfterTheSameRunFinishedChangesNothing() {
        var board = self.board(
            .begin(target, runID: runA), .start(target, runID: runA), .finish(target, runID: runA, .nothingToWrite)
        )
        let before = board
        let applied5 = board.apply(.progress(target, runID: runA, count: 99))
        #expect(!applied5)
        #expect(board == before)
    }

    @Test func aLateProgressOfAnOldRunNeverChangesTheStatusOfANewerRun() {
        var board = self.board(
            .begin(target, runID: runA), .start(target, runID: runA), .finish(target, runID: runA, .superseded),
            .begin(target, runID: runB), .start(target, runID: runB)
        )
        let applied6 = board.apply(.progress(target, runID: runA, count: 50))
        #expect(!applied6)
        #expect(board.statuses[target]?.runID == runB)
        #expect(board.statuses[target]?.phase == .running(count: 0))
    }

    @Test func progressNeverGoesBackwards() {
        var board = self.board(.begin(target, runID: runA), .start(target, runID: runA), .progress(target, runID: runA, count: 10))
        let applied7 = board.apply(.progress(target, runID: runA, count: 4))
        #expect(!applied7)
        #expect(board.statuses[target]?.phase == .running(count: 10))
    }

    @Test func anOldRunResultNeverOverwritesANewerRunStatus() {
        var board = self.board(
            .begin(target, runID: runA), .start(target, runID: runA), .finish(target, runID: runA, .superseded),
            .begin(target, runID: runB), .start(target, runID: runB)
        )
        let applied8 = board.apply(.finish(target, runID: runA, .failed(.download)))
        #expect(!applied8)
        #expect(board.statuses[target]?.runID == runB)
        #expect(board.statuses[target]?.phase == .running(count: 0))
    }

    @Test func aFinishedRunCannotBeFinishedAgain() {
        var board = self.board(.begin(target, runID: runA), .finish(target, runID: runA, .nothingToWrite))
        let applied9 = board.apply(.finish(target, runID: runA, .failed(.write)))
        #expect(!applied9)
        #expect(board.statuses[target]?.phase == .finished(.nothingToWrite))
    }

    @Test func anOldCancelAfterARestartChangesNothing() {
        var board = self.board(.begin(target, runID: runA), .cancel(target, runID: runA), .begin(target, runID: runB))
        let applied10 = board.apply(.cancel(target, runID: runA))
        #expect(!applied10)
        #expect(board.statuses[target]?.runID == runB, "der Abbruch des alten Laufs trifft den neuen nicht")
    }

    @Test func aCancelRemovesTheEntryAndSetsNoError() {
        var board = self.board(.begin(target, runID: runA), .start(target, runID: runA))
        let applied11 = board.apply(.cancel(target, runID: runA))
        #expect(applied11)
        #expect(board.statuses[target] == nil)
    }

    @Test func aCancelAfterFinishKeepsTheResult() {
        var board = self.board(.begin(target, runID: runA), .finish(target, runID: runA, .updated(count: 1, truncated: false)))
        let applied12 = board.apply(.cancel(target, runID: runA))
        #expect(!applied12)
        #expect(board.statuses[target]?.phase == .finished(.updated(count: 1, truncated: false)))
    }

    @Test func aSecondRunCannotBeginWhileTheFirstIsNotFinished() {
        var board = self.board(.begin(target, runID: runA))
        let applied13 = board.apply(.begin(target, runID: runB))
        #expect(!applied13)
        #expect(board.statuses[target]?.runID == runA)
    }

    @Test func aDeletionKeepsAnyLateReturnFromRecreatingTheStatus() {
        var board = self.board(.begin(target, runID: runA), .start(target, runID: runA))
        let applied14 = board.apply(.removeTarget(target))
        #expect(applied14)
        let applied15 = board.apply(.progress(target, runID: runA, count: 3))
        #expect(!applied15)
        let applied16 = board.apply(.finish(target, runID: runA, .updated(count: 3, truncated: false)))
        #expect(!applied16)
        let applied17 = board.apply(.start(target, runID: runA))
        #expect(!applied17)
        #expect(board.statuses.isEmpty, "nur `begin` legt einen Eintrag an")
    }

    @Test func aStartOnlyFollowsWaiting() {
        var board = self.board(.begin(target, runID: runA), .start(target, runID: runA))
        let applied18 = board.apply(.start(target, runID: runA))
        #expect(!applied18)
        let applied19 = board.apply(.start(target, runID: runB))
        #expect(!applied19)
    }
}

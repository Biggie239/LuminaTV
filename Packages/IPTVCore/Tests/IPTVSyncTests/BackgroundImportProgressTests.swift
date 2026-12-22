import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-894: Fortschritt und Schranke für den Hintergrund-Import.
@Suite struct BackgroundImportProgressTests {
    @Test func xtreamCountsFourStepsAndNamesTheRunningStage() {
        var progress = BackgroundImportProgress(sourceKind: .xtream)
        #expect(progress.totalSteps == 4)
        progress.apply(.stageStarted(.channels))
        progress.apply(.stageCompleted(.channels, count: 120))
        progress.apply(.stageStarted(.vod))
        #expect(progress.stepNumber == 2)
        #expect(progress.currentStage == .vod)
        #expect(progress.completedUnits == 25)
    }

    @Test func m3uCountsTwoSteps() {
        var progress = BackgroundImportProgress(sourceKind: .m3uURL)
        #expect(progress.totalSteps == 2)
        progress.apply(.stageStarted(.channels))
        #expect(progress.stepNumber == 1)
        progress.apply(.stageCompleted(.channels, count: 10))
        progress.apply(.stageStarted(.epg))
        #expect(progress.stepNumber == 2)
        #expect(progress.completedUnits == 50)
    }

    @Test func skippedStageCountsAsDone() {
        var progress = BackgroundImportProgress(sourceKind: .m3uURL)
        progress.apply(.stageCompleted(.channels, count: 10))
        progress.apply(.stageSkipped(.epg))
        #expect(progress.completedUnits == progress.totalUnits)
    }

    @Test func intermediateCountsDoNotMoveTheProgress() {
        var progress = BackgroundImportProgress(sourceKind: .xtream)
        progress.apply(.stageStarted(.epg))
        progress.apply(.stageProgress(.epg, count: 2000))
        progress.apply(.stageProgress(.epg, count: 4000))
        #expect(progress.completedUnits == 0)
        #expect(progress.stepNumber == 1)
    }

    @Test func duplicateCompletionsNeverExceedTheTotal() {
        var progress = BackgroundImportProgress(sourceKind: .m3uURL)
        for _ in 0..<5 { progress.apply(.stageCompleted(.channels, count: 1)) }
        #expect(progress.completedSteps == 2)
        #expect(progress.stepNumber == 2)
        #expect(progress.completedUnits == progress.totalUnits)
    }

    @Test func queueSpreadsUnitsOverAllSources() {
        var progress = BackgroundImportProgress(sourceKind: .xtream, sourceIndex: 1, sourceCount: 3)
        #expect(progress.isQueue)
        #expect(progress.totalUnits == 300)
        progress.apply(.stageCompleted(.channels, count: 1))
        progress.apply(.stageCompleted(.vod, count: 1))
        progress.apply(.stageCompleted(.series, count: 1))
        progress.apply(.stageCompleted(.epg, count: 1))
        #expect(progress.completedUnits == 100)
        progress.advance(to: .m3uURL, sourceIndex: 2, sourceCount: 3)
        #expect(progress.sourceIndex == 2)
        #expect(progress.totalSteps == 2)
        #expect(progress.stepNumber == 1)
        #expect(progress.completedUnits == 100)
        progress.apply(.stageCompleted(.channels, count: 1))
        #expect(progress.completedUnits == 150)
    }

    /// B-616: Eine während der Warteschlange gelöschte Quelle verkleinert die Gesamtzahl. Der
    /// Fortschritt darf dabei nicht rückwärts laufen.
    @Test func shrinkingQueueNeverLowersTheProgress() {
        var progress = BackgroundImportProgress(sourceKind: .xtream, sourceIndex: 2, sourceCount: 3)
        progress.apply(.stageCompleted(.channels, count: 1))
        progress.apply(.stageCompleted(.vod, count: 1))
        let vorher = progress.completedUnits
        #expect(vorher == 150)
        // Quelle 2 wurde gelöscht; die Warteschlange zählt jetzt 2, die nächste ist Nummer 2.
        progress.advance(to: .xtream, sourceIndex: 2, sourceCount: 2)
        #expect(progress.completedUnits >= vorher)
        #expect(progress.completedUnits <= progress.totalUnits)
    }

    @Test func singleImportIsNoQueue() {
        let progress = BackgroundImportProgress(sourceKind: .xtream)
        #expect(!progress.isQueue)
        #expect(progress.totalUnits == 100)
    }

    @Test func startKindFollowsTheDeviceLocalStamp() {
        #expect(BackgroundImportStartKind(lastRefreshed: nil) == .firstImport)
        #expect(BackgroundImportStartKind(lastRefreshed: Date(timeIntervalSince1970: 1)) == .refresh)
    }

    /// B-744-Invariante 4 bleibt ohne Träger erhalten; nur ein aktiver Träger öffnet die Schranke.
    @Test func gateOpensOnlyInForegroundOrWithCarrier() {
        #expect(StagedPlaylistGate.mayProcess(inForeground: true, carrierActive: false))
        #expect(StagedPlaylistGate.mayProcess(inForeground: false, carrierActive: true))
        #expect(StagedPlaylistGate.mayProcess(inForeground: true, carrierActive: true))
        #expect(!StagedPlaylistGate.mayProcess(inForeground: false, carrierActive: false))
    }
}

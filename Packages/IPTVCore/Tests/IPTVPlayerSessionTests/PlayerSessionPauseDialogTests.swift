import Foundation
import SwiftData
import Testing
import IPTVDownloads
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// B-859 Teil 1: Der Player fragt vor dem Start, wenn ein eigener Download desselben Kontos läuft
/// und die Grenze 1 gilt. „Abbrechen" lädt nichts, „Abspielen" pausiert und lädt sofort.
@MainActor
@Suite("PlayerSessionModel – Rückfrage „Download pausieren“")
struct PlayerSessionPauseDialogTests {
    private func harness(
        kind: ChannelKind = .vod
    ) throws -> (harness: SessionHarness, source: SourceSnapshot) {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: kind, sourceID: source.id), source: source
        )
        try seedSessionSource(source, in: harness.container)
        return (harness, source)
    }

    private func runningDownload(
        percent: Int = 64, resumable: Bool = false, limit: ConnectionLimit = .single(account: "konto")
    ) -> PlaybackStartAssessment {
        PlaybackStartAssessment(
            limit: limit, ownHoldCount: 0,
            transfer: .init(percent: percent, resumable: resumable)
        )
    }

    @Test func theQuestionAppearsOnlyWithAnOwnRunningTransferOnASingleLimitAccount() async throws {
        let (harness, _) = try harness()
        await harness.sourceHolder.setAssessment(runningDownload())

        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Die Rückfrage steht") { harness.model.pauseDownloadRequest != nil }

        #expect(harness.model.pauseDownloadRequest?.percent == 64)
        #expect(harness.model.pauseDownloadRequest?.resumable == false)
        // Solange gefragt wird, ist nichts pausiert und nichts geladen.
        #expect(await harness.sourceHolder.beginCalls.isEmpty)
        #expect(harness.factory.engines.isEmpty)

        harness.model.answerPauseDownloadRequest(confirmed: false)
        await run.value
    }

    @Test(arguments: [ConnectionLimit.multiple, ConnectionLimit.unknown])
    func otherLimitsPlayWithoutAQuestion(limit: ConnectionLimit) async throws {
        let (harness, _) = try harness()
        await harness.sourceHolder.setAssessment(runningDownload(limit: limit))

        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }

        #expect(harness.model.pauseDownloadRequest == nil)
        harness.factory.engines[0].finishStateStream()
        await run.value
    }

    @Test func noTransferMeansNoQuestion() async throws {
        let (harness, _) = try harness()
        await harness.sourceHolder.setAssessment(PlaybackStartAssessment(
            limit: .single(account: "konto"), ownHoldCount: 0, transfer: nil
        ))

        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }

        #expect(harness.model.pauseDownloadRequest == nil)
        harness.factory.engines[0].finishStateStream()
        await run.value
    }

    @Test func cancellingLoadsNothingAndClosesThePlayer() async throws {
        let (harness, _) = try harness()
        await harness.sourceHolder.setAssessment(runningDownload())
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Die Rückfrage steht") { harness.model.pauseDownloadRequest != nil }

        harness.model.answerPauseDownloadRequest(confirmed: false)
        await run.value

        #expect(harness.model.pauseDownloadRequest == nil)
        #expect(harness.factory.engines.isEmpty, "Abbrechen heißt: nicht abspielen.")
        #expect(await harness.sourceHolder.beginCalls.isEmpty, "Und nichts wird pausiert.")
        #expect(harness.callbacks.count == 1, "Der Player schließt sich.")
    }

    @Test func confirmingPausesFirstAndThenLoadsImmediately() async throws {
        let (harness, source) = try harness()
        await harness.sourceHolder.setAssessment(runningDownload(resumable: true))
        let factory = harness.factory
        await harness.sourceHolder.setLoadCounter { await MainActor.run { factory.makeCalls.count } }
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Die Rückfrage steht") { harness.model.pauseDownloadRequest != nil }
        #expect(harness.model.pauseDownloadRequest?.resumable == true)

        harness.model.answerPauseDownloadRequest(confirmed: true)
        await sessionWaitUntil("Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }

        #expect(await harness.sourceHolder.beginCalls == [source.id])
        #expect(await harness.sourceHolder.engineLoadsAtBegin == [0], "Erst pausieren, dann laden.")
        #expect(harness.callbacks.count == 0)
        harness.factory.engines[0].finishStateStream()
        await run.value
        #expect(await harness.sourceHolder.endCalls == [source.id])
    }

    @Test func aRebuildKeepsTheAdoptedHoldAndAsksNothing() async throws {
        let (harness, source) = try harness(kind: .live)
        let first = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Erste Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let askedBefore = await harness.sourceHolder.assessCalls

        // Zappen mit Neuaufbau: Jetzt läuft (scheinbar) ein Transfer, aber die Sperre gehört schon uns.
        await harness.sourceHolder.setAssessment(runningDownload())
        let second = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Zweite Engine wird gebaut") {
            harness.factory.engines.count == 2 && harness.model.engine != nil
        }

        #expect(harness.model.pauseDownloadRequest == nil)
        #expect(await harness.sourceHolder.assessCalls == askedBefore, "Es wird gar nicht erst gefragt.")
        #expect(await harness.sourceHolder.beginCalls == [source.id])
        harness.factory.engines[1].finishStateStream()
        await first.value
        await second.value
    }

    @Test func leavingWhileAskingReleasesTheWaitingAttempt() async throws {
        let (harness, _) = try harness()
        await harness.sourceHolder.setAssessment(runningDownload())
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Die Rückfrage steht") { harness.model.pauseDownloadRequest != nil }

        harness.model.handleDisappear(isPiPActive: false)
        await run.value

        #expect(harness.model.pauseDownloadRequest == nil)
        #expect(harness.factory.engines.isEmpty)
        #expect(await harness.sourceHolder.beginCalls.isEmpty)
    }
}

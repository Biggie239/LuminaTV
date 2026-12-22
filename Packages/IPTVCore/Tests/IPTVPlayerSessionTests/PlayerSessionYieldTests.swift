import Foundation
import SwiftData
import Testing
import IPTVDownloads
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

// B-860 PR 3b: Die Bitte um Vorfahrt im lokalen Netz rund um den Hinweis vor dem Start.
//
// Namensliste (jede Zeile ein Test dieser Suite):
//   aGrantedYieldStartsWithoutTheForeignHint
//   aRefusedOrUnreachableYieldFallsBackToTheForeignHint
//   confirmingTheForeignPlaybackHintRequestsAYieldBeforeLoading
//   aForeignPlaybackNeverRequestsAYieldBeforeTheAnswer
//
// Harness und Muster stammen aus `PlayerSessionForeignStartDialogTests` (B-860 PR 3a).
@MainActor
@Suite("PlayerSessionModel – Bitte um Vorfahrt im lokalen Netz")
struct PlayerSessionYieldTests {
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

    private func foreign(
        _ kind: ForeignOccupantKind = .playback,
        name: String = "iPad",
        limit: ConnectionLimit = .single(account: "konto")
    ) -> PlaybackStartAssessment {
        PlaybackStartAssessment(
            limit: limit, ownHoldCount: 0, transfer: nil,
            foreign: .init(kind: kind, deviceName: name)
        )
    }

    @Test func aGrantedYieldStartsWithoutTheForeignHint() async throws {
        let (harness, source) = try harness()
        await harness.sourceHolder.setAssessment(foreign(.download, name: "iPad"))
        await harness.sourceHolder.setYieldOutcome(.granted)
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        // Das andere Gerät hat zugesagt: Es gab nie einen Hinweis, und die Sperre wurde normal gebucht.
        #expect(harness.model.foreignStartRequest == nil)
        #expect(await harness.sourceHolder.yieldCalls == [source.id])
        #expect(await harness.sourceHolder.beginCalls == [source.id])
        #expect(harness.callbacks.count == 0)
        harness.factory.engines[0].finishStateStream()
        await run.value
    }

    @Test func aRefusedOrUnreachableYieldFallsBackToTheForeignHint() async throws {
        for outcome in [PlaybackYieldOutcome.refused, .unreachable] {
            let (harness, source) = try harness()
            await harness.sourceHolder.setAssessment(foreign(.download, name: "iPad"))
            await harness.sourceHolder.setYieldOutcome(outcome)
            let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
            await sessionWaitUntil("Der Hinweis steht") { harness.model.foreignStartRequest != nil }
            #expect(harness.factory.makeCalls.count == 0)
            #expect(await harness.sourceHolder.yieldCalls == [source.id], "Genau eine Bitte, vor dem Hinweis.")

            let id = try #require(harness.model.foreignStartRequest?.id)
            harness.model.answerForeignStartRequest(id: id, confirmed: false)
            await run.value
            #expect(await harness.sourceHolder.beginCalls.isEmpty)
        }
    }

    @Test func confirmingTheForeignPlaybackHintRequestsAYieldBeforeLoading() async throws {
        let (harness, source) = try harness()
        await harness.sourceHolder.setAssessment(foreign(.playback, name: "iPad"))
        await harness.sourceHolder.setYieldOutcome(.refused)
        let factory = harness.factory
        await harness.sourceHolder.setLoadCounter { await MainActor.run { factory.makeCalls.count } }
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Der Hinweis steht") { harness.model.foreignStartRequest != nil }
        #expect(await harness.sourceHolder.yieldCalls.isEmpty, "Erst die Nutzerin, dann die Bitte.")

        let id = try #require(harness.model.foreignStartRequest?.id)
        harness.model.answerForeignStartRequest(id: id, confirmed: true)
        await sessionWaitUntil("Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        // Die Bitte kam vor dem Laden, und ihr Ergebnis (hier: abgelehnt) hält den Start nicht auf.
        #expect(await harness.sourceHolder.yieldCalls == [source.id])
        #expect(await harness.sourceHolder.engineLoadsAtYield == [0])
        #expect(await harness.sourceHolder.beginCalls == [source.id])
        harness.factory.engines[0].finishStateStream()
        await run.value
    }

    @Test func aForeignPlaybackNeverRequestsAYieldBeforeTheAnswer() async throws {
        let (harness, _) = try harness()
        await harness.sourceHolder.setAssessment(foreign(.playback))
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Der Hinweis steht") { harness.model.foreignStartRequest != nil }
        let id = try #require(harness.model.foreignStartRequest?.id)
        harness.model.answerForeignStartRequest(id: id, confirmed: false)
        await run.value
        // „Abbrechen“ bittet niemanden um Vorfahrt.
        #expect(await harness.sourceHolder.yieldCalls.isEmpty)
    }
}

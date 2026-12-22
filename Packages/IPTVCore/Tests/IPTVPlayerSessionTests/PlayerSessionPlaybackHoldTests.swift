import Foundation
import SwiftData
import Testing
import IPTVDownloads
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// B-859 PR 2: Der Player sperrt seine Quelle gegen eigene Downloads, solange er sie über das Netz
/// spielt. Geprüft wird die Reihenfolge (vor dem Laden), die Freigabe und der Verzicht bei
/// Offline-Wiedergabe.
@MainActor
@Suite("PlayerSessionModel – Wiedergabe-Sperre der Quelle")
struct PlayerSessionPlaybackHoldTests {
    @Test("B-859: die Sperre steht vor dem Laden der Engine und endet mit dem Versuch")
    func holdIsAcquiredBeforeEngineLoadAndReleasedAtAttemptEnd() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id), source: source
        )
        try seedSessionSource(source, in: harness.container)
        let factory = harness.factory
        await harness.sourceHolder.setLoadCounter { await MainActor.run { factory.makeCalls.count } }

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        #expect(await harness.sourceHolder.beginCalls == [source.id])
        #expect(await harness.sourceHolder.engineLoadsAtBegin == [0])
        #expect(await harness.sourceHolder.endCalls.isEmpty)

        harness.factory.engines[0].finishStateStream()
        await run.value

        #expect(await harness.sourceHolder.endCalls == [source.id])
        #expect(harness.model.activePlaybackLease == nil)
    }

    @Test("B-859: Offline-Wiedergabe einer Datei sperrt nichts")
    func offlinePlaybackAcquiresNoHold() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id, localDownloadID: UUID()),
            source: source
        )
        try seedSessionSource(source, in: harness.container)
        await harness.leaseProvider.setDefaultOutcome(
            .acquired(URL(string: "file:///tmp/offline.mp4")!)
        )

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        harness.factory.engines[0].finishStateStream()
        await run.value

        #expect(await harness.sourceHolder.beginCalls.isEmpty)
        #expect(await harness.sourceHolder.endCalls.isEmpty)
    }

    @Test("B-859: ohne Quelle gibt es nichts zu sperren")
    func playbackWithoutSourceAcquiresNoHold() async throws {
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, localDownloadID: UUID()), source: nil
        )
        await harness.leaseProvider.setDefaultOutcome(
            .acquired(URL(string: "file:///tmp/offline.mp4")!)
        )
        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        harness.factory.engines[0].finishStateStream()
        await run.value

        #expect(await harness.sourceHolder.beginCalls.isEmpty)
    }

    @Test("B-859: ein Neuaufbau derselben Quelle lässt die Sperre nie los")
    func rebuildOfTheSameSourceKeepsTheHold() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .live, sourceID: source.id), source: source
        )
        try seedSessionSource(source, in: harness.container)

        let first = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Erste Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let firstEngine = try #require(harness.factory.engines.first)

        let second = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Zweite Engine wird gebaut") {
            harness.factory.engines.count == 2 && harness.model.engine != nil
        }
        let secondEngine = try #require(harness.factory.engines.last)
        await first.value
        #expect(firstEngine.teardownCount == 1)

        // Der alte Versuch ist ausgelaufen und hat freigegeben — die Sperre gehört dem neuen.
        #expect(await harness.sourceHolder.beginCalls == [source.id])
        #expect(await harness.sourceHolder.endCalls.isEmpty)

        secondEngine.finishStateStream()
        await second.value
        #expect(await harness.sourceHolder.endCalls == [source.id])
    }

    @Test("B-859: verweigert die Pause, startet die Wiedergabe ohne Sperre und gibt nichts frei")
    func refusedHoldStartsPlaybackWithoutALeak() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id), source: source
        )
        try seedSessionSource(source, in: harness.container)
        await harness.sourceHolder.setGrants(false)

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Engine wird trotzdem gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        #expect(harness.model.activePlaybackLease == nil)
        harness.factory.engines[0].finishStateStream()
        await run.value

        #expect(await harness.sourceHolder.beginCalls == [source.id])
        #expect(await harness.sourceHolder.endCalls.isEmpty, "Ohne Sperre gibt es nichts zurückzugeben.")
    }
}

import Foundation
import SwiftData
import Testing
import IPTVDownloads
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

@MainActor
@Suite("PlayerSessionModel – Lebenszyklus")
struct PlayerSessionLifecycleTests {
    @Test("B-658: ein erfolgreicher Offline-Start gibt den Lease genau einmal frei")
    func leaseIsReleasedOnceAfterSuccessfulPlayback() async throws {
        let source = makeSessionSource()
        let downloadID = UUID()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id, localDownloadID: downloadID),
            source: source
        )
        try seedSessionSource(source, in: harness.container)
        await harness.leaseProvider.setDefaultOutcome(
            .acquired(URL(string: "file:///tmp/test-film.mp4")!)
        )

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Offline-Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let engine = try #require(harness.factory.engines.first)
        #expect(await harness.leaseProvider.acquireCalls == [downloadID])

        engine.emit(.playing)
        engine.finishStateStream()
        await run.value

        #expect(await harness.leaseProvider.releaseCalls == [downloadID])
        #expect(harness.model.activePlaybackLease == nil)
    }

    @Test("B-658: ein Engine-Fehler gibt den Lease genau einmal frei")
    func leaseIsReleasedOnceAfterEngineFailure() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id, localDownloadID: UUID()),
            source: source
        )
        try seedSessionSource(source, in: harness.container)
        let downloadID = try #require(harness.model.item.localDownloadID)
        await harness.leaseProvider.setDefaultOutcome(
            .acquired(URL(string: "file:///tmp/failing-film.mp4")!)
        )

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Fehler-Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let engine = try #require(harness.factory.engines.first)
        engine.emit(.failed(.loadFailed("test")))
        await run.value

        #expect(isFailed(harness.model.phase))
        #expect(await harness.leaseProvider.releaseCalls == [downloadID])
        #expect(engine.teardownCount == 1)
    }

    @Test("B-658: ein verweigerter Lease startet keine Engine")
    func unavailableLeasePreventsEngineCreation() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id, localDownloadID: UUID()),
            source: nil
        )
        let downloadID = try #require(harness.model.item.localDownloadID)
        await harness.leaseProvider.setDefaultOutcome(.unavailable)

        await harness.model.resolveAndLoad(isAutoplayEnabled: false)

        #expect(await harness.leaseProvider.acquireCalls == [downloadID])
        #expect(await harness.leaseProvider.releaseCalls.isEmpty)
        #expect(harness.factory.makeCalls.isEmpty)
        #expect(harness.model.phase.logToken == "failed")
        guard case .failed(.localFileMissing) = harness.model.phase else {
            Issue.record("Ein fehlender Offline-Lease muss als lokale Datei-Lücke enden")
            return
        }
    }

    @Test("B-658: Abbruch beim laufenden Offline-Start gibt den eigenen Lease frei")
    func disappearCancelsPlaybackAndReleasesLease() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id, localDownloadID: UUID()),
            source: source
        )
        try seedSessionSource(source, in: harness.container)
        let downloadID = try #require(harness.model.item.localDownloadID)
        await harness.leaseProvider.setDefaultOutcome(
            .acquired(URL(string: "file:///tmp/cancelled-film.mp4")!)
        )

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Abbruch-Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let engine = try #require(harness.factory.engines.first)

        harness.model.handleDisappear(isPiPActive: false)
        await run.value

        #expect(engine.teardownCount == 1)
        #expect(await harness.leaseProvider.releaseCalls == [downloadID])
    }

    @Test("B-658: überlappende Versuche geben nie den Lease des jeweils anderen Versuchs frei")
    func overlappingAttemptsReleaseTheirOwnLeases() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id, localDownloadID: UUID()),
            source: source
        )
        try seedSessionSource(source, in: harness.container)
        let downloadID = try #require(harness.model.item.localDownloadID)
        await harness.leaseProvider.setDefaultOutcome(
            .acquired(URL(string: "file:///tmp/overlap.mp4")!)
        )

        let first = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Erster Versuch wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let firstEngine = try #require(harness.factory.engines.first)

        harness.model.prepareForNewPlaybackAttempt()
        await sessionWaitUntil("Erster Versuch beendet sich nach dem Fence") {
            firstEngine.teardownCount == 1
        }

        let second = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Zweiter Versuch wird gebaut") {
            harness.factory.engines.count == 2 && harness.model.engine != nil
        }
        let secondEngine = try #require(harness.factory.engines.last)

        secondEngine.finishStateStream()
        await first.value
        await second.value

        #expect(await harness.leaseProvider.acquireCalls == [downloadID, downloadID])
        #expect(await harness.leaseProvider.releaseCalls == [downloadID, downloadID])
        #expect(secondEngine.teardownCount == 0)
    }

    @Test("Auflösungsfehler bleibt typisiert und baut keine Engine")
    func resolverFailureIsTyped() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id),
            source: source
        )
        try seedSessionSource(source, in: harness.container)
        await harness.resolver.setResult(.failure(.network(.notConnectedToInternet)))

        await harness.model.resolveAndLoad(isAutoplayEnabled: false)

        #expect(harness.factory.makeCalls.isEmpty)
        #expect(harness.model.phase.logToken == "failed")
        guard case .failed(.resolve(.network(.notConnectedToInternet))) = harness.model.phase else {
            Issue.record("Der Resolver-Fehler muss bis zur typisierten Session-Phase gelangen")
            return
        }
    }

}

@MainActor
@Suite("PlayerSessionModel – Watchdog und Provider")
struct PlayerSessionWatchdogAndRefusalTests {

    @Test("B-555: ein Live-Start ohne Bild läuft in den Fehler und baut die Engine ab")
    func liveStartupTimeoutFailsAndTearsDown() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .live, sourceID: source.id, containerExtension: "ts"),
            source: source
        )
        try seedSessionSource(source, in: harness.container)

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Live-Engine und Watchdog werden gestartet") {
            harness.factory.engines.count == 1
                && harness.model.engine != nil
                && harness.model.liveStreamStartupTask != nil
        }
        let engine = try #require(harness.factory.engines.first)
        await harness.sleeper.release()
        await run.value

        #expect(harness.model.phase.logToken == "failed")
        guard case .failed(.liveStreamUnavailable) = harness.model.phase else {
            Issue.record("Ein stiller Live-Start muss als nicht erreichbarer Sender enden")
            return
        }
        #expect(engine.teardownCount >= 1)
        #expect(harness.model.timedOutLiveStreamAttempt == harness.model.resolveAttempt)
    }

    @Test("B-555: VOD startet keinen Live-Watchdog")
    func vodDoesNotArmLiveStartupWatchdog() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id),
            source: source
        )
        try seedSessionSource(source, in: harness.container)

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("VOD-Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        #expect(harness.model.liveStreamStartupTask == nil)
        #expect(await harness.sleeper.calls.isEmpty)

        let engine = try #require(harness.factory.engines.first)
        engine.finishStateStream()
        await run.value
        #expect(isFailed(harness.model.phase) == false)
    }

    @Test("B-555: das erste Playing entwaffnet den Live-Watchdog")
    func playingDisarmsLiveStartupWatchdog() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .live, sourceID: source.id, containerExtension: "ts"),
            source: source
        )
        try seedSessionSource(source, in: harness.container)

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Live-Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let engine = try #require(harness.factory.engines.first)
        engine.emit(.playing)
        await sessionWaitUntil("Live-Watchdog wird entwaffnet") {
            harness.model.liveStreamStartupTask == nil
        }
        await harness.sleeper.release()
        engine.finishStateStream()
        await run.value

        #expect(isFailed(harness.model.phase) == false)
        #expect(engine.teardownCount == 0)
    }

    @Test("B-555: ein alter Watchdog-Callback darf einen frischen Ladeversuch nicht fehlschlagen lassen")
    func staleLiveWatchdogCallbackCannotFailFreshAttempt() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .live, sourceID: source.id, containerExtension: "ts"),
            source: source
        )
        try seedSessionSource(source, in: harness.container)
        await harness.sleeper.setIgnoresCancellation(true)

        let first = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Erster Live-Watchdog wird gestartet") {
            harness.factory.engines.count == 1
                && harness.model.engine != nil
                && harness.model.liveStreamStartupTask != nil
        }
        harness.model.prepareForNewPlaybackAttempt()
        await sessionWaitUntil("Alter Live-Lauf ist beendet") {
            first.isCancelled || harness.factory.engines.first?.teardownCount == 1
        }
        await harness.sleeper.release()
        await first.value
        await sessionWaitUntil("Alter Watchdog kehrt aus seinem Gate zurück") {
            await harness.sleeper.resumedCalls.count == 1
        }

        #expect(isFailed(harness.model.phase) == false)
        #expect(harness.model.phase.logToken == "resolving")
    }

    @Test("B-662: eine Provider-Ablehnung verfeinert genau den fehlgeschlagenen Versuch")
    func refusalProbeRefinesFailedAttempt() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id),
            source: source
        )
        try seedSessionSource(source, in: harness.container)
        await harness.refusalProbe.setResult(.providerRefusesTitle)

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("VOD-Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let engine = try #require(harness.factory.engines.first)
        engine.emit(.failed(.loadFailed("provider")))
        await sessionWaitUntil("Provider-Nachfrage verfeinert den Fehler") {
            failureIsProviderRefusal(harness.model.phase)
        }

        #expect(await harness.refusalProbe.calls.count == 1)
        #expect(harness.model.didPlaySinceLastLoad == false)
        await run.value
    }

    @Test("B-662: dieselbe Provider-Nachfrage läuft höchstens einmal je Versuch")
    func refusalProbeRunsOncePerAttempt() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id),
            source: source
        )
        try seedSessionSource(source, in: harness.container)
        await harness.refusalProbe.setResult(.inconclusive)

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("VOD-Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let engine = try #require(harness.factory.engines.first)
        engine.emit(.failed(.loadFailed("provider")))
        await sessionWaitUntil("Erste Provider-Nachfrage") {
            await harness.refusalProbe.calls.count == 1
        }
        harness.model.refineFailureMessageIfProviderRefusesTitle()
        #expect(await harness.refusalProbe.calls.count == 1)
        await run.value
    }

    @Test("B-662: ein Titel nach bereits erreichtem Playing wird nicht nachgefragt")
    func refusalProbeSkipsAttemptsThatPlayed() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id),
            source: source
        )
        try seedSessionSource(source, in: harness.container)
        await harness.refusalProbe.setResult(.providerRefusesTitle)

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("VOD-Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let engine = try #require(harness.factory.engines.first)
        engine.emit(.playing)
        await sessionWaitUntil("Playing wird verbucht") {
            harness.model.didPlaySinceLastLoad
        }
        engine.emit(.failed(.loadFailed("after-play")))
        await run.value

        #expect(await harness.refusalProbe.calls.isEmpty)
        #expect(isFailed(harness.model.phase))
    }

    @Test("B-662: der Abbruch räumt eine noch laufende Provider-Nachfrage weg")
    func refusalProbeIsCancelledOnDisappear() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id),
            source: source
        )
        try seedSessionSource(source, in: harness.container)
        let gate = SessionTestSignal()
        await harness.refusalProbe.setGate(gate)
        await harness.refusalProbe.setResult(.providerRefusesTitle)

        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("VOD-Engine wird gebaut") {
            harness.factory.engines.count == 1 && harness.model.engine != nil
        }
        let engine = try #require(harness.factory.engines.first)
        engine.emit(.failed(.loadFailed("provider")))
        await sessionWaitUntil("Provider-Nachfrage wird gehalten") {
            await harness.refusalProbe.calls.count == 1
        }
        harness.model.handleDisappear(isPiPActive: false)
        await gate.open()
        await run.value

        #expect(await harness.refusalProbe.calls.count == 1)
        #expect(failureIsProviderRefusal(harness.model.phase) == false)
    }
}

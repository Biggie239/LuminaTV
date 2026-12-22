import Foundation
import SwiftData
import Testing
import IPTVDownloads
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// B-876 PR 6: **Ein Abschlussweg** für die Jugendschutz-Sperre. Das Tor ruft nur
/// `terminateForParentalLock()`; die Besitzmarke sorgt dafür, dass Engine, Download-Schutz und
/// Anwesenheit in jedem Besitzzustand genau einmal abgeschlossen werden — gleich, ob `onLocked`
/// oder `onDisappear` zuerst kommt. Die Fallnummern (F1 bis F14) stammen aus dem Plan zu B-876.
@MainActor
@Suite("PlayerSessionModel – Jugendschutz-Sperre")
struct PlayerSessionParentalLockTests {
    private static let downloadURL = URL(string: "file:///tmp/gesperrter-film.mp4")!

    /// Startet den Ladeversuch und wartet, bis die Engine steht.
    fileprivate func startAndAwaitEngine(
        _ harness: SessionHarness
    ) async throws -> (run: Task<Void, Never>, engine: FakePlaybackEngine) {
        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Engine wird gebaut") {
            harness.factory.engines.count >= 1 && harness.model.engine != nil
        }
        return (run, try #require(harness.factory.engines.last))
    }

    // MARK: F1

    @Test("F1: gesperrt vor dem ersten Aufbau ist ein No-op und lässt die Fortsetzregel unberührt")
    func lockBeforeAnyContentIsNoOp() throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id), source: source,
            resumePolicy: .fromStart, appear: false
        )

        harness.model.terminateForParentalLock()

        #expect(harness.callbacks.presenceBeganCount == 0)
        #expect(harness.callbacks.presenceEndedCount == 0)
        #expect(harness.model.engine == nil)
        #expect(harness.pipHolder.releaseCalls == 0)
        #expect(harness.pipHolder.terminateHeldCalls == 0)
        #expect(harness.model.activeResumePolicy == .fromStart)
    }

    // MARK: F2

    @Test("F2: ein nicht übernommener Restore wird genau einmal beendet; danach lädt eine frische Engine")
    func lockEndsUnadoptedRestoreOnceThenLoadsFresh() async throws {
        let source = makeSessionSource()
        let item = sessionItem(
            streamID: "restore-lock", title: "Film – Restore", kind: .vod, sourceID: source.id
        )
        let restoredEngine = FakePlaybackEngine(kind: .vlc, allowsPiP: false, initialState: .playing)
        let releases = SessionLeaseReleaseCounter()
        let lease = DownloadLeaseHandle(downloadID: UUID()) { await releases.note() }
        let presence = SessionDismissCounter()
        // Bewusst ohne `attach`: In F2 hängen noch keine Abhängigkeiten an.
        let model = PlayerSessionModel(
            item: item, source: source, resumePolicy: .automatic,
            resumeSession: .init(engine: restoredEngine, downloadLease: lease),
            context: nil, autoplayQueue: nil, presence: presence.presencePort
        )

        model.terminateForParentalLock()
        await sessionDrain(yields: 50)
        model.terminateForParentalLock()

        #expect(restoredEngine.teardownCount == 1)
        #expect(presence.presenceEndedCount == 1)
        #expect(presence.presenceBeganCount == 0)
        #expect(await releases.count == 1)
        #expect(model.activeResumeSession == nil)
        #expect(model.unadoptedRestore == nil)
        #expect(model.activeResumePolicy == .automatic)

        // Nach der PIN: frischer Ladevorgang mit eigener Engine, die Restore-Engine wird nie geladen.
        let container = try makeSessionContainer()
        try seedSessionSource(source, in: container)
        let factory = FakeEngineFactory()
        model.attach(PlayerSessionModel.Dependencies(
            engineFactory: factory,
            pipHolder: FakePiPHolder(),
            downloadFileLeasing: FakeLeaseProvider(),
            sourceHolding: FakeSourceHolder(),
            modelContainer: container,
            onDismissRequested: {},
            sleep: { _ in },
            resolvePlaybackURL: { _, _ in ResolvedStream(url: URL(string: "https://example.invalid/video.mp4")!) },
            refusalProbe: { _ in nil }
        ))
        model.handleAppear()
        #expect(presence.presenceBeganCount == 1)
        let run = Task { @MainActor in
            await model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("frische Engine entsteht") { !factory.makeCalls.isEmpty }
        #expect(factory.makeCalls.count == 1)
        #expect(model.engine !== restoredEngine)
        #expect(restoredEngine.loadCalls.isEmpty, "Die beendete Engine wird nie wieder geladen")
        run.cancel()
        await run.value
    }

    // MARK: F3 und F4

    @Test("F3: Sperre zuerst, Verschwinden danach — ein Abschluss, der Download-Schutz einmal frei")
    func lockThenDisappearFinishesOnce() async throws {
        let source = makeSessionSource()
        let downloadID = UUID()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id, localDownloadID: downloadID),
            source: source, resumePolicy: .fromStart
        )
        try seedSessionSource(source, in: harness.container)
        await harness.leaseProvider.setDefaultOutcome(.acquired(Self.downloadURL))
        let (run, engine) = try await startAndAwaitEngine(harness)
        engine.emit(.playing)
        await sessionWaitUntil("Wiedergabe hat begonnen") { harness.model.didBeginPlayback }

        harness.model.terminateForParentalLock()
        harness.model.handleDisappear(isPiPActive: false)
        await run.value

        #expect(harness.callbacks.presenceEndedCount == 1)
        #expect(engine.teardownCount >= 1)
        #expect(await harness.leaseProvider.releaseCalls == [downloadID])
        #expect(harness.model.engine == nil)
        #expect(harness.model.activeResumePolicy == .automatic)
    }

    @Test("F3/F4: Verschwinden zuerst, Sperre danach — dasselbe Ergebnis")
    func disappearThenLockFinishesOnce() async throws {
        let source = makeSessionSource()
        let downloadID = UUID()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id, localDownloadID: downloadID),
            source: source
        )
        try seedSessionSource(source, in: harness.container)
        await harness.leaseProvider.setDefaultOutcome(.acquired(Self.downloadURL))
        let (run, engine) = try await startAndAwaitEngine(harness)

        harness.model.handleDisappear(isPiPActive: false)
        harness.model.terminateForParentalLock()
        await run.value

        #expect(harness.callbacks.presenceEndedCount == 1)
        #expect(engine.teardownCount >= 1)
        #expect(await harness.leaseProvider.releaseCalls == [downloadID])
        #expect(harness.model.engine == nil)
    }

    // MARK: F5

    @Test("F5a: Sperre zuerst bei aktivem PiP — keine Übergabe, die Engine endet")
    func lockBeforeDisappearWithActivePiPDoesNotHandOver() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id), source: source
        )
        try seedSessionSource(source, in: harness.container)
        harness.factory.nextAllowsPiP = true
        let (run, engine) = try await startAndAwaitEngine(harness)

        harness.model.terminateForParentalLock()
        harness.model.handleDisappear(isPiPActive: true)
        await run.value

        #expect(harness.pipHolder.detachCalls == 0)
        #expect(harness.pipHolder.isHolding(engine) == false)
        #expect(engine.teardownCount >= 1)
        #expect(harness.callbacks.presenceEndedCount == 1)
    }

    @Test("F5b: Verschwinden zuerst übergibt an den Holder; die Sperre lässt ihn genau einmal beenden")
    func lockAfterHandOverTerminatesHeldSessionViaHolder() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id), source: source
        )
        try seedSessionSource(source, in: harness.container)
        harness.factory.nextAllowsPiP = true
        let (run, engine) = try await startAndAwaitEngine(harness)

        harness.model.handleDisappear(isPiPActive: true)
        #expect(harness.pipHolder.isHolding(engine))
        #expect(harness.callbacks.presenceEndedCount == 0)

        harness.model.terminateForParentalLock()
        harness.model.terminateForParentalLock()
        engine.finishStateStream()
        await run.value

        #expect(harness.pipHolder.terminateHeldCalls == 1)
        #expect(harness.callbacks.presenceEndedCount == 0, "Der Holder meldet ab, nicht das Modell")
        #expect(harness.model.engine == nil)
    }

}

extension PlayerSessionParentalLockTests {
    // MARK: F11

    @Test("F11: ein übernommener Restore wird in beiden Reihenfolgen genau einmal beendet")
    func adoptedRestoreEndsOnceInBothOrders() async throws {
        for lockFirst in [true, false] {
            let source = makeSessionSource()
            let restoredEngine = FakePlaybackEngine(
                kind: .vlc, allowsPiP: false, initialState: .playing, emitInitialState: true
            )
            let harness = try SessionHarness(
                item: sessionItem(kind: .vod, sourceID: source.id), source: source,
                resumeSession: .init(engine: restoredEngine, downloadLease: nil)
            )
            try seedSessionSource(source, in: harness.container)
            let run = Task { @MainActor in
                await harness.model.resolveAndLoad(isAutoplayEnabled: false)
            }
            await sessionWaitUntil("Restore-Engine ist übernommen") { harness.model.engine != nil }
            #expect(harness.callbacks.presenceBeganCount == 0, "Der Restore zählte seit dem Abdocken")

            if lockFirst {
                harness.model.terminateForParentalLock()
                harness.model.handleDisappear(isPiPActive: false)
            } else {
                harness.model.handleDisappear(isPiPActive: false)
                harness.model.terminateForParentalLock()
            }
            await run.value

            #expect(harness.callbacks.presenceEndedCount == 1)
            #expect(harness.model.activeResumeSession == nil)
            #expect(restoredEngine.teardownCount >= 1)

            // Nach der PIN: an 1, frische Engine, nie erneutes Übernehmen.
            harness.model.handleAppear()
            #expect(harness.callbacks.presenceBeganCount == 1)
            let second = Task { @MainActor in
                await harness.model.resolveAndLoad(isAutoplayEnabled: false)
            }
            await sessionWaitUntil("frische Engine entsteht") { !harness.factory.makeCalls.isEmpty }
            #expect(harness.factory.makeCalls.count == 1)
            #expect(restoredEngine.loadCalls.isEmpty)
            second.cancel()
            await second.value
        }
    }

    // MARK: F9

    @Test("F9: Sperre während die Auflösung wartet — Anwesenheit einmal ab, keine Engine entsteht")
    func lockWhileResolvingCreatesNoEngine() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id), source: source
        )
        try seedSessionSource(source, in: harness.container)
        let gate = SessionTestSignal()
        await harness.resolver.setGate(gate)
        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Auflösung wartet am Tor") {
            await harness.resolver.calls.count == 1
        }

        harness.model.terminateForParentalLock()
        // Der Inhalt ist weg, sein Lauf wird abgebrochen — erst danach läuft die Auflösung weiter.
        run.cancel()
        await gate.open()
        await run.value
        harness.model.handleDisappear(isPiPActive: false)

        #expect(harness.callbacks.presenceEndedCount == 1)
        #expect(harness.factory.makeCalls.isEmpty)
        #expect(harness.model.engine == nil)
    }

    // MARK: Kreislauf

    @Test("Kreislauf: an, sperren, an, schließen ergibt zwei Anmeldungen und zwei Abmeldungen")
    func lockCycleBalancesPresence() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id), source: source
        )
        try seedSessionSource(source, in: harness.container)
        let (first, _) = try await startAndAwaitEngine(harness)
        #expect(harness.callbacks.presenceBeganCount == 1)

        harness.model.terminateForParentalLock()
        await first.value
        #expect(harness.callbacks.presenceEndedCount == 1)

        harness.model.handleAppear()
        #expect(harness.callbacks.presenceBeganCount == 2)
        let (second, _) = try await startAndAwaitEngine(harness)
        harness.model.handleDisappear(isPiPActive: false)
        await second.value

        #expect(harness.callbacks.presenceBeganCount == 2)
        #expect(harness.callbacks.presenceEndedCount == 2)
    }

    // MARK: F12

    @Test("F12: Bildschirm geht weg, solange das Tor prüft — der Kandidat wird beendet, danach No-op")
    func finishUnadoptedRestoreEndsCandidateOnlyBeforeAdoption() async throws {
        let source = makeSessionSource()
        let restoredEngine = FakePlaybackEngine(kind: .vlc, allowsPiP: false, initialState: .playing)
        let harness = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id), source: source,
            resumeSession: .init(engine: restoredEngine, downloadLease: nil), appear: false
        )

        harness.model.finishUnadoptedRestore()
        harness.model.finishUnadoptedRestore()

        #expect(restoredEngine.teardownCount == 1)
        #expect(harness.callbacks.presenceEndedCount == 1)

        // Nach der Übernahme gehört der Abschluss `handleDisappear`: dort ein No-op.
        let adopted = FakePlaybackEngine(
            kind: .vlc, allowsPiP: false, initialState: .playing, emitInitialState: true
        )
        let second = try SessionHarness(
            item: sessionItem(kind: .vod, sourceID: source.id), source: source,
            resumeSession: .init(engine: adopted, downloadLease: nil)
        )
        try seedSessionSource(source, in: second.container)
        let run = Task { @MainActor in
            await second.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Restore ist übernommen") { second.model.engine != nil }
        second.model.finishUnadoptedRestore()
        #expect(adopted.teardownCount == 0)
        #expect(second.callbacks.presenceEndedCount == 0)
        second.model.handleDisappear(isPiPActive: false)
        await run.value
        #expect(second.callbacks.presenceEndedCount == 1)
    }
}

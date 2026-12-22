import SwiftData
import SwiftUI
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-876 PR 6: Lebenszyklus des Players hinter dem Tor — Hintergrund, Rückkehr,
/// Zappen. Gehostet, mit einer von Hand freigegebenen Zielprüfung.
@Suite @MainActor struct ParentalGateLifecycleHostedTests {
    private struct PasscodeAuthenticator: DeviceOwnerAuthenticating {
        func isDevicePasscodeSet() async -> Bool { true }
        func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
    }

    private func makeModel(
        list: ContentLockList? = nil, lockedAtEnd: Bool = true
    ) async throws -> ParentalControlModel {
        let store = InMemoryParentalControlStore()
        if let list { store.setLockListRead(.found(list)) }
        let model = ParentalControlModel(store: store, authenticator: PasscodeAuthenticator(), isOffered: true)
        await model.load()
        #expect(await model.setUpPINForTests("1234") == .saved)
        if lockedAtEnd { model.appEnteredBackground() }
        return model
    }

    /// Volles Beobachtungsfenster (2,0 s) für reine Negativprüfungen ohne Abschluss-Signal.
    private func settle() async {
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(50))
            await Task.yield()
        }
    }

    /// Zustandsbasiertes Warten auf einen erwarteten Übergang (ohne exakte Zählprüfung).
    private func settle(until condition: () -> Bool) async {
        for _ in 0..<125 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(20))
            await Task.yield()
            if condition() { return }
        }
    }

    // MARK: - Lebenszyklus des Players

    final class Recorder {
        var lastCovered: Bool?
        var mounted = false
        var builds = 0
        /// B-876 PR 6: Wie oft das Tor `onLocked` gerufen hat — der Player beendet sich dort genau einmal.
        var lockedCalls = 0
    }

    @MainActor @Observable final class Probe {
        var target: ContentLockTarget?
        var phase: ScenePhase = .active
        init(target: ContentLockTarget?) { self.target = target }
    }

    struct ProbeRoot: View {
        let probe: Probe
        let model: ParentalControlModel
        let container: ModelContainer
        let recorder: Recorder
        let resolve: (@Sendable (ContentLockTarget, ContentLockSnapshot, ModelContainer) async -> ContentLockVerdict)?

        var body: some View {
            ParentalTargetGate(
                target: probe.target, followsTarget: true, defersInBackground: true, resolve: resolve,
                onLocked: { recorder.lockedCalls += 1 },
                content: { covered in
                    recorder.builds += 1
                    recorder.lastCovered = covered
                    return Text(verbatim: "Player")
                        .onAppear { recorder.mounted = true }
                        .onDisappear { recorder.mounted = false }
                }
            )
            .environment(model)
            .modelContainer(container)
            .environment(\.scenePhase, probe.phase)
        }
    }

    /// Eine Antwort, die der Test von Hand freigibt (kein Zeitschlaf als Beleg).
    actor Latch {
        private var verdict: ContentLockVerdict?
        private(set) var asked = 0
        func wait() async -> ContentLockVerdict {
            asked += 1
            while verdict == nil { try? await Task.sleep(for: .milliseconds(20)) }
            return verdict ?? .locked
        }
        func release(_ value: ContentLockVerdict) { verdict = value }
    }

    private func hostProbe(
        _ probe: Probe, model: ParentalControlModel, container: ModelContainer, recorder: Recorder,
        resolve: (@Sendable (ContentLockTarget, ContentLockSnapshot, ModelContainer) async -> ContentLockVerdict)? = nil
    ) -> UIWindow {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        window.rootViewController = UIHostingController(rootView: ProbeRoot(
            probe: probe, model: model, container: container, recorder: recorder, resolve: resolve
        ))
        window.makeKeyAndVisible()
        window.rootViewController?.view.layoutIfNeeded()
        return window
    }

    private let anyTarget = ContentLockTarget.channel(LockedChannelKey(sourceID: UUID(), kind: .live, streamID: "A"))

    @Test func backgroundLeavesAPlayingPlayerAloneAndTheReturnCoversUntilTheAnswerArrives() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let model = try await makeModel(lockedAtEnd: false)
        let recorder = Recorder()
        let latch = Latch()
        let probe = Probe(target: anyTarget)
        let window = hostProbe(probe, model: model, container: container, recorder: recorder) { _, _, _ in
            await latch.wait()
        }
        defer { HostedWindowTeardown.abandonIfOpen(window, retaining: [container]) }
        await settle { recorder.mounted && recorder.lastCovered == false }
        #expect(recorder.mounted && recorder.lastCovered == false, "Entsperrt: der Player läuft")

        // Hintergrund: Die Sitzung sperrt, die Antwort steht noch aus — nichts wird verdeckt oder pausiert.
        probe.phase = .background
        model.appEnteredBackground()
        await settle()
        #expect(recorder.mounted)
        #expect(recorder.lastCovered == false, "Bild-in-Bild darf im Hintergrund nicht pausiert werden")

        // Rückkehr ohne Antwort: sichere Abdeckung (der Player pausiert, ist aber nicht abgebaut).
        probe.phase = .active
        await settle { recorder.mounted && recorder.lastCovered == true }
        #expect(recorder.mounted && recorder.lastCovered == true)

        // Erlaubt: weiter ohne Neuaufbau.
        await latch.release(.allowed)
        await settle { recorder.mounted && recorder.lastCovered == false }
        #expect(recorder.mounted && recorder.lastCovered == false)
        #expect(recorder.lockedCalls == 0, "Erlaubt: das Tor beendet nichts")
        await HostedWindowTeardown.close(window, retaining: [container])
    }

    @Test func aLockedAnswerInTheBackgroundIsAppliedOnlyOnReturn() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let model = try await makeModel(lockedAtEnd: false)
        let recorder = Recorder()
        let latch = Latch()
        let probe = Probe(target: anyTarget)
        let window = hostProbe(probe, model: model, container: container, recorder: recorder) { _, _, _ in
            await latch.wait()
        }
        defer { HostedWindowTeardown.abandonIfOpen(window, retaining: [container]) }
        await settle { recorder.mounted }
        probe.phase = .background
        model.appEnteredBackground()
        await latch.release(.locked)
        await settle()
        #expect(recorder.mounted, "Im Hintergrund wird nichts abgebaut")
        probe.phase = .active
        await settle()
        #expect(!recorder.mounted, "Bei der Rückkehr ersetzt das Tor den Player")
        #expect(recorder.lockedCalls == 1, "Direkt gesperrt: genau ein Abschluss")
        await HostedWindowTeardown.close(window, retaining: [container])
    }

    @Test func afterAZapTheGateChecksTheCurrentChannelNotTheOriginalOne() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let source = UUID()
        for id in ["A", "B"] {
            container.mainContext.insert(CachedChannel(
                streamID: id, name: id, groupTitle: "Sport", kind: .live, sourceID: source
            ))
        }
        container.mainContext.insert(CachedChannelGroup(
            sourceID: source, kind: .live, groupTitle: "Sport", channelCount: 2, adultChannelCount: 0
        ))
        try container.mainContext.save()
        let locked = LockedChannelKey(sourceID: source, kind: .live, streamID: "B")
        let list = try #require(ContentLockList(lockedChannels: [locked]))
        let model = try await makeModel(list: list, lockedAtEnd: false)
        let recorder = Recorder()
        let probe = Probe(target: .channel(LockedChannelKey(sourceID: source, kind: .live, streamID: "A")))
        let window = hostProbe(probe, model: model, container: container, recorder: recorder)
        defer { HostedWindowTeardown.abandonIfOpen(window, retaining: [container]) }
        await settle { recorder.mounted }
        #expect(recorder.mounted, "A ist erlaubt und die Sitzung offen")

        // Zappen zu B (einzeln gesperrt, gleiche erlaubte Gruppe), dann Hintergrund und Rückkehr.
        probe.target = .channel(locked)
        probe.phase = .background
        model.appEnteredBackground()
        await settle()
        probe.phase = .active
        await settle()
        #expect(!recorder.mounted, "Das Tor gilt B: kein bedienbarer Player")
        #expect(recorder.lockedCalls == 1, "Verdeckt, dann gesperrt: genau ein Abschluss")
        await HostedWindowTeardown.close(window, retaining: [container])
    }

    @Test func zappingWhileTheSessionIsLockedChecksTheNewTargetBeforeItPlays() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let model = try await makeModel(lockedAtEnd: true)
        let recorder = Recorder()
        let latch = Latch()
        let probe = Probe(target: anyTarget)
        let window = hostProbe(probe, model: model, container: container, recorder: recorder) { _, _, _ in
            await latch.wait()
        }
        defer { HostedWindowTeardown.abandonIfOpen(window, retaining: [container]) }
        await latch.release(.allowed)
        await settle { recorder.mounted }
        #expect(recorder.mounted)
        let other = LockedChannelKey(sourceID: UUID(), kind: .live, streamID: "B")
        probe.target = .channel(other)
        await settle()
        // Die Antwort der Prüfung galt A; für B steht eine neue aus (hier sofort wieder frei).
        #expect(recorder.mounted)
        #expect(recorder.lockedCalls == 0)
        await HostedWindowTeardown.close(window, retaining: [container])
    }
}

private extension ParentalControlModel {
    /// Richtet die PIN über den echten Weg ein (zweimal eingeben).
    func setUpPINForTests(_ digits: String) async -> ParentalSetupOutcome {
        guard let pin = ParentalPIN(digits), await beginNewPIN(pin, purpose: .setUp) == .ready else {
            return .notAllowed
        }
        return await confirmNewPIN(pin)
    }
}

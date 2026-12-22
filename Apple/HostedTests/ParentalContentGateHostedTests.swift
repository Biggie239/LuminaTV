import SwiftData
import SwiftUI
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-876 PR 6: Das Tor der harten Grenze. Die Entscheidungstabelle läuft rein; dazu wird das Tor
/// wirklich gehostet und gezählt, **ob der Inhalt je gebaut wurde** — der Kern der Zusage „ein
/// vergessener Einstieg kann nichts abspielen".
@Suite @MainActor struct ParentalContentGateHostedTests {
    private struct PasscodeAuthenticator: DeviceOwnerAuthenticating {
        func isDevicePasscodeSet() async -> Bool { true }
        func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
    }

    private final class BuildCounter {
        var built = 0
    }

    // MARK: - Entscheidungstabelle

    @Test func decisionTableCoversEveryGateState() {
        typealias Decision = ParentalGateDecision
        // Offen: immer Inhalt — auch ohne Ergebnis, ohne Ziel.
        #expect(Decision.presentation(gate: .open, verdict: nil, hasTarget: true, contentWasShown: false) == .content)
        // Alles gesperrt: Tor, egal was war.
        #expect(Decision.presentation(gate: .blocked, verdict: .allowed, hasTarget: true, contentWasShown: true) == .locked)
        // Noch nicht geladen: nichts, oder verdeckt wenn der Inhalt schon stand.
        #expect(Decision.presentation(gate: .loading, verdict: nil, hasTarget: true, contentWasShown: false) == .checking)
        #expect(Decision.presentation(gate: .loading, verdict: nil, hasTarget: true, contentWasShown: true) == .covered)
        // Prüfen: erst das Ergebnis öffnet.
        #expect(Decision.presentation(gate: .lookup, verdict: nil, hasTarget: true, contentWasShown: false) == .checking)
        #expect(Decision.presentation(gate: .lookup, verdict: nil, hasTarget: true, contentWasShown: true) == .covered)
        #expect(Decision.presentation(gate: .lookup, verdict: .allowed, hasTarget: true, contentWasShown: false) == .content)
        #expect(Decision.presentation(gate: .lookup, verdict: .locked, hasTarget: true, contentWasShown: true) == .locked)
        // Ohne Katalogbezug gibt es nichts zu prüfen.
        #expect(Decision.presentation(gate: .lookup, verdict: nil, hasTarget: false, contentWasShown: false) == .content)
    }

    @Test func switcherCoverAppearsWhenLeavingActiveWithAnOpenSessionAndStaysUntilActive() {
        typealias Cover = ParentalAppSwitcherCover
        #expect(!Cover.isCovered(phase: .active, sessionIsOpen: true, wasCovered: true))
        #expect(Cover.isCovered(phase: .inactive, sessionIsOpen: true, wasCovered: false))
        // Der Hintergrund sperrt die Sitzung, die Abdeckung bleibt trotzdem stehen.
        #expect(Cover.isCovered(phase: .background, sessionIsOpen: false, wasCovered: true))
        // Nichts zu verbergen: keine Abdeckung.
        #expect(!Cover.isCovered(phase: .inactive, sessionIsOpen: false, wasCovered: false))
        #expect(!Cover.isCovered(phase: .background, sessionIsOpen: false, wasCovered: false))
    }

    // MARK: - Gehostetes Tor

    private func makeModel(
        offered: Bool = true, pin: Bool = false, pinUnreadable: Bool = false, load: Bool = true,
        list: ContentLockList? = nil, lockedAtEnd: Bool = true
    ) async throws -> ParentalControlModel {
        let store = InMemoryParentalControlStore()
        if let list { store.setLockListRead(.found(list)) }
        if pinUnreadable { store.setPINRead(.unreadable) }
        let model = ParentalControlModel(store: store, authenticator: PasscodeAuthenticator(), isOffered: offered)
        if pin, !pinUnreadable {
            await model.load()
            #expect(await model.setUpPINForTests("1234") == .saved)
            if lockedAtEnd { model.appEnteredBackground() }
            return model
        }
        if load { await model.load() }
        return model
    }

    private func host(
        _ model: ParentalControlModel, container: ModelContainer, target: ContentLockTarget?, counter: BuildCounter
    ) -> UIWindow {
        let gate = ParentalTargetGate(target: target) {
            counter.built += 1
            return Text(verbatim: "Inhalt")
        }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        window.rootViewController = UIHostingController(
            rootView: gate.environment(model).modelContainer(container)
        )
        window.makeKeyAndVisible()
        window.rootViewController?.view.layoutIfNeeded()
        return window
    }

    /// Volles Beobachtungsfenster (2,0 s) für reine Negativprüfungen ohne Abschluss-Signal.
    private func settle() async {
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(50))
            await Task.yield()
        }
    }

    /// Zustandsbasiertes Warten auf ein positives Signal (ohne exakte Zählprüfung).
    private func settle(until condition: () -> Bool) async {
        for _ in 0..<125 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(20))
            await Task.yield()
            if condition() { return }
        }
    }

    @Test func withoutBuildSwitchOrPINTheContentIsBuiltDirectly() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        for model in [try await makeModel(offered: false), try await makeModel()] {
            let counter = BuildCounter()
            let window = host(model, container: container, target: nil, counter: counter)
            defer { HostedWindowTeardown.abandonIfOpen(window, retaining: [container]) }
            #expect(counter.built > 0, "Ohne Jugendschutz ein striktes No-op: Inhalt sofort")
            await HostedWindowTeardown.close(window, retaining: [container])
        }
    }

    @Test func notLoadedUnreadableAndMissingRowNeverBuildTheContent() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let key = LockedChannelKey(sourceID: UUID(), kind: .vod, streamID: "1")
        let cases: [(String, ParentalControlModel)] = [
            ("nicht geladen", try await makeModel(pin: false, load: false)),
            ("Speicher unlesbar", try await makeModel(pinUnreadable: true)),
            ("gesperrt, Zeile fehlt", try await makeModel(pin: true))
        ]
        for (label, model) in cases {
            let counter = BuildCounter()
            let window = host(model, container: container, target: .channel(key), counter: counter)
            defer { HostedWindowTeardown.abandonIfOpen(window, retaining: [container]) }
            await settle()
            #expect(counter.built == 0, "\(label): der Inhalt darf nie gebaut worden sein")
            await HostedWindowTeardown.close(window, retaining: [container])
        }
    }

    @Test func aLockedSessionOpensForAnAllowedTargetOnlyAfterTheLookup() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let source = UUID()
        container.mainContext.insert(CachedChannel(
            streamID: "7", name: "Film", groupTitle: "Kino", kind: .vod, sourceID: source
        ))
        container.mainContext.insert(CachedChannelGroup(
            sourceID: source, kind: .vod, groupTitle: "Kino", channelCount: 10, adultChannelCount: 0
        ))
        try container.mainContext.save()
        let model = try await makeModel(pin: true)
        let counter = BuildCounter()
        let window = host(
            model, container: container,
            target: .channel(LockedChannelKey(sourceID: source, kind: .vod, streamID: "7")), counter: counter
        )
        defer { HostedWindowTeardown.abandonIfOpen(window, retaining: [container]) }
        #expect(counter.built == 0, "Vor dem Ergebnis entsteht kein Inhalt")
        await settle { counter.built > 0 }
        #expect(counter.built > 0, "Eine erlaubte Kategorie öffnet nach der Prüfung")
        await HostedWindowTeardown.close(window, retaining: [container])
    }

    @Test func aLockedCategoryNeverBuildsTheContent() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let source = UUID()
        container.mainContext.insert(CachedChannel(
            streamID: "7", name: "Film", groupTitle: "XXX Movies", kind: .vod, sourceID: source
        ))
        container.mainContext.insert(CachedChannelGroup(
            sourceID: source, kind: .vod, groupTitle: "XXX Movies", channelCount: 10, adultChannelCount: 0
        ))
        try container.mainContext.save()
        let model = try await makeModel(pin: true)
        let counter = BuildCounter()
        let window = host(
            model, container: container,
            target: .channel(LockedChannelKey(sourceID: source, kind: .vod, streamID: "7")), counter: counter
        )
        defer { HostedWindowTeardown.abandonIfOpen(window, retaining: [container]) }
        await settle()
        #expect(counter.built == 0)
        await HostedWindowTeardown.close(window, retaining: [container])
    }

    // MARK: - Katalog-Epoche (B-876 PR 7a, A8)

    private final class ResolveCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var resolved: Int { lock.withLock { value } }
        func bump() { lock.withLock { value += 1 } }
    }

    private func hostCounting(
        _ model: ParentalControlModel, container: ModelContainer, resolves: ResolveCounter
    ) -> UIWindow {
        let target = ContentLockTarget.channel(LockedChannelKey(sourceID: UUID(), kind: .vod, streamID: "7"))
        let gate = ParentalTargetGate(
            target: target,
            resolve: { _, _, _ in
                resolves.bump()
                return .allowed
            },
            content: { _ in Text(verbatim: "Inhalt") }
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        window.rootViewController = UIHostingController(
            rootView: gate.environment(model).modelContainer(container)
        )
        window.makeKeyAndVisible()
        window.rootViewController?.view.layoutIfNeeded()
        return window
    }

    /// Ein Katalog-Commit entwertet unter greifender Sperre ein „erlaubt": Das Tor prüft neu, statt das
    /// Urteil der alten Generation auf die neuen Zeilen anzuwenden.
    @Test func aCatalogChangeWhileLockedForcesANewLookup() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let model = try await makeModel(pin: true, list: ContentLockList())
        let resolves = ResolveCounter()
        let window = hostCounting(model, container: container, resolves: resolves)
        defer { HostedWindowTeardown.abandonIfOpen(window, retaining: [container]) }
        await settle()
        #expect(resolves.resolved == 1)

        model.noteCatalogChanged()
        await settle()

        #expect(resolves.resolved == 2, "Das Urteil der alten Generation gilt nach dem Import nicht mehr")
        await HostedWindowTeardown.close(window, retaining: [container])
    }

    /// Ohne PIN ist das Tor ein striktes No-op: keine Prüfung, auch nicht nach einem Import.
    @Test func aCatalogChangeWithoutAPINCausesNoLookupAtAll() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let model = try await makeModel()
        let resolves = ResolveCounter()
        let window = hostCounting(model, container: container, resolves: resolves)
        defer { HostedWindowTeardown.abandonIfOpen(window, retaining: [container]) }
        model.noteCatalogChanged()
        await settle()
        #expect(resolves.resolved == 0)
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

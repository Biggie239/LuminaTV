import Foundation
import SwiftData
import SwiftUI
import UIKit
import Testing
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-906 PR A: Routing hinter dem Tor an der echten Entscheidung des Wirts (gehostete
/// Seite) und die Schreibaufträge, bei denen die Sitzung zwischen Rückruf und erster Änderung sperrt.
@Suite @MainActor struct ParentalSensitiveWriteJobsHostedTests {
    private struct WithPasscode: DeviceOwnerAuthenticating {
        func isDevicePasscodeSet() async -> Bool { true }
        func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
    }

    func openModel() -> ParentalControlModel {
        ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: WithPasscode(), isOffered: false)
    }

    // MARK: - Routing an der tatsächlichen Entscheidung des Wirts (Q3, Q7)

    /// In-Memory-Schlüsselbund für die Schreibaufträge.
    final class MemoryCredentialStore: CredentialStoring, @unchecked Sendable {
        private var storage: [UUID: Data] = [:]
        func save(credentialRef: UUID, secret: Data) throws { storage[credentialRef] = secret }
        func load(credentialRef: UUID) throws -> Data {
            guard let data = storage[credentialRef] else { throw KeychainCredentialStoreError.notFound }
            return data
        }
        func delete(credentialRef: UUID) { storage.removeValue(forKey: credentialRef) }
        func value(_ ref: UUID) -> Data? { storage[ref] }
        var isEmpty: Bool { storage.isEmpty }
    }

    /// Setzt ein Modell mit PIN auf: `open == true` entsperrt die Sitzung, sonst bleibt sie gesperrt.
    func pinModel(open: Bool) async -> ParentalControlModel {
        let model = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: WithPasscode(), isOffered: true
        )
        await model.load()
        if let pin = ParentalPIN("1234"), await model.beginNewPIN(pin, purpose: .setUp) == .ready {
            _ = await model.confirmNewPIN(pin)
        }
        model.appEnteredBackground()
        if open, let pin = ParentalPIN("1234") { _ = await model.verify(pin) }
        return model
    }

    private func host(
        _ page: SettingsPage, router: AppRouter, model: ParentalControlModel, container: ModelContainer
    ) throws -> UIWindow {
        router.selectedTab = .more
        let root = NavigationStack { SettingsPageContent(page: page, posterCache: PosterDiskCacheStatus()) }
            .environment(router)
            .environment(model)
            .environment(ImportFlowController())
            .environment(SourceSwitchCoordinator.shared)
            .environment(PiPPlaybackHolder())
            .modelContainer(container)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()
        return window
    }

    /// Festes Beobachtungsfenster für Negativprüfungen hinter geschlossenem Tor (muss klar über der
    /// 600-ms-Verbraucherpause in `SettingsSourcesPage` liegen).
    private func waitClosedGate(_ seconds: Double = 1.6) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    private func settle(until condition: () -> Bool) async {
        for _ in 0..<125 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(20))
            await Task.yield()
            if condition() { return }
        }
    }

    @Test func anAddRequestWaitsBehindAClosedGateAndRunsOnceAfterUnlock() async throws {
        let model = await pinModel(open: false)
        let router = AppRouter()
        router.openAddSource()
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let window = try host(.sources, router: router, model: model, container: container)
        defer { HostedWindowTeardown.abandonIfOpen(window, retaining: [container]) }
        await waitClosedGate()
        #expect(router.isAddSourceRequested, "Hinter dem geschlossenen Tor darf nichts verbraucht werden.")
        let pin = try #require(ParentalPIN("1234"))
        #expect(await model.verify(pin) == .verified)
        await settle { !router.isAddSourceRequested }
        #expect(!router.isAddSourceRequested, "Nach der Freigabe wird die Anfrage verbraucht.")
        // Genau einmal: Eine zweite Anfrage läge nicht vor, ein erneutes Verbrauchen liefert nichts.
        #expect(!router.consumeAddSourceRequest(isImportPresented: false))
        await HostedWindowTeardown.close(window, retaining: [container])
    }

    @Test func anEditRequestWaitsBehindAClosedGateAndRunsOnceAfterUnlock() async throws {
        let model = await pinModel(open: false)
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let id = try await SourceRepository.make(modelContainer: container)
            .add(kind: .xtream, displayName: "Zum Bearbeiten", credentialRef: nil)
        let router = AppRouter()
        router.openSourceSettings(sourceID: id)
        let window = try host(.sources, router: router, model: model, container: container)
        defer { HostedWindowTeardown.abandonIfOpen(window, retaining: [container]) }
        await waitClosedGate()
        #expect(router.pendingSourceEditID == id, "Hinter dem geschlossenen Tor bleibt die Kennung liegen.")
        let pin = try #require(ParentalPIN("1234"))
        #expect(await model.verify(pin) == .verified)
        await settle { router.pendingSourceEditID == nil }
        #expect(router.pendingSourceEditID == nil, "Nach der Freigabe wird sie aufgelöst.")
        await HostedWindowTeardown.close(window, retaining: [container])
    }

    @Test func anOpenGateConsumesTheRequestRightAway() async throws {
        let model = openModel()
        let router = AppRouter()
        router.openAddSource()
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let window = try host(.sources, router: router, model: model, container: container)
        defer { HostedWindowTeardown.abandonIfOpen(window, retaining: [container]) }
        await settle { !router.isAddSourceRequested }
        #expect(!router.isAddSourceRequested)
        await HostedWindowTeardown.close(window, retaining: [container])
    }
}

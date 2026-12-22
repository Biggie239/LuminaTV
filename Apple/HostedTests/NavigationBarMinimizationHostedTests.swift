import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-1003: Verhindert, dass iOS 27 (insbesondere auf dem iPhone Duo) die obere Navigationsleiste
/// beim Scrollen einklappt. Im Quellen-Formular ließ ein Scrollen mit geöffneter Tastatur den
/// Knopf „Sichern“ verschwinden; nach dem Schließen der Tastatur war das Formular wieder
/// einseitig und ließ sich nicht zurückscrollen, sodass „Sichern“ dauerhaft verborgen blieb.
///
/// Geprüft werden alle Navigationsleisten-Wege der Klasse: `SourceEditView`, `leinwandPageBar`
/// (Schlüssel und Klartext), `detailNavigationBar` (alle drei Bildzustände),
/// `HomeSectionVisibilitySheet` und `ParentalPINSheet`.
@Suite @MainActor struct NavigationBarMinimizationHostedTests {
    private func findNavigationController(in controller: UIViewController) -> UINavigationController? {
        if let nav = controller as? UINavigationController { return nav }
        for child in controller.children {
            if let found = findNavigationController(in: child) { return found }
        }
        return nil
    }

    /// Rendert `content` in einem echten Fenster, liest das beobachtete Minimierungsverhalten des
    /// obersten `UINavigationItem` im `NavigationStack` aus und baut das Fenster samt
    /// `ModelContainer` danach über `HostedWindowTeardown` ab.
    @available(iOS 27.0, *)
    private func observedMinimizationBehavior<V: View>(
        for content: V,
        expectingBehavior expected: UIBarMinimizationBehavior = .never,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> UIBarMinimizationBehavior {
        let name = "NavigationBarMinimizationHostedTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let parental = ParentalControlModel(
            store: InMemoryParentalControlStore(),
            authenticator: NoPasscodeNavMinimizationAuthenticator(),
            isOffered: false
        )
        await parental.load()

        let root = content
            .environment(parental)
            .environment(ImportFlowController())
            .environment(AppRouter())
            .environment(SourceSwitchCoordinator.shared)
            .environment(ArtworkLoaderProvider(container: container))
            .environment(\.modelSaveTicks, .quiet)
            .environment(\.appDefaults, defaults)
            .defaultAppStorage(defaults)
            .modelContainer(container)

        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "keine Fenster-Szene im Test-Host"
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 951, height: 669)
        defer { HostedWindowTeardown.abandonIfOpen(window, retaining: [container]) }

        var observed: UIBarMinimizationBehavior?
        // Eigener Block, damit Hosting-Controller und Navigationselement aus dem Gültigkeitsbereich
        // fallen, bevor `HostedWindowTeardown.close` auf den vollständigen Abbau wartet.
        do {
            let host = UIHostingController(rootView: root)
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.layoutIfNeeded()
            observed = await pollMinimizationBehavior(in: host, expecting: expected)
        }

        await HostedWindowTeardown.close(window, retaining: [container], sourceLocation: sourceLocation)
        return try #require(observed, "kein UINavigationItem im Stapel gefunden", sourceLocation: sourceLocation)
    }

    @available(iOS 27.0, *)
    private func pollMinimizationBehavior(
        in host: UIViewController,
        expecting expected: UIBarMinimizationBehavior
    ) async -> UIBarMinimizationBehavior? {
        var observed: UIBarMinimizationBehavior?
        for _ in 0..<80 {
            do {
                try await Task.sleep(for: .milliseconds(30))
            } catch {
                break
            }
            host.view.layoutIfNeeded()
            if let item = findNavigationController(in: host)?.topViewController?.navigationItem {
                let behavior = item.navigationBarMinimization.minimizationBehavior
                observed = behavior
                if behavior == expected {
                    break
                }
            }
        }
        return observed
    }

    @Test("Quellen-Formular hält die Navigationsleiste beim Scrollen offen (B-1003)")
    func sourceEditViewNeverMinimizesNavigationBar() async throws {
        guard #available(iOS 27.0, *) else { return }
        let behavior = try await observedMinimizationBehavior(for: NavigationStack {
            SourceEditView(mode: .add)
        })
        #expect(behavior == .never)
    }

    @Test("SettingsPageScaffold / leinwandPageBar (Schlüssel) klappt die Leiste nie ein")
    func settingsPageScaffoldNeverMinimizesNavigationBar() async throws {
        guard #available(iOS 27.0, *) else { return }
        let behavior = try await observedMinimizationBehavior(for: NavigationStack {
            SettingsPageScaffold(title: "Quellen") {
                Section { Text(verbatim: "Zeile") }
            }
        })
        #expect(behavior == .never)
    }

    @Test("leinwandPageBar (Klartext) klappt die Leiste nie ein")
    func verbatimPageBarNeverMinimizesNavigationBar() async throws {
        guard #available(iOS 27.0, *) else { return }
        let behavior = try await observedMinimizationBehavior(for: NavigationStack {
            ScrollView { Text(verbatim: "Gruppe") }
                .leinwandPageBar(verbatim: "Gruppe A")
        })
        #expect(behavior == .never)
    }

    @Test("detailNavigationBar klappt die Leiste in keinem Bildzustand ein", arguments: [true, false, nil] as [Bool?])
    func detailNavigationBarNeverMinimizes(isOverImage: Bool?) async throws {
        guard #available(iOS 27.0, *) else { return }
        let behavior = try await observedMinimizationBehavior(for: NavigationStack {
            ScrollView { Text(verbatim: "Detail") }
                .navigationTitle(Text(verbatim: "Detail"))
                .detailNavigationBar(isOverImage: isOverImage)
        })
        #expect(behavior == .never)
    }

    @Test("Startseite-anpassen-Blatt klappt die Leiste nie ein")
    func homeSectionVisibilitySheetNeverMinimizesNavigationBar() async throws {
        guard #available(iOS 27.0, *) else { return }
        let behavior = try await observedMinimizationBehavior(for: HomeSectionVisibilitySheet())
        #expect(behavior == .never)
    }

    @Test("PIN-Blatt klappt die Leiste nie ein")
    func parentalPINSheetNeverMinimizesNavigationBar() async throws {
        guard #available(iOS 27.0, *) else { return }
        let behavior = try await observedMinimizationBehavior(for: ParentalPINSheet(mode: .setUp) { _ in })
        #expect(behavior == .never)
    }
}

private struct NoPasscodeNavMinimizationAuthenticator: DeviceOwnerAuthenticating {
    func isDevicePasscodeSet() async -> Bool { false }
    func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
}
#endif

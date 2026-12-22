import Foundation
import Testing
import IPTVDesignSystem
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-877: Der Router hält die Tab-Auswahl auf sichtbaren Bereichen.
///
/// **Grenze:** `AppRootView` selbst (bedingte `Tab`s, Nachklemmen per Zähler) wird hier nicht
/// gehostet; geprüft sind Router und die Entscheidungsregeln, die die View nur aufruft.
@MainActor
@Suite struct AppRouterSectionClampHostedTests {
    private enum TestError: Error { case userDefaultsUnavailable }

    private func makeDefaults() throws -> UserDefaults {
        let suiteName = "AppRouterSectionClampHostedTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw TestError.userDefaultsUnavailable
        }
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    @Test func startsOnHomeWithFactoryDefaults() throws {
        let router = AppRouter(defaults: try makeDefaults())

        #expect(router.selectedTab == .home)
    }

    @Test func startsOnTheFirstVisibleSectionWithoutHome() throws {
        let defaults = try makeDefaults()
        ContentSectionVisibility.setVisible(false, for: .home, defaults: defaults)
        #expect(AppRouter(defaults: defaults).selectedTab == .films)

        ContentSectionVisibility.setVisible(false, for: .films, defaults: defaults)
        #expect(AppRouter(defaults: defaults).selectedTab == .series)

        ContentSectionVisibility.setVisible(false, for: .series, defaults: defaults)
        #expect(AppRouter(defaults: defaults).selectedTab == .liveTV)
    }

    /// Die Tab-Umschalter (Quellenwechsel, Zu LiveTV, ...) setzen blind einen Bereich — der Router
    /// klemmt.
    @Test func selectingAHiddenSectionClampsToTheLandingSection() throws {
        let defaults = try makeDefaults()
        ContentSectionVisibility.setVisible(false, for: .home, defaults: defaults)
        ContentSectionVisibility.setVisible(false, for: .liveTV, defaults: defaults)
        let router = AppRouter(defaults: defaults)

        router.selectedTab = .home
        #expect(router.selectedTab == .films)
        router.selectedTab = .liveTV
        #expect(router.selectedTab == .films)
        router.selectedTab = .series
        #expect(router.selectedTab == .series)
    }

    @Test func nonContentTabsAreNeverClamped() throws {
        let defaults = try makeDefaults()
        ContentSectionVisibility.setVisible(false, for: .home, defaults: defaults)
        let router = AppRouter(defaults: defaults)

        for tab in [AppTab.search, .more, .settings] {
            router.selectedTab = tab
            #expect(router.selectedTab == tab)
        }
    }

    @Test func hidingTheOpenSectionMovesTheSelectionOnClamp() throws {
        let defaults = try makeDefaults()
        let router = AppRouter(defaults: defaults)
        router.selectedTab = .films

        ContentSectionVisibility.setVisible(false, for: .films, defaults: defaults)
        router.clampSelectedTab()

        #expect(router.selectedTab == .home)
    }

    @Test func openSettingsStillReachesTheMoreTabWhenSectionsAreHidden() throws {
        let defaults = try makeDefaults()
        ContentSectionVisibility.setVisible(false, for: .home, defaults: defaults)
        let router = AppRouter(defaults: defaults)

        router.openSettings()

        #expect(router.selectedTab == AppTab.settingsEntryTab(usesMoreHub: true))
    }

    @Test func tabAndSectionMappingRoundTrips() {
        for section in ContentSection.allCases {
            #expect(AppTab(section).contentSection == section)
        }
        #expect(AppTab.search.contentSection == nil)
        #expect(AppTab.more.contentSection == nil)
        #expect(AppTab.settings.contentSection == nil)
    }
}

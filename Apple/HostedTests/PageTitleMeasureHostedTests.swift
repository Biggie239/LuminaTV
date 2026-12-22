import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-898 R7d (Hosted): Randlinie des Seitentitels auf den Seiten Mehr, Einstellungen (Übersicht und Unterseite),
/// Favoriten und Reihen-Übersicht. (Die Suche trägt seit dem Nutzerentscheid vom 2026-11-25 keinen sichtbaren
/// Seitentitel; sie prüft `SearchPageNavigationHostedTests` unten im echten Navigationskontext.) Die echte Ansicht wird
/// in festen Fensterbreiten gerendert; `LeinwandPageTitle` meldet seinen Rahmen (`designMeasured`, nur Debug). Soll: Der Titel steht auf der Randlinie des Rasters
/// (`GridMetrics.margin`: 20 unter 520, sonst 32), nach **Fensterbreite**, nie nach der Size Class — die Größenklasse ist
/// deshalb ausdrücklich **kompakt**, auch bei 626 pt und mehr (der Fall, den nur eine Messung nach Fensterbreite besteht).
///
/// **Deterministisch:** eigene `UserDefaults` und ein eigener Speicher im Arbeitsspeicher; die Ansichten lesen weder
/// Standardspeicher noch fremde Speichervorgänge (`ModelSaveTickSource.quiet`). Die Seiten tragen dabei ihren Leer- bzw.
/// Ladezustand — dort steht der Titel an derselben Stelle wie in der gefüllten Liste (Plan 4, Zustände).
@Suite @MainActor struct PageTitleMeasureHostedTests {
    private final class Sink {
        var frames: [String: CGRect] = [:]
    }

    private enum Page: String, CaseIterable {
        case more, settingsOverview, settingsSubpage, favorites, railOverview

        static let titled: [Page] = allCases
    }

    private func isolatedDefaults() throws -> (defaults: UserDefaults, name: String) {
        let name = "PageTitleMeasureHostedTests.\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: name)), name)
    }

    @ViewBuilder
    private func pageView(_ page: Page) -> some View {
        switch page {
        case .more:
            MoreHubView()
        case .settingsOverview:
            SettingsOverviewList(
                selection: .constant(nil),
                values: SettingsOverviewValues(
                    sourceCount: 1, appearance: .light, posterCacheBytes: 0, version: "1.0"
                )
            )
        case .settingsSubpage:
            SettingsPageScaffold(title: "Speicher & Downloads") { Section { Text(verbatim: "Zeile") } }
        case .favorites:
            FavoritesContent(kind: .vod, activeSourceID: nil)
        case .railOverview:
            HomeRailOverviewScreen(title: "Weiterschauen", cards: [], onSelect: { _ in })
        }
    }

    /// Rendert `page` in `width` und liefert alle gemeldeten Rahmen samt Pixelgröße. Wartet, bis sie sich drei Läufe lang
    /// nicht mehr ändern (bis zu fünf Sekunden; die Breite wird erst nach dem ersten Bild gemessen).
    private func renderFrames(
        _ page: Page, width: CGFloat, awaiting id: String?
    ) async throws -> (frames: [String: CGRect], pixel: CGFloat) {
        let (defaults, suiteName) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let parental = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: NoPasscodeAuthenticator(), isOffered: false
        )
        await parental.load()
        let sink = Sink()
        let height: CGFloat = 1200
        let root = NavigationStack { pageView(page) }
            .environment(parental)
            .environment(ImportFlowController())
            .environment(AppRouter())
            .environment(SourceSwitchCoordinator.shared)
            .environment(ArtworkLoaderProvider(container: container))
            .environment(\.modelSaveTicks, .quiet)
            .environment(\.horizontalSizeClass, .compact)
            // „Mehr“ liest sichtbare Bereiche über `appDefaults`; dieselbe Test-Suite wie für
            // `@AppStorage`, sonst entschiede der Standardspeicher des Hosts den Untertitel der Suchzeile.
            .environment(\.appDefaults, defaults)
            .defaultAppStorage(defaults)
            .modelContainer(container)
            .frame(width: width, height: height, alignment: .topLeading)
            .coordinateSpace(.named(DesignMeasure.space))
            .onPreferenceChange(DesignMeasureKey.self) { sink.frames = $0 }
            .ignoresSafeArea()
        let host = UIHostingController(rootView: root)
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "keine Fenster-Szene im Test-Host"
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        var stable = 0
        var previous: [String: CGRect]?
        for _ in 0..<125 {
            try? await Task.sleep(for: .milliseconds(40))
            host.view.layoutIfNeeded()
            let current = sink.frames
            let ready = id.map { current[$0] != nil } ?? true
            stable = (ready && current == previous) ? stable + 1 : 0
            previous = current
            if stable >= 3 { break }
        }
        window.isHidden = true
        return (sink.frames, 1 / max(host.traitCollection.displayScale, 1))
    }

    /// Rahmen des Seitentitels (Pflicht: Er muss gemeldet werden).
    private func titleFrame(_ page: Page, width: CGFloat) async throws -> (frame: CGRect, pixel: CGFloat) {
        let result = try await renderFrames(page, width: width, awaiting: LeinwandPageTitle.measureID)
        let frame = try #require(result.frames[LeinwandPageTitle.measureID], "\(page.rawValue): Titel nicht gemessen")
        return (frame, result.pixel)
    }

    @Test(arguments: [393, 626, 820, 1180] as [CGFloat])
    func theTitleStartsOnTheMarginOfTheWindowWidth(width: CGFloat) async throws {
        let margin = GridMetrics(windowWidth: width).margin
        for page in Page.titled {
            let result = try await titleFrame(page, width: width)
            #expect(
                abs(result.frame.minX - margin) <= result.pixel,
                "Breite \(width), \(page.rawValue): Titel bei \(result.frame.minX), Soll \(margin)"
            )
        }
    }

    /// Die Titelzeile ist das oberste Element des Inhalts: Sie beginnt unter der Leiste, nie darüber.
    @Test func theTitleSitsBelowTheTopEdgeOfTheContent() async throws {
        for page in Page.titled {
            let result = try await titleFrame(page, width: 393)
            #expect(result.frame.minY >= 0, "\(page.rawValue): Titel liegt über dem Inhalt (\(result.frame.minY))")
        }
    }
}

/// B-898 R7d (Hosted): Die **Suche** trägt keinen sichtbaren Seitentitel (Nutzerentscheid 2026-11-25).
/// Geprüft im **echten Navigationskontext** (`NavigationStack`, Muster `PosterGridNavigationTitleHostedTests`): Eine
/// Messmarke allein sähe einen Systemtitel in der Leiste nicht. Der Test belegt zuerst positiv, dass die Suche dargestellt
/// ist (Suchfeld der Leiste, Verlaufsabschnitt), dann, dass weder ein Großtitel noch ein gezeichneter Titel „Suchen“
/// in der Leiste steht, während der Seitenname für VoiceOver und das Rücksprung-Menü gesetzt bleibt.
///
/// **Deterministisch:** eigene `UserDefaults` für Verlauf und sichtbare Bereiche (`appDefaults`), eigener Speicher im
/// Arbeitsspeicher, `ModelSaveTickSource.quiet`; der Standardspeicher des Hosts wird weder gelesen noch beschrieben.
@Suite @MainActor struct SearchPageNavigationHostedTests {
    private final class Sink {
        var frames: [String: CGRect] = [:]
    }

    /// Was die Leiste der gehosteten Suche trägt.
    private struct Reading {
        let hasSearchField: Bool
        let pageName: String?
        let largeTitleMode: UINavigationItem.LargeTitleDisplayMode
        /// Sichtbare Beschriftungen in der Leiste, die „Suchen“ tragen (gezeichneter Titel, Klein- oder Großtitel).
        let drawnTitleLabels: [String]
        let barBottom: CGFloat
        let frames: [String: CGRect]
    }

    private func findNavigationController(in controller: UIViewController) -> UINavigationController? {
        if let nav = controller as? UINavigationController { return nav }
        for child in controller.children {
            if let found = findNavigationController(in: child) { return found }
        }
        return nil
    }

    private func visibleLabels(in view: UIView, containing text: String) -> [String] {
        var found: [String] = []
        if let label = view as? UILabel, label.text?.contains(text) == true,
           !label.isHidden, label.alpha > 0.01, label.bounds.width > 0, label.bounds.height > 0 {
            found.append(label.text ?? "")
        }
        for sub in view.subviews { found += visibleLabels(in: sub, containing: text) }
        return found
    }

    private func reading(of nav: UINavigationController, top: UIViewController, frames: [String: CGRect]) -> Reading {
        let item = top.navigationItem
        return Reading(
            hasSearchField: item.searchController != nil,
            pageName: item.title,
            largeTitleMode: item.largeTitleDisplayMode,
            drawnTitleLabels: visibleLabels(in: nav.navigationBar, containing: "Suchen"),
            barBottom: nav.navigationBar.convert(nav.navigationBar.bounds, to: nil).maxY,
            frames: frames
        )
    }

    /// Baut die Suche mit eigenem Speicher (`recents`: fester Verlauf) und liest die Leiste, sobald sie steht.
    private func readSearch(width: CGFloat, recents: [String]) async throws -> Reading {
        let suiteName = "SearchPageNavigationHostedTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        for term in recents.reversed() { RecentSearchStore.record(term, defaults) }
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let parental = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: NoPasscodeAuthenticator(), isOffered: false
        )
        await parental.load()
        let sink = Sink()
        let root = NavigationStack { SearchContent(activeSourceID: nil) }
            .environment(parental)
            .environment(ImportFlowController())
            .environment(AppRouter())
            .environment(SourceSwitchCoordinator.shared)
            .environment(ArtworkLoaderProvider(container: container))
            .environment(\.modelSaveTicks, .quiet)
            .environment(\.appDefaults, defaults)
            .environment(\.horizontalSizeClass, .compact)
            .defaultAppStorage(defaults)
            .modelContainer(container)
            .coordinateSpace(.named(DesignMeasure.space))
            .onPreferenceChange(DesignMeasureKey.self) { sink.frames = $0 }
        let host = UIHostingController(rootView: root)
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "keine Fenster-Szene im Test-Host"
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 852)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()

        var stable = 0
        var previous: Reading?
        var latest: Reading?
        for _ in 0..<150 {
            try? await Task.sleep(for: .milliseconds(40))
            host.view.layoutIfNeeded()
            guard let nav = findNavigationController(in: host), let top = nav.topViewController else { continue }
            let reading = reading(of: nav, top: top, frames: sink.frames)
            let shown = reading.hasSearchField && (recents.isEmpty || reading.frames["recent-section"] != nil)
            stable = (shown && previous.map { $0.frames == reading.frames && $0.barBottom == reading.barBottom } == true)
                ? stable + 1 : 0
            previous = reading
            latest = reading
            if stable >= 3 { break }
        }
        return try #require(latest, "Die Suche steht nicht im Navigationsstapel")
    }

    /// Die Suche ist dargestellt und trägt keinen sichtbaren Titel — mit Verlauf und mit Leerzustand.
    @Test(arguments: [(393, ["Alpha", "Beta"]), (393, []), (820, ["Alpha"])] as [(CGFloat, [String])])
    func theSearchShowsNoVisibleTitle(width: CGFloat, recents: [String]) async throws {
        let reading = try await readSearch(width: width, recents: recents)
        let label = "Breite \(width), Verlauf \(recents.count)"
        // 1. Positiv: Die Suche steht wirklich da (sonst bewiese das Folgende nichts).
        #expect(reading.hasSearchField, "\(label): kein Suchfeld in der Leiste")
        if !recents.isEmpty {
            #expect(reading.frames["recent-section"] != nil, "\(label): Verlaufsabschnitt nicht dargestellt")
        }
        #expect(reading.pageName == "Suchen", "\(label): Seitenname fehlt für VoiceOver und das Zurück-Menü")
        // 2. Kein eigener Titel im Inhalt, kein Großtitel, kein gezeichneter Titel in der Leiste.
        #expect(reading.frames[LeinwandPageTitle.measureID] == nil, "\(label): eigene Titelzeile im Inhalt")
        #expect(reading.largeTitleMode != .always, "\(label): Großtitel gewünscht (\(reading.largeTitleMode))")
        #expect(reading.drawnTitleLabels.isEmpty, "\(label): Titel in der Leiste gezeichnet: \(reading.drawnTitleLabels)")
    }

    /// Der Verlaufsabschnitt steht einen Schritt der Skala (`sectionSpacing`) unter der Leiste mit dem Suchfeld.
    @Test func theRecentSearchesSectionSitsASpacingStepBelowTheField() async throws {
        let reading = try await readSearch(width: 393, recents: ["Alpha"])
        let section = try #require(reading.frames["recent-section"], "Verlaufsabschnitt nicht dargestellt")
        let gap = section.minY - reading.barBottom
        #expect(
            abs(gap - SearchLayoutMetrics.compact.sectionSpacing) <= 1,
            "Abstand unter dem Suchfeld \(gap), Soll \(SearchLayoutMetrics.compact.sectionSpacing)"
        )
    }
}

/// Ein Gerät ohne Code: Der Jugendschutz ist in diesen Messungen nicht angeboten, der Wert wird nie gelesen.
private struct NoPasscodeAuthenticator: DeviceOwnerAuthenticating {
    func isDevicePasscodeSet() async -> Bool { false }
    func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
}

/// B-898 R8a-1: Die Logofeldklasse der Senderzeile und der Suche kommt aus der
/// **gemessenen Breite** (Grenze 520), nie aus der Size Class. Die Size Class ist dafür ausdrücklich
/// **kompakt** (auch bei 520 pt und mehr), die einzige Eingabe ist die Breite: 519 pt → 72 breit,
/// 520 pt → 96 breit. Bei Bedienungshilfe-Schrift bleibt es 48 × 48. Die Senderzeile prüft zusätzlich die
/// gemeinsame Kante von Textspalte und Trenner. Gegen den Stand vor dem Fix (Klasse aus `horizontalSizeClass`
/// bzw. dem Suchprofil) ist der 520-pt-Fall rot.
///
/// **Deterministisch:** feste Fensterbreite, keine Quelle, kein Speicher, kein Host-Zustand.
@Suite @MainActor struct LogoFieldClassHostedTests {
    private final class Sink {
        var frames: [String: CGRect] = [:]
    }

    private enum Subject {
        case channelRow, searchRow
    }

    private let sourceID = UUID()

    @ViewBuilder
    private func subject(_ kind: Subject) -> some View {
        switch kind {
        case .channelRow:
            ChannelRow(
                channel: CachedChannelSnapshot(streamID: "l1", name: "Logo Eins", kind: .live, sourceID: sourceID),
                nowNextStore: nil
            )
        case .searchRow:
            SearchLiveRow(
                channel: CachedChannel(streamID: "l1", name: "Logo Eins", kind: .live, sourceID: sourceID),
                sourceName: "Demo",
                metrics: SearchLayoutMetrics.compact.withHorizontalInset(20),
                onTap: {}
            )
        }
    }

    /// Rendert die Zeile in `width` unter einem Bildschirm, der die Klasse aus seiner Breite auflöst
    /// (`measuredLogoFieldClass`, wie `ChannelGroupScreen`), mit kompakter Size Class.
    private func frames(
        _ kind: Subject, width: CGFloat, type: DynamicTypeSize, awaiting id: String
    ) async throws -> [String: CGRect] {
        let sink = Sink()
        let height: CGFloat = 400
        let root = subject(kind)
            .environment(\.horizontalSizeClass, .compact)
            .environment(\.dynamicTypeSize, type)
            .frame(width: width, height: height, alignment: .topLeading)
            .measuredLogoFieldClass()
            .coordinateSpace(.named(DesignMeasure.space))
            .onPreferenceChange(DesignMeasureKey.self) { sink.frames = $0 }
            .ignoresSafeArea()
        let host = UIHostingController(rootView: root)
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "keine Fenster-Szene im Test-Host"
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        var stable = 0
        var previous: [String: CGRect]?
        for _ in 0..<125 {
            try? await Task.sleep(for: .milliseconds(40))
            host.view.layoutIfNeeded()
            let current = sink.frames
            let ready = current[id] != nil
            stable = (ready && current == previous) ? stable + 1 : 0
            previous = current
            if stable >= 3 { break }
        }
        window.isHidden = true
        return sink.frames
    }

    private func logoFrame(_ kind: Subject, width: CGFloat, type: DynamicTypeSize) async throws -> (logo: CGRect, text: CGRect) {
        let logoID = kind == .channelRow ? ChannelRowLogoMetrics.logoMeasureID : SearchLiveRow.logoMeasureID
        let textID = kind == .channelRow ? ChannelRowLogoMetrics.textMeasureID : SearchLiveRow.textMeasureID
        let found = try await frames(kind, width: width, type: type, awaiting: logoID)
        let logo = try #require(found[logoID], "Logo nicht gemessen")
        let text = try #require(found[textID], "Textspalte nicht gemessen")
        return (logo, text)
    }

    // MARK: - Senderzeile

    @Test(arguments: [(519.0, 72.0), (520.0, 96.0)] as [(CGFloat, CGFloat)])
    func channelRowFieldFollowsTheWidthNotTheSizeClass(width: CGFloat, expected: CGFloat) async throws {
        let measured = try await logoFrame(.channelRow, width: width, type: .large)
        #expect(measured.logo.width == expected, "Logofeld bei \(width) pt")
        // Gemeinsame Kante von Text und Trenner: Textspalte = Logofeld + Abstand = Einrückung der Trennlinie.
        let inset = ChannelRowLogoMetrics.separatorLeadingInset(
            for: .large, fieldClass: LogoFieldClass(windowWidth: width)
        )
        #expect(abs(measured.text.minX - measured.logo.minX - inset) < 0.01, "Textkante und Trenner bei \(width) pt")
        #expect(inset == expected + ChannelRowLogoMetrics.logoToText(fieldClass: LogoFieldClass(windowWidth: width)))
    }

    @Test(arguments: [519.0, 520.0] as [CGFloat])
    func channelRowKeepsTheAccessibilityExceptionAtEveryWidth(width: CGFloat) async throws {
        let measured = try await logoFrame(.channelRow, width: width, type: .accessibility3)
        #expect(measured.logo.width == 48 && measured.logo.height == 48, "48 × 48 bei \(width) pt")
        let inset = ChannelRowLogoMetrics.separatorLeadingInset(
            for: .accessibility3, fieldClass: LogoFieldClass(windowWidth: width)
        )
        #expect(abs(measured.text.minX - measured.logo.minX - inset) < 0.01, "Textkante \(measured.text) gegen Trenner-Einrückung \(inset)")
    }

    // MARK: - Suche

    @Test(arguments: [(519.0, 72.0), (520.0, 96.0)] as [(CGFloat, CGFloat)])
    func searchRowFieldFollowsTheWidthNotTheSizeClass(width: CGFloat, expected: CGFloat) async throws {
        let measured = try await logoFrame(.searchRow, width: width, type: .large)
        #expect(measured.logo.width == expected, "Logofeld der Suche bei \(width) pt")
        #expect(abs(measured.text.minX - measured.logo.minX - (expected + 16)) < 0.01, "Textkante bei \(width) pt")
    }

    @Test(arguments: [519.0, 520.0] as [CGFloat])
    func searchRowKeepsTheAccessibilityException(width: CGFloat) async throws {
        let measured = try await logoFrame(.searchRow, width: width, type: .accessibility3)
        #expect(measured.logo.width == 48 && measured.logo.height == 48, "48 × 48 bei \(width) pt")
    }
}
#endif

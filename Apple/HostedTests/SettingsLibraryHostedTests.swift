import Foundation
import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
import IPTVMetadata
@testable import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-908 P7-1 (Plan §31.8, MI1–MI8): Die Mediathek auf iPhone und iPad. Ohne eine View zu hosten: Die Regeln sind reine
/// Werte (Seitenliste, Blockliste, Schlüssel), die Zusagen über Aufbau und Bindung der Seiten prüft der Quelltext.
/// Jeder Test bindet das Lese-Tor ausdrücklich (`testOverride`) und hängt nie am Build-Wert.
@Suite @MainActor struct SettingsLibraryHostedTests {
    // MARK: - Hilfen

    private func source(_ relative: String) throws -> String {
        let apple = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: apple.appendingPathComponent(relative), encoding: .utf8)
    }

    /// Der Rumpf einer Struktur im Quelltext: ab ihrer Deklaration bis zur nächsten Deklaration auf oberster Ebene.
    private func body(of type: String, in text: String) throws -> String {
        let start = try #require(text.range(of: "struct \(type): View"))
        let rest = text[start.lowerBound...]
        let end = rest.dropFirst().range(of: "\n}\n")?.upperBound ?? rest.endIndex
        return String(rest[..<end])
    }

    private func catalog(_ language: String) throws -> Bundle {
        let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
        return try #require(Bundle(path: path))
    }

    private func translated(_ key: String, _ language: String) throws -> String {
        try catalog(language).localizedString(forKey: key, value: "\u{1}fehlt\u{1}", table: nil)
    }

    private func key(of title: LocalizedStringKey) -> String? {
        Mirror(reflecting: title).children.first { $0.label == "key" }?.value as? String
    }

    // MARK: - MI1 Übersicht

    @Test func mi1TheOverviewListsTheLibraryAfterTVProgrammeAndHasNoContentRow() async throws {
        let content = SettingsPage.pages(in: .content, parentalControlOffered: true, epgSourcesOffered: true)
        #expect(content == [.sources, .tvProgramme, .library, .search, .playback, .appearance, .storage, .parentalControl])
        #expect(key(of: SettingsPage.library.title) == "Mediathek")
        #expect(key(of: SettingsPage.search.title) == "Suche")
        #expect(SettingsPage.library.systemImage == "books.vertical")
        #expect(SettingsPage.allCases.map(\.rawValue).contains("contentOverview") == false)
        #expect(SettingsPage.allCases.map(\.rawValue).contains("homeAndSearch") == false)
        let values = SettingsOverviewValues(sourceCount: 1, appearance: .dark, posterCacheBytes: nil, version: "2.0")
        #expect(values.value(for: .library) == nil)
        #expect(values.value(for: .search) == nil)
        // Gerendert: die echte Übersicht baut genau eine Zeile je Seite (plus Titelzeile), also keine Zeile „Inhalt“ zusätzlich.
        let pages = SettingsPage.pages(in: .content, epgSourcesOffered: true) + SettingsPage.pages(in: .system, epgSourcesOffered: true)
        let hosted = try await hostPage(
            SettingsOverviewList(selection: .constant(nil), values: values, epgSourcesOffered: true),
            defaults: try isolatedDefaults("mi1"), container: try makeContainer()
        )
        defer { hosted.close() }
        let shown = await settle(hosted) { cells, _ in cells >= pages.count + 1 }
        #expect(shown.cells == pages.count + 1)
    }

    // MARK: - MI2 Lese-Tor

    @Test func mi2TheSwitchRowStandsOnlyWithAnOpenReadGate() async throws {
        let closedBlocks = TitleGroupingReadGate.$testOverride.withValue(false) { SettingsLibraryPage.blocks() }
        #expect(!closedBlocks.contains(.titleGrouping))
        // Das Tor wird je Ansicht hineingereicht; kein prozessweiter Zustand.
        // Gerendert, Tor zu: nur die vier Bereichsschalter, keine Schalterzeile „Titel“.
        let closed = try await hostPage(
            SettingsLibraryPage(readGateIsOpen: { false }), defaults: try isolatedDefaults("mi2c"), container: try makeContainer()
        )
        defer { closed.close() }
        let closedShown = await settle(closed)
        #expect(closedShown.switches.count == ContentSection.allCases.count)
        // Gerendert, Tor offen: eine Zeile und ein Schalter mehr, und er steht ganz oben.
        let open = try await hostPage(
            SettingsLibraryPage(readGateIsOpen: { true }), defaults: try isolatedDefaults("mi2o"), container: try makeContainer()
        )
        defer { open.close() }
        let openShown = await settle(open) { _, switches in switches.count == ContentSection.allCases.count + 1 }
        #expect(openShown.switches.count == ContentSection.allCases.count + 1)
        #expect(openShown.cells == closedShown.cells + 1)
    }

    // MARK: - MI3 Inhalt der Seiten

    @Test func mi3TheLibraryShowsTheMovedSectionsAndTheOldPagesLoseThem() async throws {
        #expect(SettingsLibraryPage.blocks(readGateIsOpen: true) == [.titleGrouping, .sections, .content, .home, .metadata, .ratings])
        // Gerendert: Die Mediathek trägt die vier Bereichsschalter; „Darstellung“ keinen mehr, „Suche“ nur den Suchfilter.
        let library = try await hostPage(
            SettingsLibraryPage(readGateIsOpen: { true }), defaults: try isolatedDefaults("mi3l"), container: try makeContainer()
        )
        defer { library.close() }
        let libraryShown = await settle(library) { _, switches in switches.count == ContentSection.allCases.count + 1 }
        #expect(libraryShown.switches.count == ContentSection.allCases.count + 1)
        let appearance = try await hostPage(
            SettingsAppearancePage(), defaults: try isolatedDefaults("mi3a"), container: try makeContainer()
        )
        defer { appearance.close() }
        #expect(await settle(appearance).switches.isEmpty)
        let search = try await hostPage(
            SettingsSearchPage(), defaults: try isolatedDefaults("mi3s"), container: try makeContainer()
        )
        defer { search.close() }
        #expect(await settle(search).switches.count == 1)
        // Quelltext (Reihenfolge und Zusammensetzung der Seiten, die kein Steuerelement zeigen).
        let librarySource = try body(of: "SettingsLibraryPage", in: source("iOS/SettingsLibraryPage.swift"))
        for view in ["SettingsDiscoverSection(", "SettingsTMDBSection()", "SettingsMDBListSection(isShowingPage: $isShowingMDBList)"] {
            #expect(librarySource.components(separatedBy: view).count == 2, "\(view) steht genau einmal in der Mediathek")
        }
        let pages = try source("Shared/SettingsPages.swift")
        for moved in ["SettingsDiscoverSection", "SettingsTMDBSection", "SettingsMDBListSection"] {
            #expect(!(try body(of: "SettingsAppearancePage", in: pages)).contains(moved))
            #expect(!(try body(of: "SettingsSearchPage", in: pages)).contains(moved))
        }
        #expect(!pages.contains("SettingsHomeAndSearchPage"))
    }

    // MARK: - MI4 Zeile „Inhalt“ (Verdrahtung; das Antippen belegt die Geräteprüfung)

    @Test func mi4TheContentDestinationHangsOnTheFormAndTheLibraryHasNoGate() throws {
        #expect(SettingsPage.library.gatedArea == nil)
        #expect(SettingsPage.search.gatedArea == nil)
        let library = try source("iOS/SettingsLibraryPage.swift")
        let destination = try #require(library.range(of: ".navigationDestination(isPresented: $isShowingContent)"))
        let rowStart = try #require(library.range(of: "private var contentSection"))
        #expect(destination.lowerBound < rowStart.lowerBound)
        #expect(library.contains("ContentOverviewPage(entry: .settingsTile)"))
        #expect(library.contains("isShowingContent = true"))
        #expect(!library.contains("ParentalSensitiveGateView"))
        #expect(!(try source("Shared/SettingsPages.swift")).contains("case .contentOverview"))
    }

    // MARK: - MI5 Startseite unter Sperre

    @Test func mi5TheHomeRowsStayBoundToTheLockEpoch() throws {
        let discover = try source("Shared/SettingsDiscoverSection.swift")
        #expect(discover.contains("shown(under: parentalControl.lockEpoch, neutral: .loading)"))
        #expect(try source("iOS/SettingsLibraryPage.swift").contains("SettingsDiscoverSection("))
        let first = ContentLockEpoch(scope: ContentLockScope(snapshot: .lockEverything), catalog: 1)
        let next = ContentLockEpoch(scope: ContentLockScope(snapshot: .lockEverything), catalog: 2)
        let group = ChannelGroupSummary(sourceID: UUID(), groupTitle: "Gesperrt", channelCount: 1)
        var bound = LockBound(DiscoverGroupSelectionListLoadState.idle)
        bound.start(under: first, neutral: .loading, keepingContent: DiscoverGroupSelectionListRefresh.stateWhenStarting)
        bound.finish(
            loaded: .content(groups: [group]), captured: first, under: first, neutral: .loading,
            merge: { DiscoverGroupSelectionListRefresh.stateWhenFinishing(loaded: $0, current: $1) }
        )
        #expect(bound.shown(under: next, neutral: .loading) == .loading)
    }

    // MARK: - MI6 Schlüssel

    @Test func mi6TheKeysOfTheMovedSettingsStayLiteral() {
        #expect(TitleGroupingUserSetting.key == "titleGroupingEnabled")
        #expect(ContentSectionVisibility.revisionKey == "contentSectionVisibilityRevision")
        #expect(ContentSectionVisibility.storageKey == "contentSectionsHidden")
        #expect(HeroGroupSelectionPersistence.revisionKey == "heroGroupSelectionRevision")
        #expect(DiscoverGroupSelectionPersistence.revisionKey == "discoverGroupSelectionRevision")
        #expect(AdultSearchFilterSetting.key == "searchExcludesAdultContent")
        #expect(ActiveSourceStore.defaultsKey == "activeSourceID")
        #expect(MDBListKeyConfiguration.keyGenerationKey == "mdblistKeyGeneration")
    }

    // MARK: - MI7 Der Schalter schreibt nur seinen Schlüssel

    @Test func mi7TheRealSwitchChangesOnlyItsDefaultsKeyAndLeavesStoredRowsUntouched() async throws {
        // P7-4: Der Schalter schreibt über `TitleGroupingUserSetting.setEnabled` in die Standard-Defaults (dort zählt die Wechsel-Epoche);
        // der Test stellt den vorigen Wert wieder her.
        let defaults = UserDefaults.standard
        let previousSwitch = defaults.object(forKey: TitleGroupingUserSetting.key) as? Bool
        defer { if let previousSwitch { TitleGroupingUserSetting.setEnabled(previousSwitch) } else { TitleGroupingUserSetting.reset() } }
        TitleGroupingUserSetting.reset()
        let container = try makeContainer()
        let context = ModelContext(container)
        let sourceID = UUID()
        // Beide Zeilen tragen eine Titelkennung und weitere Werte, damit auch ein Löschen oder Setzen einzelner Felder auffällt.
        let progress = WatchProgress(
            streamID: "42", sourceID: sourceID, kind: .vod, positionSeconds: 12, durationSeconds: 100,
            displayTitle: "Probefilm", containerExtension: "mp4"
        )
        progress.titleKey = "film:probefilm"
        let favorite = FavoriteChannel(channelStreamID: "42", sourceID: sourceID, kind: .vod, sortIndex: 3, seriesKey: "k", seriesGroupTitle: "g")
        favorite.titleKey = "film:probefilm"
        context.insert(progress)
        context.insert(favorite)
        try context.save()
        func rows() throws -> String { try storedRowsFingerprint(of: container) }
        let before = try rows()
        let hosted = try await hostPage(SettingsLibraryPage(readGateIsOpen: { true }), defaults: defaults, container: container)
        defer { hosted.close() }
        let shown = await settle(hosted) { _, switches in switches.count == ContentSection.allCases.count + 1 }
        // Die Schalterzeile „Titel“ steht über den Bereichsschaltern.
        let toggle = try #require(shown.switches.first, "Schalterzeile nicht gefunden")
        #expect(toggle.isOn, "ab Werk an")
        let keysBefore = Set(defaults.dictionaryRepresentation().keys)
        for target in [false, true] {
            toggle.setOn(target, animated: false)
            toggle.sendActions(for: .valueChanged)
            // Die Bindung schreibt in den Speicher, den die Ansicht verwendet.
            for _ in 0..<50 where defaults.object(forKey: TitleGroupingUserSetting.key) as? Bool != target {
                try? await Task.sleep(for: .milliseconds(20))
            }
            #expect(defaults.object(forKey: TitleGroupingUserSetting.key) as? Bool == target)
            #expect(TitleGroupingUserSetting.isEnabled(in: defaults) == target)
            #expect(try rows() == before, "gespeicherte Zeilen nach dem Umschalten auf \(target)")
            #expect(Set(defaults.dictionaryRepresentation().keys).subtracting(keysBefore) == [TitleGroupingUserSetting.key])
        }
        // Ergänzend im Quelltext: kein weiterer Schreiber an der Schalterzeile.
        let section = try source("Shared/SettingsTitleGroupingSection.swift")
        for forbidden in ["onChange", "modelContext", "ModelContext", "Repository", "@Query", ".task"] {
            #expect(!section.contains(forbidden), "Schalterzeile enthält \(forbidden)")
        }
    }

    // MARK: - MI8 Texte

    @Test func mi8TextsExistInBothLanguagesAndThePathHintNamesTheLibrary() throws {
        let footer = "Fassungen desselben Films oder derselben Serie erscheinen einmal. Die Fassung wählst du auf der Detailseite. Gilt nur auf diesem Gerät."
        let expected: [(String, String)] = [
            ("Mediathek", "Library"), ("Titel", "Titles"), ("Doppelte Titel zusammenfassen", "Combine duplicate titles"),
            (footer, "Versions of the same film or series appear once. You choose the version on the detail page. Applies to this device only."),
            ("Einblenden unter Einstellungen › Mediathek › Bereiche", "Show again under Settings › Library › Sections")
        ]
        for (de, en) in expected {
            #expect(try translated(de, "de") == de)
            #expect(try translated(de, "en") == en)
        }
        #expect(try source("Shared/HomeScreen+ContentSections.swift").contains("\"Einblenden unter Einstellungen › Mediathek › Bereiche\""))
        let hint = "Der Bereich %@ ist auf diesem Gerät ausgeblendet. Einblenden unter Einstellungen › Mediathek › Bereiche."
        #expect(try translated(hint, "de") == hint)
        #expect(try translated(hint, "en").contains("Library › Sections"))
        // Die alten Überschriften verschwinden aus dem Katalog; die Zeile „Inhalt“ und „Suche“ gab es schon.
        #expect(try translated("Startseite & Suche", "de") == "\u{1}fehlt\u{1}")
    }
}

/// Ein Gerät ohne Code: Der Jugendschutz ist in diesen Seiten nicht angeboten.
private struct NoPasscodeLibraryAuthenticator: DeviceOwnerAuthenticating {
    func isDevicePasscodeSet() async -> Bool { false }
    func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
}

// MARK: - Echtes Rendern

private extension SettingsLibraryHostedTests {
    /// Eine gehostete Seite samt Fenster; `close()` räumt das Fenster ab.
    private struct Hosted {
        let window: UIWindow
        let host: UIViewController
        func close() { window.isHidden = true }
    }

    /// Hostet `page` im App-Testkontext (In-Memory-Container, eigene Defaults als Standardspeicher der Ansicht) in
    /// einem hohen Fenster, damit auch faule Listen ihre Zeilen bauen.
    private func hostPage<Page: View>(
        _ page: Page, defaults: UserDefaults, container: ModelContainer
    ) async throws -> Hosted {
        let parental = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: NoPasscodeLibraryAuthenticator(), isOffered: false
        )
        await parental.load()
        let root = NavigationStack { page }
            .environment(parental)
            .environment(ImportFlowController())
            .environment(AppRouter())
            .environment(SourceSwitchCoordinator.shared)
            .environment(ArtworkLoaderProvider(container: container))
            .environment(\.modelSaveTicks, .quiet)
            .environment(\.horizontalSizeClass, .compact)
            .environment(\.appDefaults, defaults)
            .defaultAppStorage(defaults)
            .modelContainer(container)
            .frame(width: 393, height: 2_400, alignment: .topLeading)
            .ignoresSafeArea()
        let host = UIHostingController(rootView: root)
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first, "keine Fenster-Szene im Test-Host"
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 2_400)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        return Hosted(window: window, host: host)
    }

    /// Je Modelltyp Anzahl, Identität und ALLE gespeicherten Werte, nach Identität sortiert.
    func storedRowsFingerprint(of container: ModelContainer) throws -> String {
        let reader = ModelContext(container)
        let progressRows = try reader.fetch(FetchDescriptor<WatchProgress>()).map { row in
            [
                "id=\(row.id)", "stream=\(row.streamID)", "pos=\(row.positionSeconds)", "dur=\(row.durationSeconds)",
                "upd=\(row.updatedAt.timeIntervalSince1970)", "src=\(String(describing: row.sourceID))", "kind=\(row.kindRawValue)",
                "profile=\(String(describing: row.profileID))", "fin=\(row.finished)", "hid=\(row.hiddenFromContinueWatching)",
                "title=\(String(describing: row.displayTitle))", "series=\(String(describing: row.episodeSeriesTitle))",
                "ext=\(String(describing: row.containerExtension))", "key=\(String(describing: row.titleKey))",
                "season=\(String(describing: row.seasonNumber))", "episode=\(String(describing: row.episodeNumber))",
                "parent=\(String(describing: row.parentSeriesStreamID))"
            ].joined(separator: "|")
        }.sorted()
        let favoriteRows = try reader.fetch(FetchDescriptor<FavoriteChannel>()).map { row in
            [
                "id=\(row.id)", "stream=\(row.channelStreamID)", "src=\(String(describing: row.sourceID))", "kind=\(row.kindRawValue)",
                "sort=\(row.sortIndex)", "added=\(row.addedAt.timeIntervalSince1970)", "seriesKey=\(String(describing: row.seriesKey))",
                "group=\(String(describing: row.seriesGroupTitle))", "migrated=\(String(describing: row.migratedFromStreamID))",
                "profile=\(String(describing: row.profileID))", "key=\(String(describing: row.titleKey))"
            ].joined(separator: "|")
        }.sorted()
        return "W\(progressRows.count):" + progressRows.joined(separator: ";") + "#F\(favoriteRows.count):" + favoriteRows.joined(separator: ";")
    }

    /// Alle Ansichten und Bedienungshilfe-Elemente der gehosteten Seite, rekursiv und **jedes Objekt genau einmal**: Ab
    /// iOS 27.2 ist dieselbe Listenzelle auch über die Bedienungshilfe ihrer Liste erreichbar, also auf drei Wegen.
    private func objects(in root: NSObject) -> [NSObject] {
        var seen: Set<ObjectIdentifier> = []
        var found: [NSObject] = []
        func visit(_ object: NSObject, depth: Int) {
            guard depth < 40, seen.insert(ObjectIdentifier(object)).inserted else { return }
            found.append(object)
            if let view = object as? UIView {
                for sub in view.subviews { visit(sub, depth: depth + 1) }
            }
            if let elements = object.accessibilityElements as? [NSObject] {
                for element in elements { visit(element, depth: depth + 1) }
            }
            let count = object.accessibilityElementCount()
            if count != NSNotFound, count > 0, count < 200 {
                for index in 0..<count {
                    if let element = object.accessibilityElement(at: index) as? NSObject { visit(element, depth: depth + 1) }
                }
            }
        }
        visit(root, depth: 0)
        return found
    }

    /// Zeichnet die Seite, bis die Zahl ihrer Listenzeilen stillsteht (faule Liste, Messung in Fenstergröße), und liefert
    /// Zeilen und Schalter. Der Zugang geht über die echten Zellen und `UISwitch`-Steuerelemente der gehosteten Seite;
    /// SwiftUI legt Text hier nicht als Bedienungshilfe-Beschriftung offen.
    private func settle(
        _ hosted: Hosted, until condition: (_ cells: Int, _ switches: [UISwitch]) -> Bool = { cells, _ in cells > 0 }
    ) async -> (cells: Int, switches: [UISwitch]) {
        var snapshot: (cells: Int, switches: [UISwitch]) = (0, [])
        var stable = 0
        for _ in 0..<125 {
            hosted.host.view.layoutIfNeeded()
            let all = objects(in: hosted.host.view)
            let next = (all.filter { String(describing: type(of: $0)) == "ListCollectionViewCell" }.count, topDown(all.compactMap { $0 as? UISwitch }))
            stable = (next.0 == snapshot.cells && next.1.count == snapshot.switches.count && condition(next.0, next.1)) ? stable + 1 : 0
            snapshot = next
            if stable >= 5 { break }
            try? await Task.sleep(for: .milliseconds(40))
        }
        return snapshot
    }

    private func topDown(_ switches: [UISwitch]) -> [UISwitch] {
        switches.sorted { $0.convert($0.bounds, to: nil).minY < $1.convert($1.bounds, to: nil).minY }
    }

    private func makeContainer() throws -> ModelContainer {
        try ModelContainerFactory.makeInMemoryContainer()
    }

    private func isolatedDefaults(_ name: String) throws -> UserDefaults {
        let suite = "SettingsLibraryHostedTests.\(name).\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }
}

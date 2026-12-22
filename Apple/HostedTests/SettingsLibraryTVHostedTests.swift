import Foundation
import SwiftUI
import Testing
@testable import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-908 P7-2 (Plan §31.8, MT1–MT10): Die Mediathek auf dem Apple TV. Die tvOS-Views liegen nicht im iOS-Host; geprüft
/// werden deshalb die reinen Regeln in `Apple/Shared` (Bereichsliste, Blockliste, Ziele) und die Zusagen über Aufbau
/// und Bindung der Dateien im Quelltext. Fokus und Push zeigt `SettingsLibraryFocusUITests` im tvOS-Simulator.
/// Jeder Test reicht das Lese-Tor ausdrücklich als Wert hinein und hängt nie am Build-Wert.
@Suite @MainActor struct SettingsLibraryTVHostedTests {
    // MARK: - Hilfen

    private func source(_ relative: String) throws -> String {
        let apple = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: apple.appendingPathComponent(relative), encoding: .utf8)
    }

    private func key(of title: LocalizedStringKey) -> String? {
        Mirror(reflecting: title).children.first { $0.label == "key" }?.value as? String
    }

    private func translated(_ key: String, _ language: String) throws -> String {
        let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
        let bundle = try #require(Bundle(path: path))
        return bundle.localizedString(forKey: key, value: "\u{1}fehlt\u{1}", table: nil)
    }

    /// Der Rumpf der Zuweisung `case <name>:` im Quelltext: bis zum nächsten `case` auf gleicher Einrückung.
    private func branch(_ name: String, in text: String) throws -> String {
        let start = try #require(text.range(of: "case .\(name):"))
        let rest = text[start.upperBound...]
        let end = rest.range(of: "\n        case .")?.lowerBound ?? rest.endIndex
        return String(rest[..<end])
    }

    // MARK: - MT1 Bereichsliste

    @Test func mt1TheRailOffersTheLibraryInsteadOfMetadataAndHasNoContentArea() {
        for epg in [false, true] {
            let areas = SettingsArea.offered(parentalControlOffered: true, epgSourcesOffered: epg)
            let expected: [SettingsArea] = [.sources] + (epg ? [.tvProgramme] : [])
                + [.library, .search, .playback, .appearance, .iCloud, .parentalControl, .about, .reset]
            #expect(areas == expected)
        }
        let names = SettingsArea.allCases.map { "\($0)" }
        #expect(!names.contains("metadata") && !names.contains("content"))
        #expect(key(of: SettingsArea.library.title) == "Mediathek")
        #expect(TVSettingsRoute.libraryMetadata.sensitiveArea == nil)
    }

    // MARK: - MT2 Lese-Tor

    @Test func mt2TheSwitchCardStandsOnlyWithAnOpenReadGate() throws {
        let sourceID = UUID()
        #expect(!TVSettingsLibraryRules.blocks(readGateIsOpen: false, activeSourceID: sourceID).contains(.titleGrouping))
        let open = TVSettingsLibraryRules.blocks(readGateIsOpen: true, activeSourceID: sourceID)
        #expect(open == [.titleGrouping, .sections, .content, .home(sourceID), .metadata])
        #expect(Array(open.dropFirst()) == TVSettingsLibraryRules.blocks(readGateIsOpen: false, activeSourceID: sourceID))
        // Das Pane fragt das Tor bei jedem Zeichnen frisch und friert es nie in `@State` ein.
        let pane = try source("tvOS/Settings/TVSettingsLibraryPane.swift")
        #expect(pane.contains("var readGateIsOpen: () -> Bool = { TitleGroupingReadGate.snapshot.isOpen }"))
        #expect(pane.contains("readGateIsOpen: readGateIsOpen()"))
    }

    // MARK: - MT3 aktive Quelle

    @Test func mt3WithoutAnActiveSourceThereIsNoHomeRowAndASwitchMovesTheRow() throws {
        let first = UUID(), second = UUID()
        #expect(!TVSettingsLibraryRules.blocks(readGateIsOpen: true, activeSourceID: nil).contains { $0.route.map(isSourceDetail) == true })
        #expect(TVSettingsLibraryRules.blocks(readGateIsOpen: true, activeSourceID: nil) == [.titleGrouping, .sections, .content, .metadata])
        // Quellenwechsel bei offener Mediathek: Die Zeile führt auf die neue Quelle.
        let routes = [first, second].map { TVSettingsLibraryRules.blocks(readGateIsOpen: false, activeSourceID: $0)[2].route }
        #expect(routes == [.sourceDetail(first), .sourceDetail(second)])
        // Quelltext: frisch je Zeichnen aus Wahl und Koordinator; nirgends in `@State` gemerkt, kein Ersatzwert.
        let pane = try source("tvOS/Settings/TVSettingsLibraryPane.swift")
        #expect(pane.contains("sourceSwitchCoordinator.effectiveSourceID(committedSourceID: committed)"))
        #expect(pane.contains("TVSettingsLibraryRules.activeSourceID("))
        #expect(!pane.contains("@State private var activeSource"))
        #expect(!pane.contains("ActiveSourceResolver"))
    }

    /// Nach einem gescheiterten Wechsel meldet der Koordinator absichtlich keine wirksame Quelle, obwohl Quellen
    /// vorhanden sind: Dann fehlt die Zeile, es springt keine Ersatzquelle (die älteste) ein.
    @Test func mt3bTheActiveSourceIsExactlyTheEffectiveOneAndNeverAReplacement() {
        let a = UUID(), b = UUID()
        #expect(TVSettingsLibraryRules.activeSourceID(effective: nil, existing: [a, b]) == nil)
        #expect(TVSettingsLibraryRules.activeSourceID(effective: UUID(), existing: [a, b]) == nil)
        #expect(TVSettingsLibraryRules.activeSourceID(effective: b, existing: [a, b]) == b)
        #expect(TVSettingsLibraryRules.activeSourceID(effective: a, existing: []) == nil)
    }

    private func isSourceDetail(_ route: TVSettingsRoute) -> Bool {
        if case .sourceDetail = route { true } else { false }
    }

    // MARK: - MT4 Startseite-Zeile

    @Test func mt4TheHomeRowPushesTheSourceDetailWhichStaysBehindTheSourcesGate() {
        let sourceID = UUID()
        #expect(TVSettingsLibraryRules.Block.home(sourceID).route == .sourceDetail(sourceID))
        #expect(TVSettingsRoute.sourceDetail(sourceID).sensitiveArea == .sourceManagement)
    }

    // MARK: - MT5 Inhalt-Zeile

    @Test func mt5TheContentRowPushesTheContentPageAndBothEntriesBehaveTheSame() throws {
        #expect(TVSettingsLibraryRules.Block.content.route == .contentOverview)
        #expect(TVSettingsRoute.contentOverview.sensitiveArea == nil)
        // Vertrag: Die Route baut den Einstieg `.parentalControl`; er verhält sich wie die frühere Kachel.
        let suite = "mt5.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(ContentOverviewEntry.parentalControl.initialKind(defaults: defaults)
                == ContentOverviewEntry.settingsTile.initialKind(defaults: defaults))
        let split = try source("tvOS/Settings/TVSettingsSplitView.swift")
        #expect(split.contains("entry: .parentalControl, placement: .fullScreen"))
    }

    // MARK: - MT6 Schalter schreibt nur Defaults

    @Test func mt6TheSwitchWritesOnlyItsDefaultsKey() throws {
        #expect(TitleGroupingUserSetting.key == "titleGroupingEnabled")
        let card = try source("tvOS/Settings/TVSettingsTitleGroupingCard.swift")
        #expect(card.contains("@AppStorage(TitleGroupingUserSetting.key)"))
        #expect(card.contains("TitleGroupingUserSetting.setEnabled(") && !card.contains("isOn.toggle()"), "geschrieben wird nur über den Setter")
        for forbidden in ["onChange", "modelContext", "ModelContext", "Repository", "@Query", ".task"] {
            #expect(!card.contains(forbidden), "Schalterkarte enthält \(forbidden)")
        }
    }

    // MARK: - MT7 keine eigene Ladelogik

    @Test func mt7TheLibraryReadsNothingFromCatalogOrSelection() throws {
        let pane = try source("tvOS/Settings/TVSettingsLibraryPane.swift")
        // Einzige Abfrage ist die Quellenliste für die aktive Quelle (wie im Quellen-Pane).
        #expect(pane.components(separatedBy: "@Query").count == 2)
        #expect(pane.contains("@Query(sort: [SortDescriptor(\\Source.createdAt)]) private var sources: [Source]"))
        for forbidden in [
            "Channel", "WatchProgress", "Repository", "FetchDescriptor", "modelContext", "ModelContext", ".task",
            "ContentOverview", "DiscoverGroup", "ChannelCategory", "LockBound", "SourceSnapshot", "discoverVOD", "discoverSeries"
        ] {
            #expect(!pane.contains(forbidden), "Mediathek-Pane enthält \(forbidden)")
        }
    }

    // MARK: - MT8 Rail-Chip

    @Test func mt8TheRailChipOfTheLibraryIsNone() throws {
        let rail = try source("tvOS/Settings/TVSettingsRail.swift")
        let chip = try branch("library", in: rail)
        #expect(chip.contains(".none"))
        #expect(!chip.contains(".toggle") && !chip.contains(".text(") && !chip.contains(".counter"))
        // Ein Chip ohne Wert ist für VoiceOver ein leerer Wert: Die Zeile liest ihren Wert aus `chipText` (`.none` ist
        // `nil`); den leeren VoiceOver-Wert belegt UT-M am laufenden Gerät.
        #expect(rail.contains(".accessibilityValue(value.chipText"))
        #expect(rail.contains("case .none: nil"))
    }

    // MARK: - MT9 gesperrte Kategorien

    @Test func mt9TheLibraryNeverShowsCategoryNamesOrLockStateInRowsOrVoiceOverValues() throws {
        let pane = try source("tvOS/Settings/TVSettingsLibraryPane.swift")
        for forbidden in ["accessibilityValue", "accessibilityHint", "localizedTitle", "ParentalControlModel", "lockedCategor"] {
            #expect(!pane.contains(forbidden), "Mediathek-Pane enthält \(forbidden)")
        }
        // Die Zeilen tragen feste Titel; der Chevron ist für VoiceOver ausgeblendet.
        for title in ["row(\"Inhalt\"", "row(\"Startseite der aktiven Quelle\"", "row(\"Metadaten\""] {
            #expect(pane.contains(title))
        }
        #expect(pane.contains("Image(systemName: \"chevron.right\")"))
        #expect(pane.contains(".accessibilityHidden(true)"))
    }

    // MARK: - MT10 Metadaten-Unterseite

    @Test func mt10TheMetadataRowShowsTheUnchangedPane() throws {
        #expect(TVSettingsLibraryRules.Block.metadata.route == .libraryMetadata)
        let split = try source("tvOS/Settings/TVSettingsSplitView.swift")
        let destination = try #require(split.range(of: "case .libraryMetadata:"))
        #expect(split[destination.upperBound...].prefix(600).contains("TVSettingsTMDBPane(navigate: { push($0) })"))
        // Das Pane trägt weiter MDBList-Karte, TMDB-Logo und Adresszeile (Quellenhinweis, QR-Code).
        let pane = try source("tvOS/Settings/TVSettingsTMDBPane.swift")
        // Typnamen zusammengesetzt: Die Quelltext-Wächter zählen jedes wörtliche
        // Vorkommen unter Apple/ als Nutzung; der Test soll dort nicht als zweite Fundstelle erscheinen.
        let parts = ["TVSettings" + "MDBListCard", "TMDB" + "LogoView(", "TMDB" + "AddressLine()"]
        for part in parts {
            #expect(pane.contains(part), "Metadaten-Pane enthält \(part)")
        }
        // Texte des Panes wie bisher (Rail-Zeile „Metadaten“ gab es schon): Tabellen beider Sprachen.
        #expect(try translated("Metadaten", "de") == "Metadaten")
        #expect(try translated("Metadaten", "en") == "Metadata")
        let rows = TMDBSettingsPresentation(notice: nil).rows(for: .tv)
        #expect(rows.count == 2)
    }

    // MARK: - Texte und Umzug

    @Test func textsExistInBothLanguagesAndThePathHintNamesTheLibrary() throws {
        let footer = "Fassungen desselben Films oder derselben Serie erscheinen einmal. "
            + "Die Fassung wählst du auf der Detailseite. Gilt nur auf diesem Apple TV."
        let expected: [(String, String)] = [
            ("Startseite der aktiven Quelle", "Home of the active source"),
            (footer, "Versions of the same film or series appear once. You choose the version on the detail page. Applies to this Apple TV only."),
            ("Mediathek", "Library"), ("Titel", "Titles"), ("Inhalt", "Content")
        ]
        for (de, en) in expected {
            #expect(try translated(de, "de") == de)
            #expect(try translated(de, "en") == en)
        }
        let screen = try source("tvOS/ContentOverview/TVContentOverviewScreen.swift")
        #expect(screen.contains("Einblenden unter Einstellungen › Mediathek › Bereiche."))
        #expect(!screen.contains("Darstellung › Bereiche"))
        // Der alte Schlüssel hat keinen Aufrufer mehr und ist aus dem Katalog entfernt.
        let old = "Der Bereich %@ ist auf diesem Gerät ausgeblendet. Einblenden unter Einstellungen › Darstellung › Bereiche."
        #expect(try translated(old, "de") == "\u{1}fehlt\u{1}")
    }

    @Test func theSectionsCardMovedOutOfAppearanceIntoTheLibrary() throws {
        let appearance = try source("tvOS/Settings/TVSettingsAppearancePane.swift")
        #expect(!appearance.contains("TVSettingsSectionsVisibilityCard()"))
        let pane = try source("tvOS/Settings/TVSettingsLibraryPane.swift")
        #expect(pane.components(separatedBy: "TVSettingsSectionsVisibilityCard()").count == 2)
    }
}

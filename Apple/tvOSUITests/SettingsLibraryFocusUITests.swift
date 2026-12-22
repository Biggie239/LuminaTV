import XCTest

/// **UT-M (B-908 P7-2, Plan §31.8): Fokuswege der Mediathek auf dem Apple TV.**
///
/// Rail → „Mediathek“ → rechts ins Pane → abwärts bis zu den drei Zeilen. Je Zeile Push und Menü-Taste: Der Fokus kehrt
/// auf die **auslösende Zeile** zurück. Im Metadaten-Push muss der Quellenhinweis sichtbar sein.
///
/// Prüfstand wie `EPGSourcesFocusUITests` (`-UITestTVEPGSources closed`): die echte `TVSettingsSplitView` über einem
/// In-Memory-Container mit der Quelle „Demo Playlist“; der Prüfstand setzt sie ausdrücklich als aktive Quelle. Das
/// Lese-Tor binden die Tests selbst über das Startargument `-debugTitleGroupingReadGate` (nie der Build-Wert): zu im
/// Rundgang (die Karte „Titel“ fehlt), auf in `testTitelKarteStehtBeiOffenemTor`. Jeder Schritt protokolliert eine Zeile
/// „FOKUS: …“.
@MainActor
final class SettingsLibraryFocusUITests: XCTestCase {
    private lazy var app = XCUIApplication()
    private let remote = XCUIRemote.shared

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func button(_ label: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    private func waitForFocus(_ element: XCUIElement, timeout: TimeInterval = 6) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists && element.hasFocus { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return element.exists && element.hasFocus
    }

    private func log(_ step: String) {
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        print("FOKUS: UT-M \(step) → \(focused.exists ? "„\(focused.label)“" : "(nichts)")")
    }

    /// Geht mit „abwärts“, bis `target` den Fokus trägt (höchstens `maxSteps` Schritte).
    private func moveDown(to target: XCUIElement, maxSteps: Int = 10) {
        for _ in 0..<maxSteps where !target.hasFocus {
            remote.press(.down)
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        }
        XCTAssertTrue(waitForFocus(target), "Fokus auf „\(target.label)“")
    }

    /// Zeile wählen, Ziel erscheint, Menü-Taste, Fokus zurück auf die Zeile.
    private func pushAndReturn(row: XCUIElement, destination: XCUIElement, name: String) {
        XCTAssertTrue(waitForFocus(row), "\(name): Fokus auf der Zeile")
        remote.press(.select)
        XCTAssertTrue(destination.waitForExistence(timeout: 20), "\(name): Ziel erscheint")
        log("\(name) Ziel")
        remote.press(.menu)
        XCTAssertTrue(waitForFocus(row, timeout: 10), "\(name): Fokus kehrt auf die auslösende Zeile zurück")
        log("\(name) zurück")
    }

    private func launch(readGate: String) {
        app.launchArguments = [
            "-AppleLanguages", "(de)", "-AppleLocale", "de_DE", "-UITestTVEPGSources", "closed", "-UITestAppearance", "light",
            "-debugTitleGroupingReadGate", readGate, "-debugTitleGroupingWriteGate", "NO"
        ]
        app.launch()
    }

    /// Lese-Tor ausdrücklich offen: Die Karte „Titel“ steht da und trägt den ersten Fokus des Panes.
    func testTitelKarteStehtBeiOffenemTor() {
        launch(readGate: "YES")
        let rail = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Mediathek'")).firstMatch
        XCTAssertTrue(rail.waitForExistence(timeout: 30))
        if !rail.hasFocus { remote.press(.down) }
        XCTAssertTrue(waitForFocus(rail))
        remote.press(.select)
        remote.press(.right)
        // Schalter-Merkmal: Das Element kann als Schalter statt als Knopf erscheinen, deshalb jede Art.
        let card = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Doppelte Titel zusammenfassen'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "Die Karte „Titel“ steht da")
        log("Titelkarte vor Fokusprüfung")
        XCTAssertTrue(waitForFocus(card), "Die Karte „Titel“ trägt den ersten Fokus")
        log("Titelkarte offen")
    }

    func testMediathekRowsPushAndFocusReturnsToTheTriggeringRow() {
        launch(readGate: "NO")

        // Rail: „Mediathek“ steht an der Stelle von „Metadaten“, „Inhalt“ und „Metadaten“ fehlen dort.
        let rail = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Mediathek'")).firstMatch
        XCTAssertTrue(rail.waitForExistence(timeout: 30), "„Mediathek“ steht in der Rail")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Metadaten'")).firstMatch.exists, "Kein Rail-Bereich „Metadaten“")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Inhalt'")).firstMatch.exists, "Kein Rail-Bereich „Inhalt“")
        XCTAssertEqual((rail.value as? String) ?? "", "", "Rail-Chip ohne Wert")
        if !rail.hasFocus { remote.press(.down) }
        XCTAssertTrue(waitForFocus(rail), "Fokus auf dem Rail-Eintrag „Mediathek“")
        remote.press(.select)
        log("Rail: Mediathek gewählt")

        // Rechts ins Pane: bei zugem Tor steht keine Karte „Titel“ da; erst die Karte „Bereiche“, abwärts bis zur Zeile „Inhalt“.
        remote.press(.right)
        XCTAssertFalse(
            app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Doppelte Titel zusammenfassen'")).firstMatch.exists, "Bei zugem Lese-Tor keine Karte „Titel“"
        )
        let content = button("Inhalt")
        moveDown(to: content)
        log("Pane: Inhalt")
        pushAndReturn(row: content, destination: app.staticTexts["Inhalt"].firstMatch, name: "Inhalt")

        // Weiter abwärts auf „Startseite der aktiven Quelle“ (Quelle „Demo Playlist“ ist aktiv).
        let home = button("Startseite der aktiven Quelle")
        moveDown(to: home)
        pushAndReturn(row: home, destination: app.staticTexts["Demo Playlist"].firstMatch, name: "Startseite")

        // „Metadaten ›“: Unterseite mit Quellenhinweis.
        let metadata = button("Metadaten")
        moveDown(to: metadata)
        remote.press(.select)
        let notice = app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Dieses Produkt nutzt TMDB und die TMDB-APIs")
        ).firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 20), "Quellenhinweis ist im Metadaten-Push sichtbar")
        log("Metadaten Ziel")
        remote.press(.menu)
        XCTAssertTrue(waitForFocus(metadata, timeout: 10), "Metadaten: Fokus kehrt auf die auslösende Zeile zurück")
        log("Metadaten zurück")
    }
}

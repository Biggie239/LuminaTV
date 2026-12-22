import XCTest

/// B-981: Nach einem Besuch in einer gescrollten Kategorie steht die Tab-Leiste wieder da und ist mit „Hoch" erreichbar.
///
/// **Läuft gegen die echte App mit der Online-Demo-Playlist** (`-LuminaTestData demo`, nur DEBUG und Simulator, B-874):
/// Der Fehler entsteht erst aus Tab-Leiste, Navigationsstapel und echter Kategorienseite zusammen. Ohne Netz wird der Test
/// übersprungen. Jeder Schritt landet als Zeile „FOKUS: …" im Protokoll.
@MainActor
final class TabBarReturnUITests: XCTestCase {
    private lazy var app = XCUIApplication()
    private let remote = XCUIRemote.shared

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testLeisteKommtNachFilmkategorieZurueck() throws {
        try visitCategoryAndReturn(tabLabel: "Filme")
    }

    func testLeisteKommtNachLiveKategorieZurueck() throws {
        try visitCategoryAndReturn(tabLabel: "Live-TV")
    }

    private func visitCategoryAndReturn(tabLabel: String) throws {
        let tab = try launchAndFocus(tabLabel: tabLabel)

        // Aus der Leiste abwärts bis auf die erste Kategorienkarte („…, 15 Einträge").
        press(.down, until: "erste Kategorie") { self.focusedLabel.contains("Einträge") }
        let category = focusedLabel
        remote.press(.select)
        XCTAssertTrue(wait { !self.focusedLabel.isEmpty && self.focusedLabel != category }, "Kategorie öffnet sich")
        log("Auswahl")

        press(.down, until: "Leiste aus dem Bild gescrollt") { tab.frame.maxY <= 0 }
        remote.press(.menu)
        XCTAssertTrue(wait { self.focusedLabel == category }, "Zurück auf der auslösenden Kategorie")
        log("Zurück")

        press(.up, until: "Tab „\(tabLabel)“") { tab.hasFocus }
        XCTAssertTrue(wait { tab.frame.minY > 0 }, "Die Leiste steht im Bild: \(tab.frame)")
    }

    private func launchAndFocus(tabLabel: String) throws -> XCUIElement {
        app.launchArguments = ["-LuminaTestData", "demo", "-AppleLanguages", "(de)", "-AppleLocale", "de_DE"]
        app.launch()
        let tab = app.tabBars.buttons[tabLabel]
        XCTAssertTrue(tab.waitForExistence(timeout: 30), "Tab-Leiste erscheint")
        // Beim ersten Start importiert die App die Demo-Playlist und zeigt am Ende „Schließen".
        let close = app.buttons["Schließen"]
        let isReady = wait(timeout: 120) {
            if close.exists, close.hasFocus { self.remote.press(.select) }
            return self.app.tabBars.buttons.allElementsBoundByIndex.contains { $0.hasFocus }
        }
        if !isReady {
            // Zustand positiv bestimmen (Muster `AddSourceFlowUITests`): Stehen Demo-Inhalte auf der Startseite, ist der
            // fehlende Tab-Fokus ein Fehler und kein Grund zum Überspringen.
            let stagePlay = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Abspielen'")).firstMatch
            XCTAssertFalse(stagePlay.exists, "Demo-Inhalte sind da, aber kein Tab trägt den Fokus")
            throw XCTSkip("Demo-Playlist nicht geladen (Netz?)")
        }
        press(.right, until: "Tab „\(tabLabel)“") { tab.hasFocus }
        // Der Inhalt wechselt erst kurz nach dem Fokus. Die Demo-Kategorie heißt wie der Tab („Filme, 15 Einträge").
        let category = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS 'Eintr'", tabLabel))
        XCTAssertTrue(category.firstMatch.waitForExistence(timeout: 20), "Kategorienseite „\(tabLabel)“ steht")
        return tab
    }

    // MARK: - Hilfen

    private var focusedLabel: String {
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        return focused.exists ? focused.label : ""
    }

    /// Drückt `button`, bis `isDone` gilt (höchstens sechsmal), und protokolliert jeden Schritt.
    private func press(_ button: XCUIRemote.Button, until goal: String, _ isDone: () -> Bool) {
        for _ in 0..<6 {
            if isDone() { return }
            remote.press(button)
            if wait(timeout: 1.5, isDone) { log(goal); return }
            log("unterwegs zu: \(goal)")
        }
        XCTFail("Nicht erreicht: \(goal), Fokus auf „\(focusedLabel)“")
    }

    private func wait(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        } while Date() < deadline
        return false
    }

    private func log(_ step: String) {
        print("FOKUS: \(step) → \(focusedLabel)")
    }
}

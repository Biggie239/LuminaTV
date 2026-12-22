import XCTest

/// Fernbedienungs-Ablauf des Datenbank-Startfehlers auf dem Apple TV (B-871, Teil 2).
///
/// **Zerstört die Nutzerdaten des Test-Simulators:** Die App (nur DEBUG) löscht beim Start beide
/// Stores und beschädigt den gewählten (`UITestStoreFixture`, Launch-Argument `-UITestCorruptStore`).
/// Nie auf einem Gerät oder Simulator mit Daten laufen lassen, die man behalten will.
///
/// Texte statt Kennungen: Die Sprache ist per Launch-Argument auf Deutsch festgelegt.
@MainActor
final class StoreRecoveryUITests: XCTestCase {
    private let failureTitle = "Deine Daten konnten nicht geladen werden"
    private let retryLabel = "Erneut versuchen"
    private let rebuildLabel = "Zwischenspeicher neu aufbauen"
    private let confirmLabel = "Neu aufbauen"
    private let updateHint = "Hilft das nicht, aktualisiere die App oder starte das Gerät neu."

    /// Lazy statt in `setUpWithError`: Das Setup ist nicht MainActor-isoliert, `XCUIApplication`
    /// schon (Swift 6).
    private lazy var app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launch(corrupting store: String) {
        app.launchArguments = [
            "-UITestCorruptStore", store,
            "-hasCompletedOnboarding", "YES",
            "-AppleLanguages", "(de)", "-AppleLocale", "de_DE"
        ]
        app.launch()
    }

    private func waitUntilGone(_ element: XCUIElement, timeout: TimeInterval = 60) -> Bool {
        let gone = NSPredicate(format: "exists == false")
        let result = XCTWaiter().wait(
            for: [XCTNSPredicateExpectation(predicate: gone, object: element)], timeout: timeout
        )
        return result == .completed
    }

    func testBeschaedigterLokalerStoreFuehrtUeberWiederholenZumNeuaufbau() {
        launch(corrupting: "local")
        let title = app.staticTexts[failureTitle]
        let retry = app.buttons[retryLabel]
        let rebuild = app.buttons[rebuildLabel]
        // Der Dialog stellt den Knopf mehrfach in die Hierarchie (Aktion + Kopie); der erste Treffer genügt.
        let confirm = app.buttons[confirmLabel].firstMatch

        XCTAssertTrue(title.waitForExistence(timeout: 90), "Fehlerschirm erscheint")
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        XCTAssertTrue(retry.hasFocus, "Fokus liegt zu Beginn auf „Erneut versuchen“")
        XCTAssertFalse(rebuild.exists, "Vor einem gescheiterten Wiederholen gibt es keinen Neuaufbau")

        XCUIRemote.shared.press(.select)
        XCTAssertTrue(rebuild.waitForExistence(timeout: 60), "Nach dem gescheiterten Wiederholen erscheint der Neuaufbau")
        XCTAssertTrue(title.exists)

        // Zum Neuaufbau-Knopf navigieren (Fokus kehrt nach dem Wiederholen auf „Erneut versuchen“ zurück).
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        XCUIRemote.shared.press(.down)
        XCTAssertTrue(rebuild.hasFocus, "Per Pfeil nach unten liegt der Fokus auf dem Neuaufbau")

        // Abbrechen: Dialog schließt, nichts wurde geladen oder gelöscht.
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "Bestätigungsdialog erscheint")
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(waitUntilGone(confirm, timeout: 10), "Menü schließt den Dialog")
        XCTAssertTrue(title.exists, "Fehlerschirm bleibt nach dem Abbrechen")
        XCTAssertTrue(rebuild.exists)
        XCTAssertFalse(app.tabBars.firstMatch.exists, "Es wurde nichts geladen")

        // Erneut öffnen und bestätigen.
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "Dialog erscheint erneut")
        // Der Dialog fokussiert zuerst „Abbrechen“ (links); „Neu aufbauen“ liegt rechts daneben.
        XCUIRemote.shared.press(.right)
        XCTAssertTrue(confirm.hasFocus, "Per Pfeil nach rechts liegt der Fokus auf „Neu aufbauen“")
        XCUIRemote.shared.press(.select)

        XCTAssertTrue(waitUntilGone(title), "Fehlerschirm verschwindet nach dem Neuaufbau")
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 60), "App-Oberfläche erscheint")
    }

    func testBeschaedigterSyncStoreBietetKeinenNeuaufbau() {
        launch(corrupting: "synced")
        let title = app.staticTexts[failureTitle]
        let retry = app.buttons[retryLabel]
        let rebuild = app.buttons[rebuildLabel]

        XCTAssertTrue(title.waitForExistence(timeout: 90), "Fehlerschirm erscheint")
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        XCTAssertTrue(retry.hasFocus)
        XCTAssertFalse(rebuild.exists)

        XCUIRemote.shared.press(.select)
        // Das Wiederholen scheitert wieder; der Schirm bleibt und bekommt den Hinweis.
        XCTAssertTrue(app.staticTexts[updateHint].waitForExistence(timeout: 60), "Hinweis „aktualisiere die App“ sichtbar")
        XCTAssertTrue(retry.waitForExistence(timeout: 30))
        XCTAssertFalse(rebuild.exists, "Bei fremder Schuld gibt es nie einen Neuaufbau")
        XCTAssertTrue(title.exists)
    }
}

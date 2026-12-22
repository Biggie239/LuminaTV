import XCTest

/// Fernbedienungs-Ablauf des Auswegs „Trotzdem alles löschen" auf dem Apple TV (B-886).
///
/// **Zerstört die Nutzerdaten des Test-Simulators:** Die App (nur DEBUG) beschädigt beim Start den
/// gewählten Store (`-UITestCorruptStore`) und legt einen unterbrochenen Reset an
/// (`-UITestInterruptedReset`). Nie auf einem Gerät oder Simulator mit Daten laufen lassen, die man
/// behalten will.
///
/// Texte statt Kennungen: Die Sprache ist per Launch-Argument auf Deutsch festgelegt.
@MainActor
final class ResetEmergencyUITests: XCTestCase {
    private let title = "Die App-Daten lassen sich nicht öffnen"
    private let retryLabel = "Wiederholen"
    private let wipeLabel = "Trotzdem alles löschen"
    private let confirmLabel = "Alles löschen"
    private let unreadableTitle = "Der Fortschritt-Zettel ist nicht lesbar"

    private lazy var app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launch(corrupting store: String, reset: String) {
        app.launchArguments = [
            "-UITestCorruptStore", store,
            "-UITestInterruptedReset", reset,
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

    private func durchlaufen(corrupting store: String) {
        launch(corrupting: store, reset: "local")
        let card = app.staticTexts[title]
        let retry = app.buttons[retryLabel]
        let wipe = app.buttons[wipeLabel]
        // Der Dialog stellt den Knopf mehrfach in die Hierarchie; der erste Treffer genügt.
        let confirm = app.buttons[confirmLabel].firstMatch

        XCTAssertTrue(card.waitForExistence(timeout: 90), "Karte „Datenbank startet nicht“ erscheint")
        XCTAssertFalse(app.staticTexts[unreadableTitle].exists, "Keine falsche Meldung „Zettel nicht lesbar“")
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        XCTAssertTrue(retry.hasFocus, "Fokus liegt zu Beginn auf „Wiederholen“")
        XCTAssertFalse(wipe.exists, "Vor einem gescheiterten Wiederholen gibt es kein Notlöschen")

        XCUIRemote.shared.press(.select)
        XCTAssertTrue(wipe.waitForExistence(timeout: 60), "Nach dem gescheiterten Wiederholen erscheint das Notlöschen")
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        XCUIRemote.shared.press(.down)
        XCTAssertTrue(wipe.hasFocus, "Per Pfeil nach unten liegt der Fokus auf dem Notlöschen")

        // Abbrechen: Dialog schließt, nichts wurde gelöscht.
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "Bestätigungsdialog erscheint")
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(waitUntilGone(confirm, timeout: 10), "Menü schließt den Dialog")
        XCTAssertTrue(card.exists, "Karte bleibt nach dem Abbrechen")

        // Erneut öffnen und bestätigen.
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "Dialog erscheint erneut")
        // Der Dialog fokussiert zuerst „Abbrechen“ (links); „Alles löschen“ liegt rechts daneben.
        XCUIRemote.shared.press(.right)
        XCTAssertTrue(confirm.hasFocus, "Per Pfeil nach rechts liegt der Fokus auf „Alles löschen“")
        XCUIRemote.shared.press(.select)

        XCTAssertTrue(waitUntilGone(card), "Karte verschwindet nach dem Notlöschen")
        // Positiv: Erst die App-Oberfläche belegt, dass das Notlöschen fertig ist —
        // die Karte verschwindet schon beim Wechsel auf „Gerätedaten werden gelöscht…“. Die
        // Einführung überspringt der Test per `-hasCompletedOnboarding YES` (Argument-Domain).
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 60), "App-Oberfläche erscheint")
        XCTAssertFalse(app.staticTexts["Gerätedaten werden gelöscht…"].exists, "Notlöschen ist abgeschlossen")
        XCTAssertFalse(app.staticTexts[unreadableTitle].exists)
        XCTAssertFalse(app.buttons[retryLabel].exists, "Keine Reset-Fehlerkarte mehr")
    }

    func testBeschaedigterLokalerStoreFuehrtUeberWiederholenZumNotloeschen() {
        durchlaufen(corrupting: "local")
    }

    func testBeschaedigterSyncStoreFuehrtUeberWiederholenZumNotloeschen() {
        durchlaufen(corrupting: "synced")
    }
}

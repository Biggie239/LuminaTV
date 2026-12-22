import XCTest

/// „Quelle hinzufügen" auf dem Apple TV, Einstieg über die leere Startseite (Fehlerbefund 2026-11-16).
///
/// Der Knopf der leeren Startseite öffnet die Typwahl über einen programmatischen Sprung in die
/// Einstellungen (B-737). Auf diesem Weg blieb das Auswählen von „Xtream-Zugang" und „M3U-Playlist"
/// wirkungslos, weil die Karten über `NavigationLink(value:)` navigierten; über Einstellungen → „Quelle
/// hinzufügen" ging es. Der Test hält den Startseiten-Weg fest.
///
/// **Braucht ein Apple TV ohne Quelle** (frisch installierte App). Gibt es auf der Startseite keinen
/// Knopf „Quelle hinzufügen", wird der Test übersprungen statt Daten zu löschen.
/// Texte statt Kennungen: Die Sprache ist per Launch-Argument auf Deutsch festgelegt.
@MainActor
final class AddSourceFlowUITests: XCTestCase {
    private lazy var app = XCUIApplication()
    private let remote = XCUIRemote.shared

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func openTypeScreenFromEmptyHome() throws {
        app.launchArguments = [
            "-hasCompletedOnboarding", "YES",
            "-AppleLanguages", "(de)", "-AppleLocale", "de_DE"
        ]
        app.launch()
        // Erst die Startseite selbst abwarten, dann den Zustand POSITIV bestimmen:
        // Übersprungen wird nur, wenn die Startseite erkennbar Inhalte einer Quelle zeigt; ein
        // fehlender Knopf aus jedem anderen Grund (Startfehler, entfernter Knopf) ist ein Fehlschlag.
        XCTAssertTrue(app.tabBars.buttons["Start"].waitForExistence(timeout: 30), "Startseite erscheint")
        let add = app.buttons["Quelle hinzufügen"].firstMatch
        guard add.waitForExistence(timeout: 15) else {
            let stagePlay = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Abspielen'")).firstMatch
            if stagePlay.exists {
                throw XCTSkip("Startseite zeigt eine Quelle — der Test braucht ein Apple TV ohne Quelle.")
            }
            XCTFail("Weder „Quelle hinzufügen“ noch Inhalte einer Quelle auf der Startseite")
            return
        }
        for _ in 0..<6 where !add.hasFocus { remote.press(.down); usleep(500_000) }
        XCTAssertTrue(add.hasFocus, "Knopf der leeren Startseite ist fokussiert")
        remote.press(.select)
        XCTAssertTrue(app.buttons["Xtream-Zugang"].waitForExistence(timeout: 15), "Typwahl erscheint")
        // Nach dem Sprung liegt der Fokus noch in der Tab-Leiste; Runter holt ihn in die Karten.
        remote.press(.down)
        sleep(1)
    }

    private func select(card label: String) {
        let card = app.buttons[label]
        for _ in 0..<3 where !card.hasFocus { remote.press(.left); usleep(400_000) }
        for _ in 0..<3 where !card.hasFocus { remote.press(.right); usleep(400_000) }
        XCTAssertTrue(card.hasFocus, "„\(label)“ ist fokussiert")
        remote.press(.select)
    }

    func testXtreamKarteOeffnetFormularVonLeererStartseite() throws {
        try openTypeScreenFromEmptyHome()
        select(card: "Xtream-Zugang")
        XCTAssertTrue(app.textFields["Server-URL"].waitForExistence(timeout: 10), "Xtream-Formular erscheint")
    }

    func testM3UKarteOeffnetFormularVonLeererStartseite() throws {
        try openTypeScreenFromEmptyHome()
        select(card: "M3U-Playlist")
        XCTAssertTrue(app.textFields["Playlist-URL"].waitForExistence(timeout: 10), "M3U-Formular erscheint")
    }
}

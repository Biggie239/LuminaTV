import XCTest

/// UT4-F (B-908 P6-3b-2, Plan §30.d, Apple-TV-Prüfstand F-9): der echte Favoriten-Tab (Film) mit einem Titel in zwei Fassungen und
/// einer Einzelkarte. Prüfstand `TVVersionHarness` mit Fall `favoriten` und offenem Lese-Tor; das Schreib-Tor bleibt zu.
/// Geprüft: eine Karte je Titel, der Tipp öffnet die Detailseite, der Fokus nach dem Entfernen der Einzelkarte. Das **titelweite**
/// Entfernen prüft der Test nicht (es braucht das Schreib-Tor; Geräteabnahme G2). Jede Stufe landet als „FOKUS: …“-Zeile.
/// Läuft nicht in der CI.
extension DetailFocusUITests {
    private func launchFavoriten(multipleRows: Bool = false) {
        app.launchArguments = [
            "-UITestTVVersion", "favoriten", "-debugTitleGroupingReadGate", "YES", "-debugTitleGroupingWriteGate", "NO",
            "-AppleLanguages", "(de)", "-AppleLocale", "de_DE"
        ]
        if multipleRows { app.launchArguments.append("-UITestTVFavoriteRows") }
        app.launch()
        // Der Prüfstand sitzt in einer Tab-Leiste, die beim Start den Fokus nimmt: „Runter“ bringt ihn in den Inhalt.
        let cards = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Leuchtturm' OR label CONTAINS 'Nebel'"))
        _ = cards.firstMatch.waitForExistence(timeout: 30)
        let tabs = app.tabBars.buttons
        if waitUntil(timeout: 3, { tabs.matching(NSPredicate(format: "hasFocus == true")).firstMatch.exists }) { remote.press(.down) }
    }

    private func card(_ word: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", word)).firstMatch
    }

    private func logFavoriten(_ step: String) {
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        let line = "FOKUS: UT4-F \(step) → \(focused.exists ? "„\(focused.label)“" : "(nichts)")"
        print(line)
        XCTContext.runActivity(named: line) { _ in }
    }

    /// Eine Karte je Titel: Der Titel in zwei Fassungen erscheint einmal, die Einzelkarte ebenfalls.
    func testUT4F_EineKarteJeTitel() {
        launchFavoriten()
        XCTAssertTrue(card("Leuchtturm").waitForExistence(timeout: 30), "Die Karte des Titels steht da")
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Leuchtturm'")).count, 1, "zwei Fassungen, eine Karte")
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Nebel'")).count, 1, "die Einzelkarte")
        logFavoriten("Karten")
        shot("favoriten-01-karten")
    }

    /// Der Tipp auf die Karte des Titels öffnet die Detailseite (die gemerkte oder die vorausgewählte Fassung).
    func testUT4F_TippOeffnetDieDetailseite() {
        launchFavoriten()
        XCTAssertTrue(card("Leuchtturm").waitForExistence(timeout: 30))
        remote.press(.right)
        XCTAssertTrue(waitForFocus(card("Leuchtturm")), "Fokus auf der Karte des Titels")
        remote.press(.select)
        XCTAssertTrue(primary.waitForExistence(timeout: 30), "Die Detailseite zeigt „Abspielen“")
        logFavoriten("Detailseite")
        shot("favoriten-02-detail")
    }

    /// Entfernt die Einzelkarte „Nebel“ über das Kontextmenü (Schreib-Tor zu: heutiger Weg) und wartet, bis sie weg ist.
    private func removeSingleCard() {
        launchFavoriten()
        XCTAssertTrue(card("Nebel").waitForExistence(timeout: 30))
        // Von der Tab-Leiste wählt die Fokus-Engine die Karte unter dem Reiter, nicht die erste (gemessen: die Titelkarte). Der Test
        // führt den Fokus deshalb gezielt auf die Einzelkarte: Sie liegt links, an der Kante bleibt der Fokus stehen.
        remote.press(.left)
        XCTAssertTrue(waitForFocus(card("Nebel")), "Links liegt die Einzelkarte, und der Fokus liegt auf ihr")
        removeFocusedFavorite("Nebel")
    }

    private func removeFocusedFavorite(_ title: String) {
        remote.press(.select, forDuration: 1.5)
        // Der Typ des Menüeintrags ist auf tvOS nicht festgelegt (Button, Menüeintrag, Text): Gesucht wird über den Titel.
        let entfernen = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Aus Favoriten entfernen'")).firstMatch
        XCTAssertTrue(entfernen.waitForExistence(timeout: 10), "Das Kontextmenü bietet „Aus Favoriten entfernen“")
        remote.press(.select)
        XCTAssertTrue(waitUntil(timeout: 15) { !self.card(title).exists }, "Die Einzelkarte ist weg")
        logFavoriten("nach dem Entfernen")
    }

    /// Entfernen der Einzelkarte (Kontextmenü, Schreib-Tor zu: heutiger Weg): Die Karte verschwindet, die Nachbarkarte bleibt.
    func testUT4F_EinzelkarteVerschwindetNachDemEntfernen() {
        removeSingleCard()
        XCTAssertTrue(card("Leuchtturm").exists, "Die Karte des Titels bleibt stehen")
        shot("favoriten-03-nach-entfernen")
    }

    func testUT4F_FokusNachDemEntfernen() {
        removeSingleCard()
        XCTAssertTrue(waitForFocus(card("Leuchtturm")), "Der Fokus liegt auf der Nachbarkarte")
        shot("favoriten-fokus")
    }

    func testUT4F_FokusAmZeilenumbruch() {
        launchFavoriten(multipleRows: true)
        XCTAssertTrue(card("Poster 9").waitForExistence(timeout: 15))
        for _ in 0..<6 where !card("Poster 7").hasFocus { remote.press(.right) }
        guard waitForFocus(card("Poster 7")) else { return XCTFail("Siebte Karte nicht erreicht") }
        XCTAssertGreaterThan(card("Poster 8").frame.minY, card("Poster 7").frame.minY)
        removeFocusedFavorite("Poster 7")
        XCTAssertTrue(waitForFocus(card("Poster 8")), "Achte Karte rückt in die erste Reihe nach")
        shot("favoriten-nachruecken")

        // Poster 8 steht ganz rechts (Spalte 7), Poster 9 allein ganz links in Reihe 2 (Spalte 1).
        for _ in 0..<6 where !card("Nebel").hasFocus { remote.press(.left) }
        remote.press(.down)
        guard waitForFocus(card("Poster 9")) else { return XCTFail("Letzte Karte nicht erreicht") }
        removeFocusedFavorite("Poster 9")
        XCTAssertTrue(waitForFocus(card("Poster 8")), "Nach Wegfall der letzten Reihe übernimmt das vorige Poster")
        shot("favoriten-letzte-reihe")
    }
}

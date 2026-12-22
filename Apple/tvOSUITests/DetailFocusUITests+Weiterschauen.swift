import XCTest

/// UT4-W (B-908 P6-4b, Plan §30.d, Apple-TV-Prüfstand F-9): die echte Startseite mit der Weiterschauen-Reihe: ein Film in zwei
/// Fassungen, eine Einzelkarte und eine M3U-Serie in zwei Fassungen (je mit Stand). Prüfstand `TVVersionHarness` mit Fall `weiterschauen` und offenem Lese-Tor.
/// Geprüft: eine Karte je Titel (Film und Serie), der Fokus nach dem Entfernen der Titelkarte (Kontextmenü, heutiger Schreibweg). Das **titelweite**
/// Entfernen aller Fassungen prüft der Test nicht (Geräteabnahme G2). Jede Stufe landet als „FOKUS: …“-Zeile. Läuft nicht in der CI.
extension DetailFocusUITests {
    private func launchWeiterschauen() {
        app.launchArguments = [
            "-UITestTVVersion", "weiterschauen", "-debugTitleGroupingReadGate", "YES", "-debugTitleGroupingWriteGate", "NO",
            "-AppleLanguages", "(de)", "-AppleLocale", "de_DE"
        ]
        app.launch()
    }

    /// Die Karte in der **Weiterschauen-Reihe** (Querformat mit „Noch … Min“); gleichnamige Poster anderer Reihen zählen nicht.
    private func continueCard(_ word: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS 'Noch'", word)).firstMatch
    }

    private func logWeiterschauen(_ step: String) {
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        let line = "FOKUS: UT4-W \(step) → \(focused.exists ? "„\(focused.label)“" : "(nichts)")"
        print(line)
        XCTContext.runActivity(named: line) { _ in }
    }

    /// Bringt den Fokus auf die Karte: per „Runter“ in die Reihe (Bühne und Tab-Leiste liegen davor), dann per „Rechts“ zur Karte.
    private func focusContinueCard(_ word: String) -> Bool {
        let card = continueCard(word)
        let anyCard = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Noch'"))
        for _ in 0..<6 where !waitForFocus(anyOf: anyCard.allElementsBoundByIndex, timeout: 1) { remote.press(.down) }
        for _ in 0..<4 where !waitForFocus(card, timeout: 1) { remote.press(.right) }
        return waitForFocus(card, timeout: 2)
    }

    /// Eine Karte je Titel: Der Titel in zwei Fassungen erscheint einmal, die Einzelkarte ebenfalls.
    func testUT4W_EineKarteJeTitel() {
        launchWeiterschauen()
        XCTAssertTrue(continueCard("Leuchtturm").waitForExistence(timeout: 40), "Die Karte des Titels steht da")
        let titleCards = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Leuchtturm' AND label CONTAINS 'Noch'"))
        XCTAssertEqual(titleCards.count, 1, "zwei Fassungen, eine Karte")
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Nebel' AND label CONTAINS 'Noch'")).count, 1, "die Einzelkarte")
        let seriesCards = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Nachtfähre' AND label CONTAINS 'Noch'"))
        XCTAssertEqual(seriesCards.count, 1, "die Serie in zwei Fassungen: eine Karte")
        logWeiterschauen("Karten")
        shot("weiterschauen-01-karten")
    }

    /// Entfernt die Karte „Leuchtturm“ (fokussiert, Kontextmenü) und wartet, bis die Karte des Titels weg ist; `gateOpen` steuert das
    /// Lese-Tor (zu: der heutige Weg ohne Titel-Faltung, dann gibt es zwei Leuchtturm-Karten und die erste, englische, wird entfernt).
    private func removeLeuchtturmCard(gateOpen: Bool) {
        app.launchArguments = [
            "-UITestTVVersion", "weiterschauen", "-debugTitleGroupingReadGate", gateOpen ? "YES" : "NO", "-debugTitleGroupingWriteGate", "NO",
            "-AppleLanguages", "(de)", "-AppleLocale", "de_DE"
        ]
        app.launch()
        XCTAssertTrue(continueCard("Leuchtturm").waitForExistence(timeout: 40))
        XCTAssertTrue(focusContinueCard("Leuchtturm"), "Fokus auf der Karte des Titels")
        logWeiterschauen("vor dem Entfernen")
        remote.press(.select, forDuration: 1.5)
        // Der Menüeintrag ist kein `Button` für die Abfrage (Elementtyp „other“): nach dem Label über alle Typen suchen.
        let entfernen = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Aus Weiterschauen entfernen'")).firstMatch
        XCTAssertTrue(entfernen.waitForExistence(timeout: 10), "Das Kontextmenü bietet „Aus Weiterschauen entfernen“")
        remote.press(.select)
        let remaining = gateOpen ? 0 : 1
        let titleCards = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Leuchtturm' AND label CONTAINS 'Noch'"))
        XCTAssertTrue(
            waitUntil(timeout: 15) { titleCards.count == remaining },
            "Die Titelkarte ist weg (offenes Tor) bzw. die gezeigte Fassung (geschlossenes Tor)"
        )
        logWeiterschauen("nach dem Entfernen")
    }

    /// Entfernen der Titelkarte (Kontextmenü, heutiger Schreibweg): Die Karte ist weg, die ältere Fassung scheint nicht durch, die
    /// Nachbarkarten bleiben.
    func testUT4W_TitelkarteVerschwindetNachDemEntfernen() {
        removeLeuchtturmCard(gateOpen: true)
        XCTAssertFalse(continueCard("Leuchtturm").waitForExistence(timeout: 3), "Die ältere Fassung scheint nicht durch")
        XCTAssertTrue(continueCard("Nachtfähre").exists && continueCard("Nebel").exists, "Die übrigen Karten bleiben stehen")
        shot("weiterschauen-02-nach-entfernen")
    }

    func testUT4W_FokusNachDemEntfernen() {
        removeLeuchtturmCard(gateOpen: true)
        XCTAssertTrue(waitForFocus(continueCard("Nachtfähre")), "Der Fokus liegt auf der Nachbarkarte")
        shot("weiterschauen-fokus")
    }

    func testUT4W_FokusNachDemEntfernen_GeschlossenesTor() {
        removeLeuchtturmCard(gateOpen: false)
        let neighbours = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Nachtfähre' AND label CONTAINS 'Noch'"))
        XCTAssertTrue(waitForFocus(anyOf: neighbours.allElementsBoundByIndex), "Der Fokus liegt auf einer Nachbarkarte")
        shot("weiterschauen-einzeln-fokus")
    }
}

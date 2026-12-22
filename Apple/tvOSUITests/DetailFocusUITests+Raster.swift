import XCTest

/// UT8 (B-908 P6-8b, Plan §30.q.7, Apple-TV-Prüfstand): das echte Film-Raster mit einem Titel in zwei Fassungen und einer Einzelkarte.
/// Prüfstand `TVVersionHarness` mit Fall `raster` und offenem Lese-Tor (`-debugTitleGroupingReadGate YES`). **Das Schreib-Tor bleibt zu:** Der
/// Simulator öffnet es nie, und kein Prüfstand darf es mit einer Testnaht öffnen (`TitleGroupingWriteGateTests`).
/// Das Kartenmenü ist deshalb der Basisweg wie vor 8b; der Test belegt, dass sich auf dem Apple TV **nichts** am Menü und am Fokusweg ändert
/// (kein neues Fokusziel, Kontextmenü wie bisher). Das titelweite Entfernen selbst belegen die gehosteten Tests (RS9 bis RS13) und die
/// Geräteabnahme mit dem Debug-Öffner. Jede Stufe landet als „FOKUS: …“-Zeile. Läuft nicht in der CI; die Hauptschleife führt ihn aus
/// (dieser PR baut ihn nur: `build-for-testing`).
extension DetailFocusUITests {
    private func launchRaster() {
        app.launchArguments = [
            "-UITestTVVersion", "raster", "-debugTitleGroupingReadGate", "YES", "-debugTitleGroupingWriteGate", "NO",
            "-AppleLanguages", "(de)", "-AppleLocale", "de_DE"
        ]
        app.launch()
        // Der Prüfstand sitzt in einer Tab-Leiste, die beim Start den Fokus nimmt: „Runter“ bringt ihn in den Inhalt.
        _ = rasterCards.firstMatch.waitForExistence(timeout: 30)
        let tabs = app.tabBars.buttons
        if waitUntil(timeout: 3, { tabs.matching(NSPredicate(format: "hasFocus == true")).firstMatch.exists }) { remote.press(.down) }
    }

    /// Die Karten des Titels (zwei Fassungen): über die Beschriftung und über Schaltfläche **und** Zelle (der Elementtyp ist auf tvOS nicht festgelegt).
    private var rasterCards: XCUIElementQuery {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS 'Leuchtturm' AND (elementType == %d OR elementType == %d)",
                        XCUIElement.ElementType.button.rawValue, XCUIElement.ElementType.cell.rawValue)
        )
    }

    private func logRaster(_ step: String) {
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        let line = "FOKUS: UT8 \(step) → \(focused.exists ? "„\(focused.label)“" : "(nichts)")"
        print(line)
        XCTContext.runActivity(named: line) { _ in }
    }

    private func menuEntry(_ title: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title)).firstMatch
    }

    /// Öffnet das Kartenmenü der fokussierten Karte, nennt den angebotenen Eintrag und schließt das Menü wieder.
    private func offeredMenuEntry(step: String, focused card: XCUIElement) -> String? {
        XCTAssertTrue(card.hasFocus, "Die Karte ist fokussiert, bevor das Menü öffnet (\(step))")
        remote.press(.select, forDuration: 1.5)
        let removes = menuEntry("Aus Favoriten entfernen")
        let adds = menuEntry("Zu Favoriten hinzufügen")
        XCTAssertTrue(waitUntil(timeout: 10) { removes.exists || adds.exists }, "Das Kartenmenü öffnet sich (\(step))")
        let offered = removes.exists ? "Aus Favoriten entfernen" : (adds.exists ? "Zu Favoriten hinzufügen" : nil)
        logRaster("\(step) Menü offen: \(offered ?? "(nichts)")")
        remote.press(.menu)
        XCTAssertTrue(waitUntil(timeout: 10) { !removes.exists && !adds.exists }, "Das Menü schließt sich (\(step))")
        XCTAssertTrue(waitForFocus(card), "Nach dem Menü liegt der Fokus wieder auf genau dieser Karte (\(step))")
        return offered
    }

    /// Das Kartenmenü bleibt auf dem Apple TV, wie es war: Die Karte mit eigener Zeile bietet „Aus Favoriten entfernen“, die Schwester „Zu
    /// Favoriten hinzufügen“ (Basisweg, geschlossenes Schreib-Tor). Der Fokus erreicht beide Karten, jedes Menü öffnet und schließt sich, und der
    /// Fokus liegt danach wieder auf der Karte.
    func testUT8_KartenmenueBleibtImBasisweg() {
        launchRaster()
        XCTAssertGreaterThanOrEqual(rasterCards.count, 2, "Der Titel steht in zwei Fassungen im Raster")
        let first = rasterCards.element(boundBy: 0)
        let second = rasterCards.element(boundBy: 1)
        XCTAssertTrue(first.waitForExistence(timeout: 30))
        remote.press(.right)
        XCTAssertTrue(waitUntil(timeout: 6) { first.hasFocus || second.hasFocus }, "Der Fokus liegt im Raster")
        let start = first.hasFocus ? first : second
        let other = first.hasFocus ? second : first
        let firstOffer = offeredMenuEntry(step: "erste Karte", focused: start)
        remote.press(first.hasFocus ? .right : .left)
        XCTAssertTrue(waitForFocus(other), "Der Fokus wechselt zur anderen Fassung")
        let secondOffer = offeredMenuEntry(step: "zweite Karte", focused: other)
        XCTAssertEqual(
            Set([firstOffer, secondOffer].compactMap { $0 }), ["Aus Favoriten entfernen", "Zu Favoriten hinzufügen"],
            "Eine Fassung hat den Stern (entfernen), die andere nicht (hinzufügen): Basisweg wie bisher"
        )
        shot("raster-01-menue-basisweg")
        logRaster("Ende")
    }
}

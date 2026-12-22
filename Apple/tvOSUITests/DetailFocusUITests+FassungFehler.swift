import XCTest

/// „Andere Fassung wählen“ in der Fehleransicht des Players auf dem Apple TV (B-908 P4e-2, Plan §28.8 UE1 bis UE4). Der Prüfstand
/// spielt mit **echtem** Player, der ohne Netz verlässlich scheitert (`filmFehler`, `serieFehler`); jeder Schritt wartet auf
/// ein beobachtetes Ereignis (Knopf, Fokus), nie auf eine feste Zeit.
extension DetailFocusUITests {
    var errorRetry: XCUIElement { app.buttons["Erneut versuchen"] }
    var errorChoose: XCUIElement { app.buttons["Andere Fassung wählen"] }
    var errorClose: XCUIElement { app.buttons["Schließen"] }

    /// Die gezeigte Fassung der Seite: der VoiceOver-Wert des Fassungsknopfs („Deutsch · 4K“), ohne ihn leer.
    var shownVersion: String { (versionButton.value as? String) ?? "" }

    /// Die vom Prüfstand gemeldete Reihenfolge der Rückrufe des echten Covers (W3).
    var closeOrder: String {
        let marker = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Reihenfolge: '")).firstMatch
        return marker.exists ? marker.label : ""
    }

    /// Vom Hauptknopf in die Fehleransicht: Startfokus, Tipp, die Fehleransicht steht mit Fokus auf „Erneut versuchen“.
    func openErrorView(_ fixture: String) {
        launchFassung(fixture)
        XCTAssertTrue(waitForFocus(fixture == "serieFehler" ? seriesMainButton : primary), "Startfokus auf dem Hauptknopf")
        remote.press(.select)
        XCTAssertTrue(errorRetry.waitForExistence(timeout: 30), "Die Wiedergabe scheitert, die Fehleransicht steht")
        XCTAssertTrue(errorChoose.exists, "Mit weiteren Fassungen gibt es „Andere Fassung wählen“")
    }

    /// UE1: Fokusfolge der Fehleransicht mit drei Knöpfen; der Startfokus bleibt auf „Erneut versuchen“.
    func testUE1_FehleransichtFokusfolgeMitDreiKnoepfen() {
        openErrorView("filmFehler")
        XCTAssertTrue(waitForFocus(errorRetry), "Startfokus unverändert auf „Erneut versuchen“ (Fokus: \(describeFocus()))")
        remote.press(.down)
        XCTAssertTrue(waitForFocus(errorChoose), "Danach „Andere Fassung wählen“")
        remote.press(.down)
        XCTAssertTrue(waitForFocus(errorClose), "Danach „Schließen“")
        remote.press(.down)
        XCTAssertTrue(waitForFocus(errorClose), "Am unteren Rand bleibt der Fokus stehen")
        remote.press(.up)
        remote.press(.up)
        XCTAssertTrue(waitForFocus(errorRetry), "Zurück auf „Erneut versuchen“")
        logFassung("UE1 Fehleransicht")
    }

    /// UE2: Druck, Dialog, Abbruch — der Fokus liegt danach in der Knopfreihe der Seite.
    func testUE2_DruckDialogAbbruchFokusInDerKnopfreihe() {
        openErrorView("filmFehler")
        remote.press(.down)
        XCTAssertTrue(waitForFocus(errorChoose))
        remote.press(.select)
        let first = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Englisch' OR label BEGINSWITH 'Französisch'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 15), "Der Dialog mit den weiteren Fassungen erscheint nach dem Schließen des Players")
        XCTAssertTrue(waitUntil(timeout: 10) { self.hasFocusInside(first) }, "Fokus im Dialog (Fokus: \(self.describeFocus()))")
        remote.press(.menu)
        XCTAssertTrue(waitUntil(timeout: 10) { !first.exists }, "Der Dialog ist geschlossen")
        XCTAssertTrue(waitForFocus(primary, timeout: 10), "Fokus in der Knopfreihe der Seite (Fokus: \(describeFocus()))")
        XCTAssertFalse(errorRetry.exists, "Der Player ist zu und startet nicht von selbst")
        logFassung("UE2 nach Abbruch")
    }

    /// UE3: Wahl im Dialog — die Seite der gewählten Fassung steht, und der Film startet einmal (der Player scheitert wieder).
    func testUE3_WahlSeiteBUndPlayerStartet() {
        openErrorView("filmFehler")
        remote.press(.down)
        remote.press(.select)
        let first = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Englisch' OR label BEGINSWITH 'Französisch'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 15))
        XCTAssertTrue(waitUntil(timeout: 10) { self.hasFocusInside(first) })
        let chosen = first.label.components(separatedBy: " · ")[0]
        XCTAssertTrue(chosen.hasPrefix("Englisch"), "Der erste Eintrag ist die englische Fassung (\(first.label))")
        remote.press(.select)
        XCTAssertTrue(errorRetry.waitForExistence(timeout: 30), "Der Player der neuen Seite startet von selbst (und scheitert wieder)")
        XCTAssertTrue(waitForFocus(errorRetry))
        remote.press(.down)
        remote.press(.down)
        remote.press(.select)
        XCTAssertTrue(waitForFocus(primary, timeout: 15), "Nach dem Schließen steht die Seite der gewählten Fassung mit Fokus auf „Abspielen“")
        XCTAssertFalse(errorRetry.exists, "kein zweiter Start")
        XCTAssertTrue(
            waitUntil(timeout: 10) { self.shownVersion.hasPrefix(chosen) },
            "Die Seite zeigt die gewählte Fassung „\(chosen)“, nicht die Ausgangsfassung (Wert: „\(self.shownVersion)“)"
        )
        XCTAssertTrue(closeOrder.hasPrefix("Reihenfolge: dismiss>disappear"), "Reihenfolge der Rückrufe: \(closeOrder)")
        logFassung("UE3 Seite B")
    }

    /// UE4: Serie — nur der Wechsel, kein Start; der Fokus liegt auf der Seite der anderen Fassung auf „Weiter“ (der gescheiterten Folge).
    func testUE4_SerieNurWechselFokusAufWeiter() {
        openErrorView("serieFehler")
        XCTAssertTrue(
            waitUntil(timeout: 10) { self.versionButton.exists && self.shownVersion.hasPrefix("Deutsch") },
            "Ausgangsfassung: Deutsch (\(shownVersion))"
        )
        remote.press(.down)
        XCTAssertTrue(waitForFocus(errorChoose))
        remote.press(.select)
        XCTAssertTrue(waitUntil(timeout: 30) { !self.errorRetry.exists }, "Der Player ist geschlossen")
        XCTAssertTrue(waitForFocus(seriesMainButton, timeout: 20), "Fokus auf dem Hauptknopf der anderen Fassung (Fokus: \(describeFocus()))")
        XCTAssertFalse(errorRetry.exists, "Kein Start auf der neuen Seite")
        XCTAssertTrue(waitUntil(timeout: 10) { self.shownVersion.hasPrefix("Englisch") }, "Die Seite zeigt die andere Fassung (Wert: „\(self.shownVersion)“)")
        XCTAssertTrue(closeOrder.hasPrefix("Reihenfolge: dismiss>disappear"), "Reihenfolge der Rückrufe: \(closeOrder)")
        logFassung("UE4 Seite der anderen Fassung")
    }
}

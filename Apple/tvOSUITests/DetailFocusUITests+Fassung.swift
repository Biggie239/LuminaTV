import XCTest

/// Der Fassungsknopf auf dem Apple TV (B-908 P4d-2, Plan §27.8 UF1 und UF6): Der Prüfstand `TVVersionHarness` zeigt die
/// **echte, gepushte** Film- oder Serienseite über ihre Hülle mit der Betriebsart der Fassungswahl und netzfreien Lesern
/// (`-UITestTVVersion <Fall>`, `-debugTitleGroupingReadGate YES`). Jeder Schritt landet als Zeile „FOKUS: …“ im Protokoll.
/// Läuft nicht in der CI (wie die übrigen tvOS-UI-Tests).
extension DetailFocusUITests {
    /// Der Fassungsknopf: rundes Symbol, VoiceOver-Beschriftung „Fassung“ (der Wert nennt die gezeigte Fassung).
    var versionButton: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == 'Fassung'")).firstMatch
    }

    /// Liegt der Fokus auf dem Fassungsknopf? Ein `Menu` meldet seinen Knopf („Fassung“) und darin ein Element ohne Beschriftung, das
    /// den Fokus trägt: Gezählt wird, wenn das fokussierte Element denselben Rahmen hat wie der Knopf.
    var versionButtonHasFocus: Bool {
        guard versionButton.exists else { return false }
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        return focused.exists && focused.frame == versionButton.frame
    }

    func waitForVersionButtonFocus(timeout: TimeInterval = 6) -> Bool { waitUntil(timeout: timeout) { self.versionButtonHasFocus } }

    /// Der Rahmen des Systemmenüs (nur für das Messen des sicheren Rands, solange es offen ist): eine Sammlungsansicht schmaler
    /// als 700 pt. Die Zellen sind virtualisiert; es existieren nur die sichtbaren.
    var versionMenuList: XCUIElement {
        for list in app.collectionViews.allElementsBoundByIndex where list.frame.width > 300 && list.frame.width < 700 {
            if list.cells.count > 0 { return list }
        }
        return app.collectionViews.element(boundBy: 99)
    }

    /// Das Menü ist offen, solange Zellen existieren (die Detailseiten selbst haben keine; so gibt es keinen Zugriff auf eine
    /// Ansicht, die gerade verschwindet).
    var versionMenuIsOpen: Bool { app.cells.count > 0 }
    var versionMenuCells: [XCUIElement] { app.cells.allElementsBoundByIndex }

    /// Der Text eines Menüeintrags (beide Zeilen, mit Zeilenumbruch): Die Zelle selbst hat keine Beschriftung, das Textelement darin schon.
    func entryText(_ cell: XCUIElement) -> String {
        cell.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "\n")).firstMatch.label
    }

    /// Trägt der Eintrag den Haken (Bild „checkmark“, VoiceOver „ausgewählt“)?
    /// Über die Lage des Hakens gemessen: Eine Abfrage „Bilder in der Zelle“ ordnete den Haken der Nachbarzelle zu (belegt am Lauf von M6).
    func entryIsChecked(_ cell: XCUIElement) -> Bool {
        let area = cell.frame
        return app.images.matching(identifier: "checkmark").allElementsBoundByIndex.contains {
            area.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY))
        }
    }

    /// Index des Menüeintrags mit Fokus unter den gerade sichtbaren Zellen.
    var focusedEntryText: String? {
        versionMenuCells.first(where: { $0.hasFocus }).map { entryText($0) }
    }

    /// Hat dieses Element den Fokus? Ein `Menu` meldet einen Knopf und darin ein unbeschriftetes Element mit demselben Rahmen, das den Fokus trägt.
    func hasFocusInside(_ element: XCUIElement) -> Bool {
        guard element.exists else { return false }
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        return focused.exists && focused.frame == element.frame
    }

    /// Steht die Knopfreihe oben? („Details“ gibt es auf Film- und Serienseite; die Reihe liegt dann ≥ 900 pt tief.)
    var rowIsAtTop: Bool { details.exists && details.frame.minY >= 900 }

    var seriesMainButton: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Weiter' OR label BEGINSWITH 'Von vorn'")).firstMatch
    }

    var retryButton: XCUIElement { app.buttons["Erneut versuchen"] }
    var backButton: XCUIElement { app.buttons["Zurück"] }
    var chooseVersionButton: XCUIElement { app.buttons["Fassung wählen"] }

    /// Fokus in Worten fürs Protokoll (die Zellen und der Fassungsknopf tragen keine eigene Beschriftung).
    func describeFocus() -> String {
        if let text = focusedEntryText { return "Menüeintrag „\(text.replacingOccurrences(of: "\n", with: " / "))“" }
        if versionButtonHasFocus { return "Fassungsknopf" }
        if chooseVersionButton.exists, hasFocusInside(chooseVersionButton) { return "„Fassung wählen“" }
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        return focused.exists ? "„\(focused.label)“" : "(nichts)"
    }

    func logFassung(_ step: String) {
        let line = "FOKUS: \(step) → \(describeFocus()) [Reihe oben: \(rowIsAtTop), Menü offen: \(versionMenuIsOpen)]"
        print(line)
        XCTContext.runActivity(named: line) { _ in }
    }

    /// Vom Hauptknopf zum Fassungsknopf (Reihe: Hauptknopf, Details, Favorit, Fassung) und das Menü öffnen.
    func openVersionMenu(from main: XCUIElement? = nil) {
        let start = main ?? primary
        XCTAssertTrue(waitForFocus(start), "Startfokus auf dem Hauptknopf")
        XCTAssertTrue(versionButton.waitForExistence(timeout: 15), "Der Fassungsknopf steht in der Reihe")
        remote.press(.right)
        remote.press(.right)
        remote.press(.right)
        XCTAssertTrue(waitForVersionButtonFocus(), "Fokus auf dem Fassungsknopf (Fokus: \(describeFocus()))")
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.versionMenuIsOpen }, "Das Menü öffnet sich (M9: der UI-Test bedient es)")
    }

    func launchFassung(_ fixture: String, extra: [String] = []) {
        let environment = ProcessInfo.processInfo.environment
        var arguments = ["-UITestTVVersion", fixture, "-debugTitleGroupingReadGate", "YES", "-debugTitleGroupingWriteGate", "NO"] + extra
        arguments += ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE", "-artworkPresentationDetailStyle", "backdrop"]
        if let style = environment["R6_STYLE"], !style.isEmpty { arguments += ["-UITestTVDetailStyle", style.lowercased()] }
        app.launchArguments = arguments
        app.launch()
        // Film: „Abspielen“, Serie: „Weiter“ (nach Ladezeit der Folgenliste).
        let starts = ["Abspielen", "Fortsetzen", "Weiter", "Von vorn", "Details"].map { "label BEGINSWITH '\($0)'" }.joined(separator: " OR ")
        let main = app.buttons.matching(NSPredicate(format: starts)).firstMatch
        guard main.waitForExistence(timeout: 30) else { return }
        // Der Prüfstand sitzt in einer Tab-Leiste, die beim Start den Fokus nimmt: „Runter“ bringt ihn in den Inhalt.
        let tabs = app.tabBars.buttons
        if waitUntil(timeout: 3, { tabs.matching(NSPredicate(format: "hasFocus == true")).firstMatch.exists }) { remote.press(.down) }
    }

    /// UF1: Startfokus auf „Abspielen“, die Reihe heißt Abspielen → Details → Favorit → Fassung; an den Rändern bleibt der Fokus
    /// stehen, die Seite bleibt oben.
    func testFassungKnopf_StartfokusUndReihe() {
        launchFassung("film2")
        XCTAssertTrue(waitForFocus(primary), "Startfokus liegt auf „Abspielen“")
        XCTAssertTrue(versionButton.waitForExistence(timeout: 15), "Mit zwei Fassungen steht der Fassungsknopf in der Reihe")
        XCTAssertTrue(isPageAtTop, "Seite oben: Knopfreihe am Bühnenfuß")
        logFocus("UF1 Start")
        shot("fassung-01-start")
        remote.press(.right)
        XCTAssertTrue(waitForFocus(details), "Rechts von „Abspielen“ liegt „Details“")
        remote.press(.right)
        XCTAssertTrue(waitForFocus(favorite), "Danach der Favorit")
        remote.press(.right)
        XCTAssertTrue(waitForVersionButtonFocus(), "Danach der Fassungsknopf")
        logFocus("UF1 Fassung")
        shot("fassung-02-fokus-fassung")
        remote.press(.right)
        XCTAssertTrue(waitForVersionButtonFocus(), "Am rechten Rand bleibt der Fokus stehen")
        XCTAssertTrue(isPageAtTop, "Die Seite bewegt sich in der Reihe nicht")
        logFocus("UF1 Rand rechts")
        remote.press(.left)
        XCTAssertTrue(waitForFocus(favorite), "Links vom Fassungsknopf liegt der Favorit")
        remote.press(.left)
        XCTAssertTrue(waitForFocus(details))
        remote.press(.left)
        XCTAssertTrue(waitForFocus(primary), "Zurück auf „Abspielen“")
        remote.press(.left)
        XCTAssertTrue(waitForFocus(primary), "Am linken Rand bleibt der Fokus stehen")
        XCTAssertTrue(isPageAtTop)
        logFocus("UF1 Rand links")
    }

    /// UF6: Mit einer Fassung steht kein Knopf; die Reihe ist die der Basis (Abspielen → Details → Favorit).
    func testFassungKnopf_EineFassungKeinKnopf() {
        launchFassung("film1")
        XCTAssertTrue(waitForFocus(primary), "Startfokus liegt auf „Abspielen“")
        XCTAssertTrue(favorite.waitForExistence(timeout: 15))
        // Der Fassungslauf ist längst durch, wenn die Seite bereit ist; eine Sekunde Spielraum für ein spätes Eintreffen.
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        XCTAssertFalse(versionButton.exists, "Eine Fassung: kein Knopf")
        remote.press(.right)
        XCTAssertTrue(waitForFocus(details))
        remote.press(.right)
        XCTAssertTrue(waitForFocus(favorite), "Ohne Fassungsknopf folgt auf „Details“ der Favorit")
        remote.press(.right)
        XCTAssertTrue(waitForFocus(favorite), "Am rechten Rand bleibt der Fokus stehen")
        XCTAssertTrue(isPageAtTop)
        logFocus("UF6 Reihe ohne Knopf")
        shot("fassung-03-eine-fassung")
    }
}

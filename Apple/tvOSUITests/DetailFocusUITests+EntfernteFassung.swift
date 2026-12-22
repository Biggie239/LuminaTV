import XCTest
import notify

/// UT7b (B-908 P6-7b-2, Plan §30.q.7): Hält der Fokus auf dem Stern-Platz der Knopfreihe, wenn der Platz bei einer **entfernten Fassung**
/// vom Basis- in den Titel-Modus wechselt (und zurück)? Fall `filmEntfernt`: ein Film mit **einer** Fassung, echter Katalog. Die
/// Aktionen `goneOn` und `goneOff` säen beziehungsweise räumen einen Favoriten auf einer Fassung ohne Katalogzeile (Kennung über die
/// DEBUG-Prüfnaht des Pakets gesetzt). Elemente werden über die Beschriftung und über **alle** Elementtypen gesucht. Läuft nicht in der CI;
/// die Hauptschleife führt den Lauf mit Fokusprotokoll aus.
extension DetailFocusUITests {
    private var entfernteStar: XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "label == 'Zu Favoriten hinzufügen' OR label == 'Aus Favoriten entfernen'")
        ).firstMatch
    }

    private func entfernteAktion(_ action: String) {
        notify_post("de.lokalwerk.luminatv.uitest.tvversion." + action)
    }

    private func entfernteFokusZeile(_ test: String, _ step: String) {
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        let at = focused.exists ? "„\(focused.label)“" : "(nichts)"
        let line = "FOKUS: \(test) \(step) → \(at) [Stern „\(entfernteStar.label)“, Fokus auf dem Stern: \(entfernteStar.hasFocus)]"
        print(line)
        XCTContext.runActivity(named: line) { _ in }
    }

    private func runEntfernt(_ test: String, fixture: String, film: Bool) {
        continueAfterFailure = true
        launchFassung(fixture, extra: ["-UITestTVVersionTitleStar", "YES"])
        XCTAssertTrue(waitForFocus(film ? primary : seriesMainButton), "Startfokus auf dem Hauptknopf")
        XCTAssertTrue(entfernteStar.waitForExistence(timeout: 20), "Ein Stern steht in der Reihe")
        XCTAssertFalse(app.buttons["Fassung"].exists, "Eine Fassung: kein Fassungsknopf")
        XCTAssertEqual(entfernteStar.label, "Zu Favoriten hinzufügen", "ohne Favorit: leerer Stern (Basis-Modus)")
        remote.press(.right)
        XCTAssertTrue(waitForFocus(details), "Details")
        remote.press(.right)
        XCTAssertTrue(waitUntil { self.entfernteStar.hasFocus }, "Der Fokus liegt auf dem Stern")
        entfernteFokusZeile(test, "Start")
        shot("\(test)-01-leer-fokus")
        entfernteAktion("goneOn")
        XCTAssertTrue(waitUntil(timeout: 15) { self.entfernteStar.label == "Aus Favoriten entfernen" }, "Der Stern leuchtet über die entfernte Fassung")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        entfernteFokusZeile(test, "goneOn")
        shot("\(test)-02-titel-modus-fokus")
        let heldOn = entfernteStar.hasFocus
        entfernteAktion("goneOff")
        XCTAssertTrue(waitUntil(timeout: 15) { self.entfernteStar.label == "Zu Favoriten hinzufügen" }, "Der Stern ist wieder leer")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        entfernteFokusZeile(test, "goneOff")
        shot("\(test)-03-zurueck-fokus")
        let heldOff = entfernteStar.hasFocus
        print("FOKUS: \(test) Urteil → \(heldOn && heldOff ? "Fokus hält" : "Fokus springt") (goneOn: \(heldOn), goneOff: \(heldOff))")
        XCTAssertTrue(heldOn, "goneOn: Fokus bleibt auf dem Stern")
        XCTAssertTrue(heldOff, "goneOff: Fokus bleibt auf dem Stern")
    }

    func testUT7b_EntfernteFassung_Moduswechsel_FokusBleibt() { runEntfernt("UT7b", fixture: "filmEntfernt", film: true) }
    func testUT7b_Xtream_EntfernteFassung_Moduswechsel_FokusBleibt() { runEntfernt("UT7b-xtream", fixture: "serieEntfernt", film: false) }
    func testUT7b_M3U_EntfernteFassung_Moduswechsel_FokusBleibt() { runEntfernt("UT7b-m3u", fixture: "m3uEntfernt", film: false) }
}

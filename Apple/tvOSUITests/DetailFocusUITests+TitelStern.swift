import XCTest
import notify

/// UT1 (B-908 P5b-3c, Schritt 0 „Durchstich“, Plan §29.23.5 mit D1 aus §29.24): Hält der Fokus auf dem Titel-Stern der Knopfreihe,
/// wenn sich das Deck unter ihm ändert? Geteilt in **bedienbar** (`devalue`, `restore` mit Fokus auf dem Stern) und **Jugendschutz**
/// (`lockOther` deckt die Seite ab; Wiedereintritt wie in UF7). Je Schritt eine Zeile „FOKUS: …“. Film (a), Xtream (b), M3U (c).
///
/// Prüfstand `TVVersionHarness`; `-UITestTVVersionTitleStar YES` öffnet nur die **Auswahl** des Sterns, das echte Schreib-Gate bleibt zu.
/// Die Aktionen kommen als Darwin-Mitteilung aus dem Testprozess. Läuft nicht in der CI.
extension DetailFocusUITests {
    private var starHasFocus: Bool { favorite.exists && favorite.hasFocus }

    private func post(_ action: String) {
        notify_post(TitelSternSteuerung.prefix + action)
    }

    private func focusedLabel() -> String {
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        return focused.exists ? "„\(focused.label)“" : "(nichts)"
    }

    private func logStern(_ test: String, _ step: String) {
        let star = favorite.exists ? "Stern „\(favorite.label)“" : "Stern fehlt"
        let state = "auf dem Stern: \(starHasFocus), \(star), Fassungsknopf: \(versionButton.exists), Reihe oben: \(rowIsAtTop)"
        let line = "FOKUS: \(test) \(step) → \(focusedLabel()) [\(state)]"
        print(line)
        XCTContext.runActivity(named: line) { _ in }
    }

    private func mainButton(film: Bool) -> XCUIElement { film ? primary : seriesMainButton }

    /// Hauptknopf → Details → Favorit wie UF1; Fokus am Ende auf dem Stern.
    private func walkToStar(_ test: String, film: Bool) {
        XCTAssertTrue(waitForFocus(mainButton(film: film)), "Startfokus auf dem Hauptknopf (Fokus: \(focusedLabel()))")
        XCTAssertTrue(versionButton.waitForExistence(timeout: 20), "Der Fassungsknopf steht in der Reihe")
        XCTAssertTrue(favorite.waitForExistence(timeout: 20), "Ein Stern steht in der Reihe")
        logStern(test, "Start")
        remote.press(.right)
        XCTAssertTrue(waitForFocus(details), "Details")
        remote.press(.right)
        XCTAssertTrue(waitUntil { self.starHasFocus }, "Favorit (Fokus: \(focusedLabel()))")
        logStern(test, "Stern erreicht")
    }

    private func runBedienbar(_ test: String, fixture: String, film: Bool) {
        continueAfterFailure = true
        launchFassung(fixture, extra: ["-UITestTVVersionTitleStar", "YES"])
        walkToStar(test, film: film)
        shot("\(test)-stern-leer-fokus")
        post("favoriteOn")
        XCTAssertTrue(waitUntil { self.favorite.label == "Aus Favoriten entfernen" }, "Der Stern füllt sich (Favorit auf Fassung B)")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        logStern(test, "favoriteOn")
        shot("\(test)-stern-gefuellt-fokus")
        let heldFilled = starHasFocus
        post("devalue")
        XCTAssertTrue(waitUntil(timeout: 15) { !self.versionButton.exists }, "Der Fassungsknopf entfällt (Deck entwertet)")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        logStern(test, "devalue")
        shot("\(test)-nach-devalue")
        let heldDevalue = starHasFocus
        post("restore")
        XCTAssertTrue(versionButton.waitForExistence(timeout: 20), "Der Fassungsknopf kehrt zurück (Deck wieder gültig)")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        logStern(test, "restore")
        shot("\(test)-nach-restore")
        let heldRestore = starHasFocus
        let verdict = (heldFilled && heldDevalue && heldRestore) ? "Fokus hält" : "Fokus springt"
        let detail = "favoriteOn: \(heldFilled), devalue: \(heldDevalue), restore: \(heldRestore)"
        print("FOKUS: \(test) Urteil bedienbar → \(verdict) (\(detail))")
        XCTAssertTrue(heldFilled, "favoriteOn: Fokus bleibt auf dem Stern")
        XCTAssertTrue(heldDevalue, "devalue: Fokus bleibt auf dem Stern")
        XCTAssertTrue(heldRestore, "restore: Fokus bleibt auf dem Stern")
        XCTAssertTrue(rowIsAtTop, "Seite oben")
    }

    /// Jugendschutz, **andere Fassung gesperrt** (`lockOther`): Gemessen (Lauf `ut1-slot.xcresult`), auch ohne Titel-Stern (Kontrolle): Das
    /// Seiten-Tor deckt die Seite **nicht** ab, wenn der Fokus auf dem Stern liegt; nur der Fassungsknopf entfällt, der Fokus bleibt auf dem
    /// Stern. Das weicht von UF7 ab (dort schloss das **offene Menü** und der Fokus fiel in die Tab-Leiste). Der Test hält den Befund fest.
    private func runJugendschutz(_ test: String, fixture: String, film: Bool, tab: String) {
        continueAfterFailure = true
        launchFassung(fixture, extra: ["-UITestTVVersionTitleStar", "YES", "-UITestTVVersionLocks", "YES"])
        walkToStar(test, film: film)
        post("lockOther")
        XCTAssertTrue(waitUntil(timeout: 20) { !self.versionButton.exists }, "Der Fassungsknopf entfällt (andere Fassung gesperrt)")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        logStern(test, "lockOther")
        shot("\(test)-nach-lockother")
        let tabButton = app.tabBars.buttons[tab]
        let inTabs = tabButton.exists && tabButton.hasFocus
        let holds = starHasFocus
        print("FOKUS: \(test) Urteil Jugendschutz (andere Fassung gesperrt) → \(holds ? "Fokus hält" : "Fokus springt"), Tab-Leiste: \(inTabs)")
        XCTAssertTrue(holds, "Der Fokus bleibt auf dem Stern (Fokus: \(focusedLabel()))")
        XCTAssertFalse(inTabs, "kein Abdecken durch das Seiten-Tor (Fokus: \(focusedLabel()))")
        XCTAssertTrue(rowIsAtTop, "Seite oben")
    }

    /// Jugendschutz, **gezeigte Fassung gesperrt** (`lockCurrent`, nur Film und Xtream: Der Prüfstand sperrt für die M3U-Seite kein Seiten-Tor):
    /// Das Seiten-Tor zeigt die Sperrtafel, die Seite samt Stern ist weg, der Fokus liegt gemessen **sofort** auf „PIN eingeben“ (nicht in der
    /// Tab-Leiste wie in UF7, wo das Menü schloss).
    private func runJugendschutzAktuelle(_ test: String, fixture: String, film: Bool) {
        continueAfterFailure = true
        launchFassung(fixture, extra: ["-UITestTVVersionTitleStar", "YES", "-UITestTVVersionLocks", "YES"])
        walkToStar(test, film: film)
        post("lockCurrent")
        XCTAssertTrue(app.buttons["PIN eingeben"].waitForExistence(timeout: 20), "Das Seiten-Tor zeigt „PIN eingeben“")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        logStern(test, "lockCurrent")
        shot("\(test)-nach-lockcurrent")
        XCTAssertFalse(favorite.exists, "Die Seite samt Stern ist weg")
        let pin = app.buttons["PIN eingeben"]
        print("FOKUS: \(test) Urteil Jugendschutz (gezeigte Fassung gesperrt) → Fokus sofort auf „PIN eingeben“: \(pin.hasFocus)")
        XCTAssertTrue(pin.hasFocus, "Der Fokus liegt auf „PIN eingeben“ (Fokus: \(focusedLabel()))")
    }

    /// Kontrolle Jugendschutz (eine Variable): derselbe Ablauf **ohne** Titel-Stern. Zeigt, wohin der Fokus bei `lockOther` fällt, wenn der
    /// heutige Stern steht — unabhängig vom Stern-Platz (Seitentor oder Stern?).
    func testUT1a_Kontrolle_Jugendschutz_OhneTitelStern() {
        continueAfterFailure = true
        launchFassung("film2", extra: ["-UITestTVVersionLocks", "YES"])
        walkToStar("UT1a-KontrolleJS", film: true)
        post("lockOther")
        XCTAssertTrue(waitUntil(timeout: 20) { !self.versionButton.exists }, "Der Fassungsknopf entfällt (andere Fassung gesperrt)")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        logStern("UT1a-KontrolleJS", "lockOther")
        let tabButton = app.tabBars.buttons["Film"]
        print("FOKUS: UT1a-KontrolleJS Abdeckung → Fokus in der Tab-Leiste: \(tabButton.exists && tabButton.hasFocus)")
        remote.press(.down)
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        logStern("UT1a-KontrolleJS", "Wiedereintritt (Runter)")
    }

    /// UT1d: Liegt der Favorit auf der **anderen** Fassung, meldet der Stern der gezeigten Fassung „Aus Favoriten entfernen“.
    private func runAndereFassung(_ test: String, fixture: String, film: Bool) {
        continueAfterFailure = true
        launchFassung(fixture, extra: ["-UITestTVVersionTitleStar", "YES", "-UITestTVVersionFavoriteOther", "YES"])
        walkToStar(test, film: film)
        XCTAssertTrue(waitUntil { self.favorite.label == "Aus Favoriten entfernen" }, "Der Stern meldet „Aus Favoriten entfernen“ (Fokus: \(focusedLabel()))")
        logStern(test, "Favorit auf anderer Fassung")
        shot("\(test)-andere-fassung-gefuellt")
        XCTAssertTrue(starHasFocus, "Der Fokus liegt auf dem Stern")
    }

    func testUT1d_Film_FavoritAufAndererFassung() { runAndereFassung("UT1d-film", fixture: "film2", film: true) }
    func testUT1d_Xtream_FavoritAufAndererFassung() { runAndereFassung("UT1d-xtream", fixture: "serie2", film: false) }
    func testUT1d_M3U_FavoritAufAndererFassung() { runAndereFassung("UT1d-m3u", fixture: "m3u2", film: false) }

    func testUT1a_Film_Bedienbar() { runBedienbar("UT1a", fixture: "film2", film: true) }
    func testUT1a_Film_Jugendschutz() { runJugendschutz("UT1a", fixture: "film2", film: true, tab: "Film") }
    func testUT1a_Film_JugendschutzAktuelle() { runJugendschutzAktuelle("UT1a-aktuell", fixture: "film2", film: true) }
    func testUT1b_Xtream_JugendschutzAktuelle() { runJugendschutzAktuelle("UT1b-aktuell", fixture: "serie2", film: false) }
    func testUT1b_Xtream_Bedienbar() { runBedienbar("UT1b", fixture: "serie2", film: false) }
    func testUT1b_Xtream_Jugendschutz() { runJugendschutz("UT1b", fixture: "serie2", film: false, tab: "Serie") }
    func testUT1c_M3U_Bedienbar() { runBedienbar("UT1c", fixture: "m3u2", film: false) }
    func testUT1c_M3U_Jugendschutz() { runJugendschutz("UT1c", fixture: "m3u2", film: false, tab: "Serie") }
}

/// Der Namensraum der Darwin-Mitteilungen des Prüfstands (`TVVersionFixture.notificationPrefix`; die UI-Tests sehen die App-Typen nicht).
private enum TitelSternSteuerung {
    static let prefix = "de.lokalwerk.luminatv.uitest.tvversion."
}

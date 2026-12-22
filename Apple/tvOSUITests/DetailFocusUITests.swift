import XCTest

/// Fokuswege der Film-Detailseite auf dem Apple TV (B-898 R6a, Projektregel „tvOS: Fokusweg testen“).
///
/// Die App zeigt mit `-UITestTVDetail <Fall>` (nur DEBUG, `TVDetailFixture`) die echte
/// `TVMovieDetailLayout` samt Info-Blatt mit erfundenen lokalen Werten — ohne Quelle, ohne Netz. Der
/// Prüfstand hat eine Tab-Leiste mit zwei Reitern (Film aktiv), damit „Runter aus der Tab-Leiste“ prüfbar ist.
/// Geprüft sind die Schritte 1 bis 8 des Fokusprotokolls (Plan R6, 5.3): Startfokus, Reihe, Tab-Leiste,
/// Info-Blatt, Besetzung und Regie, Fortsetzen mit vier Knöpfen, Sofortdruck bei offenem Fortschritt. Schritt 4 mit
/// langem Text und ohne Beschreibung steht in `DetailFocusUITests+Info`.
///
/// Jeder Schritt landet als Zeile „FOKUS: …“ im Protokoll. Ist `R6_SHOT_DIR` gesetzt (als
/// `TEST_RUNNER_R6_SHOT_DIR`), legt der Test seine Bildschirmfotos zusätzlich dort als PNG ab;
/// `R6_SHOT_SUFFIX` hängt „-dark“ o. Ä. an. Texte statt Kennungen: Sprache per Launch-Argument Deutsch.
/// Läuft nicht in der CI (wie die übrigen tvOS-UI-Tests).
@MainActor
final class DetailFocusUITests: XCTestCase {
    lazy var app = XCUIApplication()
    let remote = XCUIRemote.shared

    var primary: XCUIElement { button(startingWith: "Abspielen", or: "Fortsetzen") }
    var details: XCUIElement { button(startingWith: "Details") }
    private var restart: XCUIElement { button(startingWith: "Neu starten") }
    var favorite: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == 'Zu Favoriten hinzufügen' OR label == 'Aus Favoriten entfernen'")).firstMatch
    }
    var filmTab: XCUIElement { app.tabBars.buttons["Film"] }
    private var lastPlay: String {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Wiedergabe: '")).firstMatch.label
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // MARK: - Abläufe

    /// Schritt 1 und 2: Startfokus auf dem Hauptknopf, Seite oben; rechts durch die Reihe und zurück, am Rand
    /// bewegt sich nichts.
    func testStartfokusUndReihe() {
        launch(.rich)
        XCTAssertTrue(waitForFocus(primary), "Startfokus liegt auf „Abspielen“")
        XCTAssertTrue(isPageAtTop, "Seite oben: Knopfreihe am Bühnenfuß")
        logFocus("1 Start")
        shot("01-rich")
        remote.press(.right)
        XCTAssertTrue(waitForFocus(details), "Rechts von „Abspielen“ liegt „Details“")
        remote.press(.right)
        XCTAssertTrue(waitForFocus(favorite), "Danach der Favorit")
        remote.press(.right)
        XCTAssertTrue(waitForFocus(favorite), "Am rechten Rand bleibt der Fokus stehen")
        logFocus("2 Rand rechts")
        XCTAssertTrue(isPageAtTop, "Die Seite bewegt sich in der Reihe nicht")
        shot("02-fokus-favorit")
        for _ in 0..<3 { remote.press(.left) }
        XCTAssertTrue(waitForFocus(primary), "Zurück auf „Abspielen“")
        remote.press(.left)
        XCTAssertTrue(waitForFocus(primary), "Am linken Rand bleibt der Fokus stehen")
        logFocus("2 Rand links")
    }

    /// Schritt 3: Hoch führt direkt in die Tab-Leiste; Runter landet auf dem Hauptknopf — auch von rechts.
    func testTabLeisteHochUndRunter() {
        launch(.rich)
        XCTAssertTrue(waitForFocus(primary))
        remote.press(.up)
        XCTAssertTrue(waitForFocus(filmTab), "Hoch von „Abspielen“ führt direkt in die Tab-Leiste")
        logFocus("3 Hoch")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        remote.press(.down)
        XCTAssertTrue(waitForFocus(primary), "Runter aus der Tab-Leiste landet auf „Abspielen“")
        logFocus("3 Runter")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        remote.press(.right)
        // Nach dem Eintritt über die Brücke nimmt die Fokus-Engine die erste Eingabe verzögert an.
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        XCTAssertTrue(waitForFocus(details), "Rechts von „Abspielen“ nach dem Eintritt aus der Tab-Leiste")
        remote.press(.right)
        XCTAssertTrue(waitForFocus(favorite))
        remote.press(.up)
        // Von rechts außen kann Hoch auch auf „Start“ landen; dann zurück auf „Film“ (dessen Inhalt wird geprüft).
        XCTAssertTrue(waitForFocus(anyOf: [filmTab, app.tabBars.buttons["Start"]]), "Hoch vom Favoriten erreicht die Tab-Leiste")
        if !filmTab.hasFocus {
            remote.press(.right)
            XCTAssertTrue(waitForFocus(filmTab))
        }
        // Die Tab-Leiste braucht nach „Hoch“ einen Moment, bis sie Eingaben annimmt (Menschen drücken langsamer).
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        remote.press(.down)
        XCTAssertTrue(waitForFocus(primary), "Auch nach dem Favoriten: Runter landet auf „Abspielen“")
        logFocus("3 Runter nach Favorit")
    }

    /// Schritt 4: „Details“ öffnet das Info-Blatt („Über den Film“); Menü führt zurück auf „Details“.
    func testInfoBlattUndRueckkehr() {
        launch(.rich)
        XCTAssertTrue(waitForFocus(primary))
        remote.press(.right)
        XCTAssertTrue(waitForFocus(details))
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Über den Film"].waitForExistence(timeout: 10), "Überschrift „Über den Film“")
        let firstBlock = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Nach dreißig Jahren'")).firstMatch
        XCTAssertTrue(waitForFocus(firstBlock), "Fokus auf dem ersten Leseblock der Beschreibung")
        logFocus("4 Info-Blatt")
        shot("03-info-blatt")
        remote.press(.menu)
        XCTAssertTrue(waitForFocus(details), "Menü führt zurück auf „Details“")
        logFocus("4 Zurück")
    }

    /// Schritt 5 und 6: Runter in die Besetzung (Seite scrollt), fünfmal rechts, Hoch auf den Hauptknopf (Seite
    /// ganz oben); weiter runter bis „Regie · Drehbuch“ und zurück.
    func testBesetzungUndRegie() {
        launch(.rich)
        XCTAssertTrue(waitForFocus(primary))
        remote.press(.down)
        let firstCast = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Fenna Ostwald'")).firstMatch
        XCTAssertTrue(waitForFocus(firstCast), "Runter von „Abspielen“ führt in die Besetzung")
        logFocus("5 Besetzung")
        shot("04-besetzung")
        for _ in 0..<5 { remote.press(.right) }
        logFocus("5 fünfmal rechts")
        remote.press(.up)
        XCTAssertTrue(waitForFocus(primary), "Hoch aus der Besetzung landet auf „Abspielen“")
        XCTAssertTrue(waitForPageAtTop(), "Seite ganz oben")
        logFocus("5 Hoch")
        remote.press(.down)
        XCTAssertTrue(waitForFocus(firstCast))
        remote.press(.down)
        let crew = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Regie'")).firstMatch
        XCTAssertTrue(waitForFocus(crew), "Weiter runter: „Regie · Drehbuch“")
        logFocus("6 Regie")
        remote.press(.up)
        XCTAssertTrue(waitForFocus(firstCast), "Hoch von „Regie · Drehbuch“ führt zurück in die Besetzung")
        remote.press(.up)
        XCTAssertTrue(waitForFocus(primary), "Zurück bis zum Hauptknopf")
        XCTAssertTrue(waitForPageAtTop())
    }

    /// Schritt 7: Fortsetzungspunkt — vier Knöpfe, Beschriftungen ungekürzt, „Neu starten“ startet von vorn.
    func testFortsetzenMitVierKnoepfen() {
        launch(.resume)
        XCTAssertTrue(waitForFocus(primary), "Startfokus auf „Fortsetzen“")
        XCTAssertTrue(primary.label.hasPrefix("Fortsetzen"))
        XCTAssertTrue(app.staticTexts["Fortsetzen · 78 Min übrig"].exists, "Beschriftung mit Restzeit, ungekürzt")
        XCTAssertTrue(restart.exists && details.exists && favorite.exists, "Alle vier Knöpfe stehen")
        logFocus("7 Start")
        shot("05-fortsetzen")
        remote.press(.right)
        XCTAssertTrue(waitForFocus(restart))
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.lastPlay == "Wiedergabe: von vorn" }, "„Neu starten“ startet von vorn: \(lastPlay)")
        logFocus("7 Neu starten")
    }

    /// Schritt 8: Sofortdruck bei noch offenem Fortschritt — kein Start, die Wahl erscheint.
    func testSofortdruckBeiOffenemFortschritt() {
        launch(.resumeSlow)
        XCTAssertTrue(waitForFocus(primary))
        remote.press(.select)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(lastPlay, "Wiedergabe: keiner", "Kein stiller Start trotz Fortsetzungspunkt")
        XCTAssertTrue(restart.waitForExistence(timeout: 10), "Die Wahl „Neu starten“ erscheint")
        XCTAssertEqual(lastPlay, "Wiedergabe: keiner", "Auch danach kein Doppelstart")
        XCTAssertTrue(waitForFocus(primary), "Der Fokus bleibt auf dem Hauptknopf")
        logFocus("8 nach Sofortdruck")
    }

    /// Zustände: Laden (Ladeanzeige, Hauptknopf fokussiert) und Fehler (Meldung, „Abspielen“ bleibt aktiv).
    func testLadenUndFehler() {
        launch(.loading)
        XCTAssertTrue(waitForFocus(primary), "Beim Laden trägt der Hauptknopf den Fokus")
        XCTAssertTrue(app.activityIndicators.firstMatch.exists || app.progressIndicators.firstMatch.exists, "Ladeanzeige")
        logFocus("Laden")
        shot("06-laden")
        app.terminate()
        launch(.failed)
        XCTAssertTrue(app.staticTexts["Die Filminformationen konnten nicht geladen werden."].waitForExistence(timeout: 15))
        XCTAssertTrue(waitForFocus(primary), "Bei Fehler bleibt „Abspielen“ fokussierbar")
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.lastPlay == "Wiedergabe: automatisch" }, "„Abspielen“ startet: \(lastPlay)")
        logFocus("Fehler")
        shot("07-fehler")
    }

    /// Bildschirmfotos der Sichtprüfung: weißes Testbild, kleines Plakat, ohne Bild (Aufbau und Modus über
    /// die Startargumente des Aufrufers, siehe `R6_ARRANGEMENT`).
    func testSichtprobe() {
        for fixture in [Fixture.white, .smallPoster, .noImage] {
            launch(fixture)
            XCTAssertTrue(waitForFocus(primary))
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            shot("10-\(fixture.rawValue)")
            app.terminate()
        }
    }

    // MARK: - Hilfen

    enum Fixture: String {
        case rich, white, smallPoster, noImage, resume, resumeSlow, loading, failed
        case ratings, ratingsNoIMDb, ratingsWrap, ratingsFallback, ratingsArrive, ratingsArriveLone
    }

    func launch(_ fixture: Fixture) {
        let environment = ProcessInfo.processInfo.environment
        var arguments = ["-UITestTVDetail", fixture.rawValue, "-AppleLanguages", "(de)", "-AppleLocale", "de_DE",
            "-debugTitleGroupingReadGate", "NO", "-debugTitleGroupingWriteGate", "NO"
        ]
        if environment["R6_ARRANGEMENT"] == "poster" { arguments += ["-artworkPresentationDetailStyle", "poster"] } else {
            arguments += ["-artworkPresentationDetailStyle", "backdrop"]
        }
        // Ohne Angabe gilt die Darstellung des Simulators; `R6_STYLE=Light|Dark` erzwingt eine.
        if let style = environment["R6_STYLE"], !style.isEmpty { arguments += ["-UITestTVDetailStyle", style.lowercased()] }
        if environment["R6_REDUCE_MOTION"] == "1" { arguments += ["-UIAccessibilityReduceMotionEnabled", "1"] }
        app.launchArguments = arguments
        app.launch()
        // Der Prüfstand sitzt in einer Tab-Leiste, die beim Start den Fokus nimmt (in der App wird die Detailseite
        // gepusht und der Fokus beginnt im Inhalt). „Runter“ bringt ihn dorthin — derselbe Weg wie Schritt 3.
        guard primary.waitForExistence(timeout: 30) else { return }
        if waitUntil(timeout: 3, { self.filmTab.exists && self.filmTab.hasFocus }) { remote.press(.down) }
    }

    private func button(startingWith first: String, or second: String? = nil) -> XCUIElement {
        let format = second == nil ? "label BEGINSWITH %@" : "label BEGINSWITH %@ OR label BEGINSWITH %@"
        let predicate = second == nil ? NSPredicate(format: format, first) : NSPredicate(format: format, first, second ?? "")
        return app.buttons.matching(predicate).firstMatch
    }

    /// Steht die Seite ganz oben? Die Knopfreihe sitzt dann `bottomInset` über dem Bühnenfuß (≥ 900 pt).
    var isPageAtTop: Bool { primary.exists && primary.frame.minY >= 900 }

    func waitForPageAtTop(timeout: TimeInterval = 5) -> Bool { waitUntil(timeout: timeout) { self.isPageAtTop } }

    func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        } while Date() < deadline
        return false
    }

    func waitForFocus(_ element: XCUIElement, timeout: TimeInterval = 6) -> Bool {
        waitForFocus(anyOf: [element], timeout: timeout)
    }

    func waitForFocus(anyOf elements: [XCUIElement], timeout: TimeInterval = 6) -> Bool {
        waitUntil(timeout: timeout) { elements.contains { $0.exists && $0.hasFocus } }
    }

    func logFocus(_ step: String) {
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        let label = focused.exists ? focused.label : "(nichts)"
        let line = "FOKUS: \(step) → \(label) [Hauptknopf minY \(primary.exists ? Int(primary.frame.minY) : -1)]"
        print(line)
        XCTContext.runActivity(named: line) { _ in }
    }

    func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let directory = ProcessInfo.processInfo.environment["R6_SHOT_DIR"], !directory.isEmpty else { return }
        let suffix = ProcessInfo.processInfo.environment["R6_SHOT_SUFFIX"] ?? ""
        let url = URL(fileURLWithPath: directory).appendingPathComponent("\(name)\(suffix).png")
        do {
            try screenshot.pngRepresentation.write(to: url)
        } catch {
            XCTFail("Bildschirmfoto \(name) nicht abgelegt: \(error)")
        }
    }
}

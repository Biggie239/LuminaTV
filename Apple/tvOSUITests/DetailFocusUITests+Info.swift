import XCTest

/// Fokuswege des Info-Blatts hinter „Details“ auf dem Apple TV (B-898 R6c, Protokollschritt 4, Plan R6 5.3 und 4.4),
/// Erweiterung von `DetailFocusUITests`. Film (`-UITestTVDetail`) und Serie (`-UITestTVSeries`) nutzen dasselbe Blatt.
///
/// Geprüft sind:
/// - „Details“ öffnet das Blatt, der Fokus liegt auf dem **ersten Leseblock**, „Menü“ führt zurück auf „Details“;
/// - langer Text mit mehreren Leseblöcken: jeder ist per „Runter“ erreichbar, der letzte vollständig sichtbar, danach
///   die Besetzung und „Regie · Drehbuch“, und der Weg zurück nach oben;
/// - ohne Beschreibung, ohne Besetzung, ohne Regie: keine Sackgasse — „Menü“ führt zurück, die App wird nicht verlassen.
extension DetailFocusUITests {
    // MARK: - Film

    // „Details“ öffnet das Blatt mit Fokus auf dem ersten Leseblock: `testInfoBlattUndRueckkehr` (Film, Hauptdatei).

    func testFilmInfoBlattLangerTextJederBlockErreichbar() {
        launchInfo(.film, "infoLong")
        openInfo(.film)
        walkThroughLongText(kind: .film)
    }

    func testFilmInfoBlattOhneBeschreibungUndBesetzungKeineSackgasse() {
        launchInfo(.film, "infoEmpty")
        openInfo(.film)
        XCTAssertTrue(app.staticTexts["Über den Film"].waitForExistence(timeout: 10))
        shot("32-film-info-leer")
        logFocus("4 Film Info-Blatt leer")
        remote.press(.menu)
        XCTAssertTrue(waitForFocus(detailsButton(.film)), "Menü führt zurück auf „Details“, die App bleibt offen")
    }

    // MARK: - Serie

    func testSerieInfoBlattBeginntAufDemErstenLeseblock() {
        launchInfo(.serie, "rich")
        openInfo(.serie)
        XCTAssertTrue(waitForFocus(block("Nach dreißig Jahren")), "Fokus auf dem ersten Leseblock (\(focusedLabel()))")
        XCTAssertTrue(app.staticTexts["Über die Serie"].exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Staffeln'")).firstMatch.exists, "Meta mit Staffelzahl")
        logFocus("4 Serie Info-Blatt")
        shot("40-serie-info")
        remote.press(.menu)
        XCTAssertTrue(waitForFocus(detailsButton(.serie)), "Menü führt zurück auf „Details“")
    }

    func testSerieInfoBlattLangerTextJederBlockErreichbar() {
        launchInfo(.serie, "infoLong")
        openInfo(.serie)
        walkThroughLongText(kind: .serie)
    }

    func testSerieInfoBlattOhneBeschreibungUndBesetzungKeineSackgasse() {
        launchInfo(.serie, "infoEmpty")
        openInfo(.serie)
        XCTAssertTrue(app.staticTexts["Über die Serie"].waitForExistence(timeout: 10))
        shot("42-serie-info-leer")
        logFocus("4 Serie Info-Blatt leer")
        remote.press(.menu)
        XCTAssertTrue(waitForFocus(detailsButton(.serie)), "Menü führt zurück auf „Details“, die App bleibt offen")
    }

    /// Nur Regie und Drehbuch, ohne Beschreibung und Besetzung: Der Fokus startet auf „Regie · Drehbuch“, Menü führt
    /// zurück auf „Details“.
    func testSerieInfoBlattNurRegieStartetAufDerRegieZeile() {
        launchInfo(.serie, "infoCrewOnly")
        openInfo(.serie)
        XCTAssertTrue(app.staticTexts["Über die Serie"].waitForExistence(timeout: 10))
        XCTAssertTrue(waitForFocus(block("Regie")), "Startfokus auf „Regie · Drehbuch“ (\(focusedLabel()))")
        shot("43-serie-info-nur-regie")
        logFocus("4 Serie Info-Blatt nur Regie")
        remote.press(.menu)
        XCTAssertTrue(waitForFocus(detailsButton(.serie)), "Menü führt zurück auf „Details“")
    }

    // MARK: - Hilfen

    enum InfoKind { case film, serie }

    /// Alle zehn Absätze von „runter“ erreichbar; der letzte vollständig im Bild; danach Besetzung, „Regie · Drehbuch“;
    /// zurück nach oben auf den ersten Block.
    private func walkThroughLongText(kind: InfoKind) {
        let prefix = kind == .film ? "30" : "40"
        XCTAssertTrue(waitForFocus(block("Absatz 1:")), "Fokus auf dem ersten Leseblock (\(focusedLabel()))")
        shot("\(prefix)-lang-anfang")
        for number in 2...10 {
            remote.press(.down)
            XCTAssertTrue(waitForFocus(block("Absatz \(number):")), "Runter erreicht Absatz \(number) (\(focusedLabel()))")
        }
        let last = block("Absatz 10:")
        // Das Bild des Fernsehers ist 1080 pt hoch; der Block muss ganz darin stehen (Fokus-Scroll bringt ihn herein).
        XCTAssertTrue(waitUntil { last.frame.minY >= 0 && last.frame.maxY <= 1_080 }, "Der letzte Block ist ganz sichtbar: \(last.frame)")
        XCTAssertTrue(last.label.contains("Schlusssatz"), "Der letzte Block trägt den Schluss des Textes")
        logFocus("4 langer Text, letzter Block")
        shot("\(prefix)-lang-ende")
        remote.press(.down)
        // „Runter“ trifft die Kachel, die dem Block geometrisch am nächsten liegt (nicht zwingend die erste).
        XCTAssertTrue(waitUntil { self.focusedLabel().hasSuffix(", Rolle") }, "Nach dem Text folgt die Besetzung (\(focusedLabel()))")
        remote.press(.down)
        XCTAssertTrue(waitForFocus(block("Regie")), "Danach „Regie · Drehbuch“ (\(focusedLabel()))")
        let created = block("Regie")
        XCTAssertTrue(waitUntil { created.frame.maxY <= 1_080 }, "„Regie · Drehbuch“ ist sichtbar: \(created.frame)")
        shot("\(prefix)-lang-fuss")
        for _ in 0..<14 where !block("Absatz 1:").hasFocus {
            remote.press(.up)
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        XCTAssertTrue(waitForFocus(block("Absatz 1:")), "Hoch führt zurück auf den ersten Block (\(focusedLabel()))")
        XCTAssertTrue(waitUntil { self.block("Absatz 1:").frame.minY >= 0 }, "Der Anfang steht wieder im Bild")
        remote.press(.menu)
        XCTAssertTrue(waitForFocus(detailsButton(kind)), "Menü führt zurück auf „Details“")
    }

    private func block(_ prefix: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }

    private func focusedLabel() -> String {
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        return focused.exists ? focused.label : "(nichts)"
    }

    private func detailsButton(_ kind: InfoKind) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Details'")).firstMatch
    }

    /// Startet den Prüfstand des Falls und bringt den Fokus aus der Tab-Leiste in den Inhalt.
    private func launchInfo(_ kind: InfoKind, _ fixture: String) {
        let environment = ProcessInfo.processInfo.environment
        var arguments = [kind == .film ? "-UITestTVDetail" : "-UITestTVSeries", fixture, "-AppleLanguages", "(de)", "-AppleLocale", "de_DE",
            "-debugTitleGroupingReadGate", "NO", "-debugTitleGroupingWriteGate", "NO"
        ]
        arguments += ["-artworkPresentationDetailStyle", environment["R6_ARRANGEMENT"] == "poster" ? "poster" : "backdrop"]
        if let style = environment["R6_STYLE"], !style.isEmpty { arguments += ["-UITestTVDetailStyle", style.lowercased()] }
        if environment["R6_REDUCE_MOTION"] == "1" { arguments += ["-UIAccessibilityReduceMotionEnabled", "1"] }
        app.launchArguments = arguments
        app.launch()
        let tab = app.tabBars.buttons[kind == .film ? "Film" : "Serie"]
        guard detailsButton(kind).waitForExistence(timeout: 30) else { return }
        if waitUntil(timeout: 3, { tab.exists && tab.hasFocus }) { remote.press(.down) }
    }

    /// Von der Bühne auf „Details“ und öffnen.
    private func openInfo(_ kind: InfoKind) {
        let details = detailsButton(kind)
        for _ in 0..<3 where !details.hasFocus {
            remote.press(.right)
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        }
        XCTAssertTrue(waitForFocus(details), "Fokus auf „Details“ (\(focusedLabel()))")
        remote.press(.select)
    }
}

import XCTest

/// Fremdwertungen auf der Film-Detailseite des Apple TV (B-909 PR 5), Erweiterung von `DetailFocusUITests`.
///
/// Die Kapseln kommen im Prüfstand (`-UITestTVDetail ratings | ratingsNoIMDb | ratingsWrap | ratingsFallback`, `TVDetailFixture`) aus dem
/// **echten** Zusammensetzer mit erfundenen Werten — kein Netz, kein Schlüssel. Geprüft sind die Ansage je Kapsel, dass
/// Kapseln nicht fokussierbar sind, der unveränderte Fokusweg und der Umbruch auf zwei Zeilen. Läuft nicht in der CI.
extension DetailFocusUITests {
    /// Die Kapseln der Wertungsreihe (Elemente, deren Ansage mit „Bewertung“ beginnt).
    private var ratingElements: XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Bewertung'"))
    }

    /// Mit Fremdwertungen: jede Kapsel wird mit Quelle und Wert angesagt, ist **nicht fokussierbar**, und der Fokusweg
    /// ist derselbe wie ohne (Startfokus „Abspielen“, rechts „Details“ und Favorit, Seite oben).
    func testFremdwertungenAnsageUndFokusweg() {
        launch(.ratings)
        XCTAssertTrue(waitForFocus(primary), "Startfokus liegt auf „Abspielen“")
        XCTAssertTrue(isPageAtTop, "Seite oben: Knopfreihe am Bühnenfuß")
        let labels = ["Bewertung IMDb 7,8 von 10", "Bewertung Rotten Tomatoes 93 Prozent",
                      "Bewertung Metacritic 74 von 100", "Bewertung Letterboxd 3,8 von 5"]
        for label in labels {
            let element = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
            XCTAssertTrue(element.exists, "Ansage „\(label)“")
            XCTAssertFalse(element.hasFocus, "Kapseln sind nicht fokussierbar")
        }
        XCTAssertEqual(ratingElements.count, 4, "TMDB-Kapsel entfällt, vier Fremdwertungen")
        logFocus("Wertungen 1 Start")
        shot("30-wertungen")
        remote.press(.right)
        XCTAssertTrue(waitForFocus(details), "Rechts von „Abspielen“ liegt „Details“")
        remote.press(.right)
        XCTAssertTrue(waitForFocus(favorite), "Danach der Favorit")
        remote.press(.right)
        XCTAssertTrue(waitForFocus(favorite), "Am rechten Rand bleibt der Fokus stehen")
        XCTAssertTrue(isPageAtTop, "Die Seite bewegt sich in der Reihe nicht")
        logFocus("Wertungen 2 Rand rechts")
        remote.press(.up)
        XCTAssertTrue(waitForFocus(anyOf: [filmTab, app.tabBars.buttons["Start"]]), "Hoch führt in die Tab-Leiste, nicht in die Kapseln")
        logFocus("Wertungen 3 Hoch")
    }

    /// Ohne IMDb bleibt die TMDB-Kapsel vorn (mit Logo, Ansage „Bewertung TMDB 7,4“), der Klecks unter 60 %.
    func testWertungenOhneIMDb() {
        launch(.ratingsNoIMDb)
        XCTAssertTrue(waitForFocus(primary))
        XCTAssertEqual(ratingElements.count, 3)
        for label in ["Bewertung TMDB 7,4", "Bewertung Rotten Tomatoes 41 Prozent", "Bewertung Metacritic 74 von 100"] {
            XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch.exists, label)
        }
        shot("31-wertungen-ohne-imdb")
    }

    /// Platzmangel (Zeile im Prüfstand auf 480 pt verengt): Die Reihe bricht mit echten Logos auf zwei Zeilen um, nichts
    /// verlässt die Breite, die Knopfreihe bleibt.
    func testWertungenBrechenAufZweiZeilenUm() {
        launch(.ratingsWrap)
        XCTAssertTrue(waitForFocus(primary))
        let frames = (0..<ratingElements.count).map { ratingElements.element(boundBy: $0).frame }
        XCTAssertGreaterThanOrEqual(frames.count, 2)
        XCTAssertEqual(Set(frames.map { Int($0.minY) }).count, 2, "Genau zwei Zeilen: \(frames)")
        XCTAssertLessThanOrEqual(frames.map(\.maxX).max() ?? 0, 80 + 480 + 1, "Innerhalb der verengten Zeile")
        XCTAssertTrue(isPageAtTop, "Die Knopfreihe bleibt am Bühnenfuß")
        logFocus("Wertungen Umbruch")
        shot("32-wertungen-umbruch")
    }

    // MARK: - Serie

    /// Serie mit Fremdwertungen (`-UITestTVSeries ratings`): drei Kapseln (Serien tragen bei MDBList keine
    /// Letterboxd-Wertung), nicht fokussierbar, der Hauptknopf trägt den Startfokus, die Seite steht oben.
    func testSerieFremdwertungen() {
        launchSeriesRatings("ratings")
        let primarySeries = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Weiter' OR label BEGINSWITH 'Von vorn'")).firstMatch
        XCTAssertTrue(waitForFocus(primarySeries), "Startfokus liegt auf dem Hauptknopf")
        XCTAssertEqual(ratingElements.count, 3, "IMDb, Rotten Tomatoes, Metacritic — ohne TMDB und Letterboxd")
        for label in ["Bewertung IMDb 7,8 von 10", "Bewertung Rotten Tomatoes 93 Prozent",
                      "Bewertung Metacritic 74 von 100"] {
            let element = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
            XCTAssertTrue(element.exists, "Ansage „\(label)“")
            XCTAssertFalse(element.hasFocus)
        }
        XCTAssertTrue(waitUntil { primarySeries.frame.minY >= 900 }, "Seite oben")
        logFocus("Serie Wertungen")
        shot("33-serie-wertungen")
    }

    /// Serie, Platzmangel: zwei Zeilen, nichts über den rechten Sicherheitsrand.
    func testSerieWertungenBrechenUm() {
        launchSeriesRatings("ratingsWrap")
        XCTAssertTrue(ratingElements.firstMatch.waitForExistence(timeout: 30))
        let frames = (0..<ratingElements.count).map { ratingElements.element(boundBy: $0).frame }
        XCTAssertEqual(frames.count, 3, "IMDb, Rotten Tomatoes, Metacritic — keine Kapsel entfällt: \(frames)")
        XCTAssertEqual(Set(frames.map { Int($0.minY) }).count, 2, "Genau zwei Zeilen: \(frames)")
        // Zeilenbreite 320 pt wie `TVSeriesDetailHarness.ratingsWrapWidth` (UI-Test sieht den App-Code nicht).
        XCTAssertLessThanOrEqual(frames.map(\.maxX).max() ?? 0, 80 + 320 + 1)
        shot("34-serie-wertungen-umbruch")
    }

    private func launchSeriesRatings(_ fixture: String) {
        let environment = ProcessInfo.processInfo.environment
        var arguments = ["-UITestTVSeries", fixture, "-AppleLanguages", "(de)", "-AppleLocale", "de_DE",
            "-debugTitleGroupingReadGate", "NO", "-debugTitleGroupingWriteGate", "NO"
        ]
        arguments += ["-artworkPresentationDetailStyle", environment["R6_ARRANGEMENT"] == "poster" ? "poster" : "backdrop"]
        if let style = environment["R6_STYLE"], !style.isEmpty { arguments += ["-UITestTVDetailStyle", style.lowercased()] }
        app.launchArguments = arguments
        app.launch()
        let seriesTab = app.tabBars.buttons["Serie"]
        guard seriesTab.waitForExistence(timeout: 30) else { return }
        if waitUntil(timeout: 3, { seriesTab.hasFocus }) { remote.press(.down) }
    }

    // MARK: - Kein Sprung beim Eintreffen

    /// Titel und Knopfreihe behalten ihre Plätze, wenn die Wertungen eintreffen — mit vier Fremdwertungen (Verbindung)
    /// und mit der einen Kapsel von heute (ohne Verbindung). Gemessen wird die Oberkante des Titels und der Knopfreihe
    /// vor dem Eintreffen (leere, reservierte Zeile) und danach.
    func testWertungenTreffenEinOhneSprung() {
        for fixture in [Fixture.ratingsArrive, .ratingsArriveLone] {
            launch(fixture)
            let title = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Film, '")).firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 30))
            XCTAssertTrue(waitForFocus(primary))
            XCTAssertEqual(ratingElements.count, 0, "\(fixture): vor dem Eintreffen keine Kapsel")
            let before = (title.frame.minY, primary.frame.minY)
            shot("35-\(fixture.rawValue)-vorher")
            XCTAssertTrue(waitUntil(timeout: 20) { self.ratingElements.count > 0 }, "\(fixture): Wertungen treffen ein")
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            let after = (title.frame.minY, primary.frame.minY)
            print("MESSUNG \(fixture.rawValue): Titel \(before.0) → \(after.0), Knopfreihe \(before.1) → \(after.1)")
            XCTAssertEqual(after.0, before.0, accuracy: 0.5, "\(fixture): Titel springt nicht")
            XCTAssertEqual(after.1, before.1, accuracy: 0.5, "\(fixture): Knopfreihe springt nicht")
            shot("36-\(fixture.rawValue)-nachher")
            app.terminate()
        }
    }
}

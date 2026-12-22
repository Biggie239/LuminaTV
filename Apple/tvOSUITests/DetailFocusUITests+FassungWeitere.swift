import XCTest

/// Die übrigen Fokus- und Zustandsfälle der Fassungswahl auf dem Apple TV (B-908 P4d-2, Plan §27.8 UF7 bis UF14 mit A4 und A5).
/// Prüfstand und Steuerung: `TVVersionHarness` / `TVVersionFixture`. Die Sperr-Fälle (UF7) brauchen `-UITestTVVersionLocks YES`
/// (Modell mit PIN und Sperrliste, Seiten-Tor über die Testnaht der Zielprüfung); die Aktion kommt über
/// `-UITestTVVersionDevalueAfter <s>` und `-UITestTVVersionAction <Aktion>`, nachdem das Menü offen steht.
extension DetailFocusUITests {
    // MARK: - Hilfen

    private func fassungMarker(_ prefix: String) -> String {
        let element = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
        return element.exists ? element.label : "(fehlt)"
    }

    /// Die Texte der geöffneten Auswahl, Zeile für Zeile (Namen und Kategorien): Sie sind die Vorlage für „nirgends mehr zu finden“.
    private func openMenuTexts() -> [String] {
        versionMenuCells.flatMap { entryText($0).components(separatedBy: "\n") }.filter { !$0.isEmpty }
    }

    /// Nach einer Änderung am Deck oder an den Sperren dürfen Knopf, Menü, Haken und **die vorher gesehenen Texte** (Namen und Kategorien) nirgends
    /// mehr stehen: weder gezeichnet noch in der Zugänglichkeit (Beschriftung, Kennung, Titel, Wert — VoiceOver liest dieselben Elemente).
    private func assertNoVersionTraces(_ tag: String, texts: [String]) {
        XCTAssertFalse(texts.isEmpty, "Testaufbau: Die Vorlage der Texte stammt aus dem geöffneten Menü")
        XCTAssertEqual(app.cells.count, 0, "\(tag): keine Menüeinträge")
        XCTAssertFalse(versionButton.exists, "\(tag): kein Fassungsknopf (VoiceOver „Fassung“)")
        XCTAssertFalse(chooseVersionButton.exists, "\(tag): kein „Fassung wählen“")
        for text in texts {
            let format = "label CONTAINS %@ OR identifier CONTAINS %@ OR title CONTAINS %@ OR value CONTAINS %@"
            let found = app.descendants(matching: .any).matching(NSPredicate(format: format, text, text, text, text))
            XCTAssertEqual(found.count, 0, "\(tag): „\(text)“ steht nirgends mehr (gefunden: \(found.firstMatch.label))")
        }
        XCTAssertEqual(app.images.matching(identifier: "checkmark").count, 0, "\(tag): kein Haken")
    }

    /// Startet den Fall mit Sperren und öffnet das Menü, bevor die geplante Aktion eintrifft (sonst ist der Zeitplan zu knapp).
    /// - Returns: die Texte der geöffneten Auswahl (Vorlage für `assertNoVersionTraces`).
    private func openMenuThenAct(_ action: String, fixture: String = "film2", after: Int = 30) -> [String] {
        let extra = ["-UITestTVVersionLocks", "YES", "-UITestTVVersionDevalueAfter", "\(after)", "-UITestTVVersionAction", action]
        launchFassung(fixture, extra: extra)
        openVersionMenu()
        XCTAssertTrue(versionMenuIsOpen, "Testaufbau: Das Menü war vor der Aktion „\(action)“ offen (sonst Zeitplan zu knapp)")
        shot("uf7-\(action)-menue-offen")
        return openMenuTexts()
    }

    // MARK: - UF7: Sperren, Katalog, Tor — bei offenem Menü

    /// UF7 (andere Fassung gesperrt) — **Sperrwechsel**: Das Seiten-Tor prüft die Seite neu und deckt sie dabei kurz ab. Das ist Basisverhalten des Tors, nicht der
    /// Fassungswahl (die Seite ist im Fokus ohne Ziel, der Fokus fällt in die Tab-Leiste). Einzeln geprüft: (a) der Fokus in der Tab-Leiste während und nach der
    /// Abdeckung, (b) der Wiedereintritt mit „Runter“ landet exakt auf „Abspielen“, (c) keine Sperrtafel (die gezeigte Fassung ist nicht gesperrt).
    /// Außerdem: Menü zu, Knopf, Haken und alle vorher gesehenen Namen und Kategorien weg, die Seite bleibt.
    func testUF7_AndereFassungGesperrt_BeiOffenemMenueVerschwindetAlles() {
        let texts = openMenuThenAct("lockOther")
        XCTAssertTrue(waitUntil(timeout: 50) { !self.versionMenuIsOpen }, "Das Menü schließt sich")
        XCTAssertTrue(waitUntil(timeout: 15) { self.primary.exists && !self.versionButton.exists }, "Die Seite bleibt, der Knopf entfällt")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        assertNoVersionTraces("andere Fassung gesperrt", texts: texts)
        XCTAssertTrue(waitForFocus(filmTab), "(a) Abdeckung des Seiten-Tors: Der Fokus liegt in der Tab-Leiste (Fokus: \(describeFocus()))")
        XCTAssertFalse(app.buttons["PIN eingeben"].exists, "(c) Keine Sperrtafel: Die gezeigte Fassung ist nicht gesperrt")
        remote.press(.down)
        XCTAssertTrue(waitForFocus(primary), "(b) Wiedereintritt mit „Runter“ landet exakt auf „Abspielen“ (Fokus: \(describeFocus()))")
        XCTAssertTrue(rowIsAtTop, "Seite oben")
        logFassung("UF7 andere Fassung gesperrt")
        shot("uf7-andere-fassung-gesperrt-danach")
    }

    /// UF7 (aktuelle Fassung gesperrt) — **Sperrwechsel**, das Seiten-Tor ist das richtige Ziel. Basisverhalten des Tors (nicht der Fassungswahl), einzeln geprüft:
    /// (a) der Fokus liegt in der Tab-Leiste, (c) die Sperrtafel „Gesperrt“ mit Text und „PIN eingeben“ steht und die Seite ist weg, (b) „Runter“ landet exakt auf
    /// „PIN eingeben“. Menü, Knopf, Haken und alle vorher gesehenen Texte sind weg.
    func testUF7_AktuelleFassungGesperrt_SeitenTorStattKnopf() {
        let texts = openMenuThenAct("lockCurrent")
        XCTAssertTrue(waitUntil(timeout: 50) { !self.versionMenuIsOpen }, "Das Menü schließt sich")
        XCTAssertTrue(app.buttons["PIN eingeben"].waitForExistence(timeout: 15), "(c) Das Seiten-Tor zeigt „PIN eingeben“")
        XCTAssertTrue(app.staticTexts["Gesperrt"].exists, "(c) Die Sperrtafel trägt den Titel „Gesperrt“")
        XCTAssertTrue(app.staticTexts["Dieser Inhalt ist mit der Jugendschutz-PIN gesperrt."].exists, "(c) und ihren Text")
        XCTAssertFalse(primary.exists, "(c) Die Seite mit ihrer Knopfreihe ist weg")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        assertNoVersionTraces("aktuelle Fassung gesperrt", texts: texts)
        XCTAssertTrue(waitForFocus(filmTab), "(a) Abdeckung des Seiten-Tors: Der Fokus liegt in der Tab-Leiste (Fokus: \(describeFocus()))")
        remote.press(.down)
        XCTAssertTrue(waitForFocus(app.buttons["PIN eingeben"]), "(b) Wiedereintritt mit „Runter“ landet exakt auf „PIN eingeben“ (Fokus: \(describeFocus()))")
        logFassung("UF7 aktuelle Fassung gesperrt")
        shot("uf7-aktuelle-fassung-gesperrt-danach")
    }

    /// UF7 (Katalog ersetzt): Der Leser kennt den Einstieg nicht mehr und der Katalogzähler steigt. Das Seiten-Tor deckt nicht ab; der Fokus geht **von selbst**
    /// exakt auf „Abspielen“ (A4), ohne Eingriff der Fernbedienung.
    func testUF7_KatalogErsetzt_BeiOffenemMenueVerschwindetAlles() {
        let texts = openMenuThenAct("catalogReplaced")
        XCTAssertTrue(waitUntil(timeout: 50) { !self.versionMenuIsOpen }, "Das Menü schließt sich")
        XCTAssertTrue(waitUntil(timeout: 15) { self.primary.exists && !self.versionButton.exists }, "Die Seite bleibt, der Knopf entfällt")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        assertNoVersionTraces("Katalog ersetzt", texts: texts)
        XCTAssertTrue(waitForFocus(primary), "Der Fokus liegt von selbst exakt auf „Abspielen“ (Fokus: \(describeFocus()))")
        XCTAssertFalse(filmTab.hasFocus, "und nicht in der Tab-Leiste")
        XCTAssertTrue(rowIsAtTop, "Seite oben")
        logFassung("UF7 Katalog ersetzt")
    }

    /// UF7 (Debug-Tor zu): Das Lese-Tor schließt bei offenem Menü; die Seite ist danach wörtlich die Basisseite. Der Fokus geht von selbst exakt auf „Abspielen“.
    func testUF7_DebugTorZu_BeiOffenemMenueVerschwindetAlles() {
        let texts = openMenuThenAct("gateClosed")
        XCTAssertTrue(waitUntil(timeout: 50) { !self.versionMenuIsOpen }, "Das Menü schließt sich")
        XCTAssertTrue(waitUntil(timeout: 15) { self.primary.exists && !self.versionButton.exists }, "Die Seite bleibt, der Knopf entfällt")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        assertNoVersionTraces("Debug-Tor zu", texts: texts)
        XCTAssertTrue(waitForFocus(primary), "Der Fokus liegt von selbst exakt auf „Abspielen“ (Fokus: \(describeFocus()))")
        XCTAssertFalse(filmTab.hasFocus, "und nicht in der Tab-Leiste")
        XCTAssertTrue(rowIsAtTop, "Seite oben")
        logFassung("UF7 Debug-Tor zu")
    }

    // MARK: - UF7 mal UF8: Fremdstand aus einer Fassung, die gesperrt wird

    /// UF7×UF8, der kritische Übergang: Der Titelstand stammt aus Fassung B (`film-1`), die auch im Menü steht. Auf Seite A steht er zuerst positiv („Fortsetzen · 68 Min
    /// übrig“, Balken, „Neu starten“). Dann wird B gesperrt, ohne Seitenwechsel. Danach zeigt die Seite ihren eigenen Stand: „Abspielen“, kein Fremdbalken (der Titel steht
    /// wieder tiefer), kein „Neu starten“, keine Restzeit in Ansage und Text; ein Druck startet „automatisch“.
    func testUF7xUF8_FremdstandAusGesperrterFassungVerschwindetMitDerSperre() {
        launchFassung("filmFremdstand", extra: ["-UITestTVVersionLocks", "YES", "-UITestTVVersionDevalueAfter", "40", "-UITestTVVersionAction", "lockOther"])
        XCTAssertTrue(waitForFocus(primary))
        XCTAssertTrue(waitUntil(timeout: 20) { self.primary.label.hasPrefix("Fortsetzen") }, "Vorher: Der Titelstand trifft ein (Knopf: \(primary.label))")
        XCTAssertTrue(app.staticTexts["Fortsetzen · 68 Min übrig"].waitForExistence(timeout: 5), "Vorher: Restzeit im Knopf")
        XCTAssertTrue(primary.label.hasPrefix("Fortsetzen, "), "Vorher: Die Ansage ist „Fortsetzen, …“ (\(primary.label))")
        let restart = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Neu starten'")).firstMatch
        XCTAssertTrue(restart.exists, "Vorher: „Neu starten“ steht in der Reihe")
        XCTAssertTrue(waitUntil { self.primary.identifier == "tv-primary-ready" }, "Vorher: Der Hauptknopf ist bereit")
        let title = app.staticTexts["Der Leuchtturm von Sankt Ödenwald"]
        let titleTopWithBar = title.frame.minY
        XCTAssertTrue(versionButton.exists, "Vorher: Der Fassungsknopf steht (B ist wählbar)")
        shot("uf7-uf8-vor-der-sperre")
        // B wird gesperrt: Der Knopf entfällt, die Seite bleibt A.
        XCTAssertTrue(waitUntil(timeout: 60) { !self.versionButton.exists }, "B ist gesperrt: Der Fassungsknopf entfällt")
        XCTAssertTrue(waitUntil(timeout: 20) { self.primary.exists && self.primary.label.hasPrefix("Abspielen") },
                      "Danach: „Abspielen“ statt „Fortsetzen“ (Knopf: \(primary.label))")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertFalse(app.staticTexts["Fortsetzen · 68 Min übrig"].exists, "Danach: keine Restzeit im Knopf")
        let remaining = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Min übrig' OR label CONTAINS 'Fortsetzen'"))
        XCTAssertEqual(remaining.count, 0, "Danach: Die Ansage nennt keine Restzeit und kein „Fortsetzen“ (\(remaining.firstMatch.label))")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Neu starten'")).firstMatch.exists, "Danach: „Neu starten“ fehlt")
        XCTAssertGreaterThan(title.frame.minY, titleTopWithBar, "Danach: Der Fremdbalken fehlt (der Titel steht wieder tiefer)")
        XCTAssertTrue(waitUntil { self.primary.identifier == "tv-primary-ready" }, "Danach: Der Hauptknopf ist bereit (eigener Stand ohne Fortsetzpunkt)")
        logFassung("UF7xUF8 nach der Sperre")
        shot("uf7-uf8-nach-der-sperre")
        // Ein Druck startet mit dem eigenen Stand, nicht mit dem Titelstand der gesperrten Fassung.
        if filmTab.hasFocus { remote.press(.down) }
        XCTAssertTrue(waitForFocus(primary), "Fokus auf „Abspielen“ (Fokus: \(describeFocus()))")
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.fassungMarker("Starts: ") == "Starts: 1" }, "Ein Druck startet")
        // „mit Titelstand“ heißt hier nur: Die Seite gibt dem Player den frischen Zugang zum Titelstand (`TitleResumeAccess`, liest beim Start unter dem
        // Sperrstand von jetzt) — auch bei einem Lesestand `.own`. Ob der Player die gesperrte Fassung nutzt, entscheidet dieser Zugang (Bestandsbeleg S-P).
        let played = fassungMarker("Wiedergabe: ")
        XCTAssertTrue(played.hasPrefix("Wiedergabe: automatisch"), "und zwar mit „automatisch“, nicht „von vorn“ (\(played))")
    }

    // MARK: - UF8: Film mit Fremdstand

    /// UF8: Der Titelstand kommt aus der anderen Fassung: „Fortsetzen · 68 Min übrig“, Balken über der Reihe, „Neu starten“; „Fortsetzen“ startet
    /// mit dem Titelstand. Der Balken ist für VoiceOver stumm; sein Platz wird an der Lage des Titels gemessen (er schiebt ihn hoch).
    func testUF8_FilmMitFremdstand_FortsetzenRestzeitBalkenNeuStarten() {
        launchFassung("film2")
        XCTAssertTrue(waitForFocus(primary))
        let title = app.staticTexts["Der Leuchtturm von Sankt Ödenwald"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        let titleTopWithoutBar = title.frame.minY
        app.terminate()
        launchFassung("filmFremdstand")
        XCTAssertTrue(waitForFocus(primary))
        XCTAssertTrue(waitUntil(timeout: 20) { self.primary.label.hasPrefix("Fortsetzen") }, "Der Titelstand trifft ein (Knopf: \(primary.label))")
        XCTAssertTrue(app.staticTexts["Fortsetzen · 68 Min übrig"].waitForExistence(timeout: 5), "Restzeit im Knopf")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Neu starten'")).firstMatch.exists, "„Neu starten“ steht in der Reihe")
        XCTAssertTrue(waitUntil { self.primary.identifier == "tv-primary-ready" }, "Der Hauptknopf ist bereit")
        let titleTopWithBar = app.staticTexts["Der Leuchtturm von Sankt Ödenwald"].frame.minY
        XCTAssertLessThan(titleTopWithBar, titleTopWithoutBar, "Der Balken nimmt Platz (Titel höher: \(titleTopWithBar) < \(titleTopWithoutBar))")
        XCTAssertTrue(versionButton.exists, "Der Fassungsknopf steht auch in der Reihe mit „Neu starten“")
        XCTAssertTrue(rowIsAtTop)
        logFassung("UF8 Fremdstand")
        shot("uf8-film-fremdstand")
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.fassungMarker("Starts: ") == "Starts: 1" }, "Ein Druck startet")
        XCTAssertEqual(fassungMarker("Wiedergabe: "), "Wiedergabe: automatisch mit Titelstand", "und zwar mit dem Titelstand")
    }

    // MARK: - UF9: Serie mit Staffelübernahme

    /// UF9: Staffel 2 gewählt, Wahl von B (hat ebenfalls Staffel 2) — Staffel 2 bleibt gewählt, der Fokus liegt auf „Weiter“.
    func testUF9_SerieStaffelUebernahme_StaffelBleibtGewaehltFokusAufWeiter() {
        launchFassung("serieStaffeln")
        XCTAssertTrue(waitForFocus(seriesMainButton), "Startfokus auf „Weiter“")
        remote.press(.down)
        XCTAssertTrue(waitUntil { self.app.buttons.matching(NSPredicate(format: "hasFocus == true AND label BEGINSWITH 'Staffel'")).firstMatch.exists },
                      "Runter: ein Staffelchip trägt den Fokus (Fokus: \(describeFocus()))")
        let chip2 = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Staffel 2'")).firstMatch
        for _ in 0..<3 where !chip2.hasFocus {
            remote.press(.right)
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        XCTAssertTrue(waitForFocus(chip2), "Fokus auf Staffel 2")
        remote.press(.select)
        XCTAssertTrue(waitUntil { chip2.label.contains("ausgewählt") }, "Staffel 2 ist gewählt")
        for _ in 0..<8 where !seriesMainButton.hasFocus {
            remote.press(.up)
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        }
        openVersionMenu(from: seriesMainButton)
        remote.press(.down)
        XCTAssertTrue(waitUntil { self.focusedEntryText?.hasPrefix("Englisch") == true }, "Fokus auf Fassung B")
        remote.press(.select)
        XCTAssertTrue(waitUntil { !self.versionMenuIsOpen })
        XCTAssertTrue(waitForFocus(seriesMainButton, timeout: 20), "Seite von B: Fokus auf „Weiter“ (Fokus: \(describeFocus()))")
        XCTAssertTrue(waitUntil { self.rowIsAtTop }, "Seite oben")
        let chip2B = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Staffel 2'")).firstMatch
        XCTAssertTrue(chip2B.waitForExistence(timeout: 10), "B hat Staffel 2")
        XCTAssertTrue(waitUntil(timeout: 10) { chip2B.label.contains("ausgewählt") }, "Staffel 2 bleibt gewählt (Chip: \(chip2B.label))")
        logFassung("UF9 Staffel übernommen")
        shot("uf9-staffel-uebernommen")
    }

    // MARK: - UF12: Weiterschauen-Einstieg

    /// UF12: Der Weiterschauen-Einstieg (Folge 3) macht den Hauptknopf zu „Weiter: S01 E03“; von der Folgenliste hoch zur Knopfreihe, Fassung, Wahl von B —
    /// Fokus auf „Weiter“ der neuen Seite (die bevorzugte Folge gilt nur vor dem ersten Wechsel). **Befund:** In diesem Prüfstand landet der Startfokus
    /// auf dem Hauptknopf, nicht auf der Folgenzeile — auf der Basisseite (Lese-Tor zu) ebenso; der Weg „Folge → hoch“ wird deshalb von Hand gegangen.
    func testUF12_WeiterschauenEinstieg_HochFassungWahlFokusAufWeiter() {
        launchFassung("serieWeiterschauen")
        XCTAssertTrue(waitForFocus(seriesMainButton, timeout: 20), "Startfokus (Fokus: \(describeFocus()))")
        XCTAssertTrue(seriesMainButton.label.hasPrefix("Weiter: S01 E03"), "Der Einstieg wirkt: Hauptknopf zeigt Folge 3 (\(seriesMainButton.label))")
        logFassung("UF12 Einstieg")
        shot("uf12-weiterschauen-einstieg")
        for _ in 0..<6 where !self.describeFocus().contains("Folge") {
            remote.press(.down)
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        }
        XCTAssertTrue(describeFocus().contains("Folge"), "Runter in die Folgenliste (Fokus: \(describeFocus()))")
        for _ in 0..<12 where !seriesMainButton.hasFocus {
            remote.press(.up)
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        XCTAssertTrue(waitForFocus(seriesMainButton), "Hoch bis zur Knopfreihe (Fokus: \(describeFocus()))")
        XCTAssertTrue(waitUntil { self.rowIsAtTop }, "Seite oben")
        openVersionMenu(from: seriesMainButton)
        remote.press(.down)
        XCTAssertTrue(waitUntil { self.focusedEntryText?.hasPrefix("Englisch") == true }, "Fokus auf Fassung B")
        remote.press(.select)
        XCTAssertTrue(waitUntil { !self.versionMenuIsOpen })
        XCTAssertTrue(waitForFocus(seriesMainButton, timeout: 20), "Seite von B: Fokus auf „Weiter“ (Fokus: \(describeFocus()))")
        XCTAssertTrue(seriesMainButton.label.hasPrefix("Weiter: S01 E03"), "Die Folge wird in B übernommen (\(seriesMainButton.label))")
        XCTAssertTrue(waitUntil { self.rowIsAtTop }, "Seite oben")
        logFassung("UF12 nach Wahl B")
        shot("uf12-nach-wahl-b")
    }

    // MARK: - UF13: Tab-Leiste

    /// UF13: Hoch aus der Reihe führt in die Tab-Leiste; Runter landet auf dem Hauptknopf — auch vom Fassungsknopf aus.
    func testUF13_TabLeisteHochUndRunter_MitFassungsknopf() {
        launchFassung("film2")
        XCTAssertTrue(waitForFocus(primary))
        XCTAssertTrue(versionButton.waitForExistence(timeout: 15))
        remote.press(.right)
        remote.press(.right)
        remote.press(.right)
        XCTAssertTrue(waitForVersionButtonFocus(), "Fokus auf dem Fassungsknopf")
        remote.press(.up)
        XCTAssertTrue(waitForFocus(anyOf: [filmTab, app.tabBars.buttons["Start"]]), "Hoch vom Fassungsknopf: Tab-Leiste (Fokus: \(describeFocus()))")
        if !filmTab.hasFocus {
            remote.press(.right)
            XCTAssertTrue(waitForFocus(filmTab))
        }
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        remote.press(.down)
        XCTAssertTrue(waitForFocus(primary), "Runter von der Tab-Leiste landet auf dem Hauptknopf (Fokus: \(describeFocus()))")
        XCTAssertTrue(rowIsAtTop, "Seite oben")
        logFassung("UF13 Runter nach Fassungsknopf")
        shot("uf13-runter-landet-auf-hauptknopf")
        // Auch vom Hauptknopf aus.
        remote.press(.up)
        XCTAssertTrue(waitForFocus(filmTab), "Hoch vom Hauptknopf: Tab-Leiste")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        remote.press(.down)
        XCTAssertTrue(waitForFocus(primary), "Runter landet auf dem Hauptknopf")
        XCTAssertTrue(rowIsAtTop)
    }

    // MARK: - Xtream-Serie ohne spielbare Folgen

    /// Fassung A hat keine Folgen: Es gibt keinen Hauptknopf, der Fokus beginnt auf „Details“, der Fassungsknopf steht in der Reihe. Entfällt er
    /// unter Fokus, geht der Fokus auf „Details“ (A4).
    func testXtreamSerieOhneFolgen_FokusAufDetails_KnopfEntfaelltUnterFokus() {
        launchFassung("serieOhneFolgen", extra: ["-UITestTVVersionDevalueAfter", "25"])
        XCTAssertTrue(waitForFocus(details, timeout: 20), "Ohne Folgen beginnt der Fokus auf „Details“ (Fokus: \(describeFocus()))")
        XCTAssertFalse(seriesMainButton.exists, "Kein Hauptknopf")
        XCTAssertTrue(versionButton.waitForExistence(timeout: 15), "Der Fassungsknopf steht trotzdem in der Reihe")
        remote.press(.right)
        remote.press(.right)
        XCTAssertTrue(waitForVersionButtonFocus(), "Rechts von „Details“ und Stern liegt der Fassungsknopf (Fokus: \(describeFocus()))")
        shot("serie-ohne-folgen-fokus-fassung")
        XCTAssertTrue(waitUntil(timeout: 45) { !self.versionButton.exists }, "Der Fassungsknopf entfällt")
        XCTAssertFalse(app.tabBars.buttons["Serie"].hasFocus, "Der Fokus liegt nicht in der Tab-Leiste")
        XCTAssertTrue(waitForFocus(details), "Der Fokus geht auf „Details“ (Fokus: \(describeFocus()))")
        XCTAssertTrue(rowIsAtTop, "Seite oben")
        logFassung("Serie ohne Folgen, Knopf entfallen")
    }

    // MARK: - UF14: Top-Shelf-Serie

    /// UF14 über den **echten** Routingweg: URL → `TopShelfDeepLink` → `AppRouter` → `TopShelfLinkNavigationModifier` (Quelle, Katalogsuche,
    /// `destination(for:)`) → `SeriesDetailEntry`. Die Seite hat die Fassungswahl (Freischalten über die Vorgaben der Hülle, nicht über den Prüfstand).
    func testUF14_TopShelfSerie_OeffnetSeiteMitFassungsknopf() {
        launchFassung("topShelfSerie")
        XCTAssertTrue(seriesMainButton.waitForExistence(timeout: 30), "Der Link öffnet die Serienseite")
        XCTAssertTrue(versionButton.waitForExistence(timeout: 20), "Die Seite hat den Fassungsknopf")
        XCTAssertTrue(waitForFocus(seriesMainButton), "Startfokus auf „Weiter“ (Fokus: \(describeFocus()))")
        remote.press(.right)
        remote.press(.right)
        remote.press(.right)
        XCTAssertTrue(waitForVersionButtonFocus(), "Fokus auf dem Fassungsknopf (Fokus: \(describeFocus()))")
        XCTAssertTrue(rowIsAtTop, "Seite oben")
        logFassung("UF14 Top-Shelf-Serie")
        shot("uf14-top-shelf-serie")
    }

    /// UF14, **zweiter Link** (Plan §27.4, R11): Bei offener Auswahl auf Serie 1 öffnet ein zweiter Link über denselben Routingweg einen eindeutig anderen Titel
    /// („Das Echo von Brunnenfeld“, Französisch und Italienisch). Der neue Titel steht, das alte Menü ist geschlossen, ein Tipp aus dem alten Menü (der Prüfstand löst ihn
    /// über den Weg der alten Darstellung aus) bewirkt nichts, und die neue Auswahl zeigt die Fassungen des zweiten Titels mit dem Haken an der gezeigten. Belege
    /// zur Entscheidung beim Nachschlagen des Links (Besitzer, Abbruch, Verbrauch): `TopShelfLinkRoutingHostedTests` (`theStillCurrentTicketIsApplied`,
    /// `aStaleResultDoesNotOverwriteANewerLink`, `aStaleResultDoesNotApplyAfterTheActiveSourceChanged`, `aCancelledTaskAppliesNothing` u. a.).
    func testUF14_ZweiterLinkBeiOffenerAuswahl_ErsetztTitelMenueUndAltenTipp() {
        launchFassung("topShelfSerie", extra: ["-UITestTVVersionDevalueAfter", "35", "-UITestTVVersionAction", "openSecondLink"])
        XCTAssertTrue(seriesMainButton.waitForExistence(timeout: 30), "Der erste Link öffnet die Serienseite")
        XCTAssertTrue(app.staticTexts["Die Welle von Kaltenbach"].waitForExistence(timeout: 10), "Der erste Titel steht")
        openVersionMenu(from: seriesMainButton)
        let oldCells = versionMenuCells
        XCTAssertTrue(entryText(oldCells[0]).hasPrefix("Deutsch"), "Das alte Menü zeigt die Fassungen des ersten Titels: \(entryText(oldCells[0]))")
        shot("uf14-zweiter-link-altes-menue-offen")
        // Der zweite Link trifft ein.
        XCTAssertTrue(app.staticTexts["Das Echo von Brunnenfeld"].waitForExistence(timeout: 60),
                      "Der neue Titel steht (Link: \(fassungMarker("Link: ")), alter Titel: \(app.staticTexts["Die Welle von Kaltenbach"].exists))")
        XCTAssertEqual(fassungMarker("Link: "), "Link: verbraucht", "Der zweite Link wurde aufgelöst und verbraucht")
        XCTAssertTrue(waitUntil { !self.versionMenuIsOpen }, "Das alte Menü ist geschlossen")
        XCTAssertFalse(app.staticTexts["Die Welle von Kaltenbach"].exists, "Der alte Titel steht nicht mehr")
        let staleMarker = "Alter Tipp: ausgeführt"
        XCTAssertTrue(waitUntil(timeout: 20) { self.fassungMarker("Alter Tipp: ") == staleMarker }, "Der alte Tipp wurde ausgelöst")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        XCTAssertTrue(app.staticTexts["Das Echo von Brunnenfeld"].exists, "Nach dem alten Tipp steht weiter der neue Titel")
        XCTAssertFalse(app.staticTexts["Die Welle von Kaltenbach"].exists, "und der alte nicht")
        XCTAssertFalse(versionMenuIsOpen, "Der alte Tipp öffnet kein Menü")
        XCTAssertTrue(versionButton.waitForExistence(timeout: 20), "Die neue Seite hat ihren Fassungsknopf")
        XCTAssertTrue(waitForFocus(seriesMainButton, timeout: 20), "Fokus auf „Weiter“ der neuen Seite (Fokus: \(describeFocus()))")
        shot("uf14-zweiter-link-neue-seite")
        // Die neue Auswahl: Fassungen des zweiten Titels, Haken an der gezeigten.
        openVersionMenu(from: seriesMainButton)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let cells = versionMenuCells
        XCTAssertEqual(cells.count, 2, "Zwei Fassungen")
        XCTAssertTrue(entryText(cells[0]).hasPrefix("Französisch · HD\nFR | Serien HD"), "Erste Fassung: \(entryText(cells[0]))")
        XCTAssertTrue(entryText(cells[1]).hasPrefix("Italienisch"), "Zweite Fassung: \(entryText(cells[1]))")
        XCTAssertTrue(entryIsChecked(cells[0]), "Der Haken liegt an der gezeigten Fassung")
        XCTAssertFalse(entryIsChecked(cells[1]), "und nicht an der anderen")
        let oldPattern = "label CONTAINS 'Deutsch' OR label CONTAINS 'Englisch' OR label CONTAINS 'Kaltenbach'"
        let old = app.descendants(matching: .any).matching(NSPredicate(format: oldPattern))
        XCTAssertEqual(old.count, 0, "Nichts vom ersten Titel steht noch (\(old.firstMatch.label))")
        logFassung("UF14 zweiter Link")
        shot("uf14-zweiter-link-neue-auswahl")
    }

    /// UF14 für den **Film** (derselbe Routingweg, derselbe Modifier): Der erste Link öffnet die Filmseite mit Fassungsknopf; bei offener Auswahl öffnet ein zweiter Link
    /// „Der Nebel über Hohenmark“ (Französisch, Italienisch). Der neue Titel steht, das alte Menü ist zu, der Tipp aus dem alten Menü bewirkt nichts, die neue
    /// Auswahl zeigt die Fassungen des zweiten Films mit dem Haken an der gezeigten.
    func testUF14_TopShelfFilm_ZweiterLinkBeiOffenerAuswahl_ErsetztTitelMenueUndAltenTipp() {
        launchFassung("topShelfFilm", extra: ["-UITestTVVersionDevalueAfter", "35", "-UITestTVVersionAction", "openSecondLink"])
        XCTAssertTrue(primary.waitForExistence(timeout: 30), "Der erste Link öffnet die Filmseite")
        XCTAssertTrue(app.staticTexts["Der Leuchtturm von Sankt Ödenwald"].waitForExistence(timeout: 10), "Der erste Titel steht")
        openVersionMenu()
        XCTAssertTrue(entryText(versionMenuCells[0]).hasPrefix("Deutsch"), "Das alte Menü zeigt die Fassungen des ersten Films")
        shot("uf14-film-altes-menue-offen")
        XCTAssertTrue(app.staticTexts["Der Nebel über Hohenmark"].waitForExistence(timeout: 60),
                      "Der neue Titel steht (Link: \(fassungMarker("Link: ")), alter Titel: \(app.staticTexts["Der Leuchtturm von Sankt Ödenwald"].exists))")
        XCTAssertEqual(fassungMarker("Link: "), "Link: verbraucht", "Der zweite Link wurde aufgelöst und verbraucht")
        XCTAssertTrue(waitUntil { !self.versionMenuIsOpen }, "Das alte Menü ist geschlossen")
        XCTAssertFalse(app.staticTexts["Der Leuchtturm von Sankt Ödenwald"].exists, "Der alte Titel steht nicht mehr")
        let staleMarker = "Alter Tipp: ausgeführt"
        XCTAssertTrue(waitUntil(timeout: 20) { self.fassungMarker("Alter Tipp: ") == staleMarker }, "Der alte Tipp wurde ausgelöst")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        XCTAssertTrue(app.staticTexts["Der Nebel über Hohenmark"].exists, "Nach dem alten Tipp steht weiter der neue Titel")
        XCTAssertFalse(versionMenuIsOpen, "Der alte Tipp öffnet kein Menü")
        XCTAssertTrue(versionButton.waitForExistence(timeout: 20), "Die neue Seite hat ihren Fassungsknopf")
        XCTAssertTrue(waitForFocus(primary, timeout: 20), "Fokus auf „Abspielen“ der neuen Seite (Fokus: \(describeFocus()))")
        openVersionMenu()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let cells = versionMenuCells
        XCTAssertEqual(cells.count, 2, "Zwei Fassungen")
        XCTAssertTrue(entryText(cells[0]).hasPrefix("Französisch · HD\nFR | Filme HD"), "Erste Fassung: \(entryText(cells[0]))")
        XCTAssertTrue(entryText(cells[1]).hasPrefix("Italienisch"), "Zweite Fassung: \(entryText(cells[1]))")
        XCTAssertTrue(entryIsChecked(cells[0]), "Der Haken liegt an der gezeigten Fassung")
        XCTAssertFalse(entryIsChecked(cells[1]), "und nicht an der anderen")
        logFassung("UF14 Film zweiter Link")
        shot("uf14-film-neue-auswahl")
    }
}

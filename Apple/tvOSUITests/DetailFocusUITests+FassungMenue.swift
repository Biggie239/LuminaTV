import XCTest

/// **Prüfpunkt M1–M9 des Systemmenüs** (B-908 P4d-2, Plan §27.3, Nutzerentscheid TV1): Das Menü gilt nur, wenn alle neun
/// Kriterien halten; fällt eines, gilt die bildschirmfüllende Liste. Die Tests scheitern deshalb ehrlich und werden nicht
/// abgeschwächt. Der Prüfstand ist `TVVersionHarness` (`-UITestTVVersion <Fall>`); jede Stufe landet als „FOKUS: …“-Zeile
/// im Protokoll, Bildschirmfotos als `m<Nummer>-…` (mit `R6_SHOT_DIR`).
///
/// Das Menü ist für die Zugänglichkeit eine Sammlungsansicht mit virtualisierten Zellen: Die Zelle trägt keine Beschriftung,
/// ein Textelement darin trägt beide Zeilen („Deutsch · 4K\nDE | Filme 4K“), der Haken ist das Bild „checkmark“ (VoiceOver
/// „ausgewählt“). Der Fokus liegt auf der Zelle.
extension DetailFocusUITests {
    // MARK: - M1

    /// M1: Leinwand-Stil und Fokusring am Menüknopf, keine Vergrößerung. Der Fokusring ist auf dem Foto zu prüfen; die Größe wird
    /// am Rahmen gemessen (er ändert sich im Fokus nicht) und mit dem Stern verglichen (gleiche Höhe: gleicher Stil).
    func testM1_FokusringOhneVergroesserung_Film2UndSerie2() {
        for fixture in ["film2", "serie2"] {
            launchFassung(fixture)
            let main = fixture == "film2" ? primary : seriesMainButton
            XCTAssertTrue(waitForFocus(main), "\(fixture): Startfokus auf dem Hauptknopf")
            XCTAssertTrue(versionButton.waitForExistence(timeout: 15), "\(fixture): Fassungsknopf steht")
            let before = versionButton.frame
            remote.press(.right)
            remote.press(.right)
            remote.press(.right)
            XCTAssertTrue(waitForVersionButtonFocus(), "\(fixture): Fokus auf dem Fassungsknopf (Fokus: \(describeFocus()))")
            let after = versionButton.frame
            XCTAssertEqual(after.width, before.width, accuracy: 0.5, "\(fixture): keine Vergrößerung (Breite)")
            XCTAssertEqual(after.height, before.height, accuracy: 0.5, "\(fixture): keine Vergrößerung (Höhe)")
            XCTAssertEqual(after.height, favorite.frame.height, accuracy: 0.5, "\(fixture): gleiche Höhe wie der Stern (gleicher Stil)")
            XCTAssertTrue(rowIsAtTop, "\(fixture): Seite oben (M8)")
            logFassung("M1 \(fixture) Fokus auf dem Fassungsknopf")
            shot("m1-\(fixture)-fokus-auf-fassungsknopf")
            app.terminate()
        }
    }

    // MARK: - M2 und M3

    /// M2: zwei Zeilen je Eintrag. M3: Haken an der gezeigten Fassung. Geprüft über die Beschriftung des Textelements
    /// (Zeilenumbruch) und das Bild „checkmark“ je Zelle.
    func testM2M3_MenueZweiZeilenUndHaken_Film2() {
        launchFassung("film2")
        openVersionMenu()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let cells = versionMenuCells
        XCTAssertEqual(cells.count, 2, "Zwei Fassungen, zwei Einträge (nicht mehr, etwa durch zwei Texte je Zeile)")
        for (index, cell) in cells.enumerated() {
            let text = entryText(cell)
            XCTAssertEqual(text.components(separatedBy: "\n").count, 2, "M2: Eintrag \(index) hat genau zwei Zeilen: „\(text)“")
        }
        XCTAssertTrue(entryText(cells[0]).hasPrefix("Deutsch · 4K\nDE | Filme"), "Einstieg zuerst: \(entryText(cells[0]))")
        XCTAssertTrue(entryText(cells[1]).hasPrefix("Englisch · 4K\nEN | Filme"), "Dann die zweite Fassung: \(entryText(cells[1]))")
        XCTAssertTrue(entryIsChecked(cells[0]), "M3: Haken an der gezeigten Fassung")
        XCTAssertFalse(entryIsChecked(cells[1]), "M3: kein Haken an der anderen")
        XCTAssertTrue(cells[0].hasFocus, "Der Fokus beginnt auf der gezeigten Fassung")
        XCTAssertTrue(rowIsAtTop, "M8: Seite oben bei offenem Menü")
        logFassung("M2/M3 Menü offen")
        shot("m2-m3-menue-film2-zwei-zeilen-haken")
    }

    // MARK: - M4

    /// M4: 24 Einträge, alle erreichbar, im sicheren Rand. Fokus Eintrag für Eintrag bis zum letzten und zurück; die Menge der
    /// gesehenen Texte muss 24 verschiedene umfassen. Der sichere Rand der Apple TV: 60 pt oben und unten (Bild 1080 pt hoch).
    func testM4_24Eintraege_AlleErreichbarImSicherenRand() {
        launchFassung("film24")
        openVersionMenu()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let safeTop: CGFloat = 60
        let safeBottom: CGFloat = 1080 - 60
        func assertInsideSafeArea(_ tag: String) {
            let frame = versionMenuList.frame
            XCTAssertGreaterThanOrEqual(frame.minY, safeTop, "\(tag): Menü beginnt im sicheren Rand (\(frame))")
            XCTAssertLessThanOrEqual(frame.maxY, safeBottom, "\(tag): Menü endet im sicheren Rand (\(frame))")
            XCTAssertTrue(rowIsAtTop, "\(tag): Seite oben (M8)")
        }
        var seen: [String] = []
        func note() {
            guard let text = focusedEntryText, !seen.contains(text) else { return }
            seen.append(text)
        }
        note()
        assertInsideSafeArea("oben")
        logFassung("M4 oben")
        shot("m4-24-oben")
        var steps = 0
        var previous = focusedEntryText
        while steps < 40 {
            remote.press(.down)
            RunLoop.current.run(until: Date().addingTimeInterval(0.35))
            steps += 1
            note()
            if steps == 12 {
                assertInsideSafeArea("Mitte")
                logFassung("M4 Mitte")
                shot("m4-24-mitte")
            }
            let current = focusedEntryText
            if current == previous { break }
            previous = current
        }
        assertInsideSafeArea("unten")
        logFassung("M4 unten")
        shot("m4-24-unten")
        XCTAssertEqual(seen.count, 24, "Alle 24 Einträge wurden fokussiert, gesehen: \(seen.count)")
        XCTAssertTrue(seen.last?.hasPrefix("Türkisch · HD") == true, "Der letzte Eintrag ist erreicht: \(seen.last ?? "-")")
        XCTAssertEqual(Set(seen).count, seen.count, "Keine doppelten Einträge")
        XCTAssertTrue(walkBackToFirstEntry(), "Zurück am ersten Eintrag")
        assertInsideSafeArea("wieder oben")
        shot("m4-24-wieder-oben")
        logFassung("M4 wieder oben")
    }

    /// Hoch, bis der erste Eintrag („Deutsch · 4K“) den Fokus hat.
    private func walkBackToFirstEntry() -> Bool {
        var back = 0
        while back < 40, focusedEntryText?.hasPrefix("Deutsch · 4K") != true {
            remote.press(.up)
            RunLoop.current.run(until: Date().addingTimeInterval(0.35))
            back += 1
        }
        return focusedEntryText?.hasPrefix("Deutsch · 4K") == true
    }

    // MARK: - M5 und „gleiche Fassung“

    /// M5: „Menü“ schließt die Auswahl; der Fokus liegt danach auf dem Fassungsknopf (die Eintrittsbrücke stiehlt ihn nicht),
    /// die Seite bleibt oben und die Detailseite bleibt offen. Auch nach einer Sekunde Ruhe noch.
    func testM5_MenueTasteSchliesstFokusAufDemKnopf() {
        launchFassung("film2")
        openVersionMenu()
        remote.press(.menu)
        XCTAssertTrue(waitUntil { !self.versionMenuIsOpen }, "Die Auswahl schließt")
        XCTAssertTrue(waitForVersionButtonFocus(), "Fokus auf dem Fassungsknopf (Fokus: \(describeFocus()))")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertTrue(versionButtonHasFocus, "Auch nach Ruhe: Fokus auf dem Fassungsknopf (Fokus: \(describeFocus()))")
        XCTAssertTrue(primary.exists, "Die Detailseite ist noch offen (kein Rücksprung)")
        XCTAssertTrue(rowIsAtTop, "M8: Seite oben")
        logFassung("M5 nach Menü-Taste")
        shot("m5-nach-menue-taste")
    }

    /// Gleiche Fassung gewählt: kein Wechsel, Fokus auf dem Fassungsknopf (nicht auf dem Hauptknopf einer neuen Seite).
    func testGleicheFassungGewaehlt_FokusBleibtAufDemKnopf() {
        launchFassung("film2")
        openVersionMenu()
        XCTAssertTrue(versionMenuCells.first?.hasFocus == true, "Der Fokus liegt auf der gezeigten Fassung")
        remote.press(.select)
        XCTAssertTrue(waitUntil { !self.versionMenuIsOpen }, "Die Auswahl schließt")
        XCTAssertTrue(waitForVersionButtonFocus(), "Fokus auf dem Fassungsknopf (Fokus: \(describeFocus()))")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertTrue(versionButtonHasFocus, "Auch nach Ruhe: kein Wechsel, Fokus auf dem Fassungsknopf (Fokus: \(describeFocus()))")
        XCTAssertTrue(rowIsAtTop, "M8: Seite oben")
        logFassung("gleiche Fassung")
        shot("m5-gleiche-fassung-gewaehlt")
    }

    // MARK: - M6

    /// M6 und UF4: Wahl von B (Fokus auf dem Hauptknopf der neuen Seite, Seite oben, Auswahl zeigt B mit Haken), danach A→B→A;
    /// „Menü“ verlässt die Detailseite in einem Schritt.
    func testM6_WahlBFokusAufHauptknopf_UndAZuBZuA_Film2() {
        launchFassung("film2")
        openVersionMenu()
        remote.press(.down)
        XCTAssertTrue(waitUntil { self.focusedEntryText?.hasPrefix("Englisch") == true }, "Fokus auf Fassung B (Fokus: \(describeFocus()))")
        shot("m6-b-gewaehlt-vor-select")
        remote.press(.select)
        XCTAssertTrue(waitUntil { !self.versionMenuIsOpen }, "Die Auswahl schließt")
        XCTAssertTrue(waitForFocus(primary, timeout: 10), "Fokus auf dem Hauptknopf der Seite von B (Fokus: \(describeFocus()))")
        XCTAssertTrue(waitUntil { self.rowIsAtTop }, "Seite oben")
        logFassung("M6 B gewählt")
        shot("m6-seite-von-b")
        // Die Auswahl zeigt B mit Haken, der Einstieg steht zuerst.
        remote.press(.right)
        remote.press(.right)
        remote.press(.right)
        XCTAssertTrue(waitForVersionButtonFocus(), "Fassungsknopf auf der Seite von B")
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.versionMenuCells.count == 2 })
        shot("m6-menue-zeigt-b-mit-haken")
        let cells = versionMenuCells
        XCTAssertTrue(entryText(cells[0]).hasPrefix("Deutsch"), "Der Einstieg (A) steht zuerst: \(entryText(cells[0]))")
        XCTAssertTrue(entryText(cells[1]).hasPrefix("Englisch"), "B steht an zweiter Stelle: \(entryText(cells[1]))")
        XCTAssertTrue(entryIsChecked(cells[1]), "B trägt den Haken")
        XCTAssertFalse(entryIsChecked(cells[0]), "A trägt keinen Haken")
        logFassung("M6 Menü auf der Seite von B")
        // Zurück auf A.
        remote.press(.up)
        XCTAssertTrue(waitUntil { self.focusedEntryText?.hasPrefix("Deutsch") == true })
        remote.press(.select)
        XCTAssertTrue(waitUntil { !self.versionMenuIsOpen })
        XCTAssertTrue(waitForFocus(primary, timeout: 10), "A→B→A: Fokus auf dem Hauptknopf (Fokus: \(describeFocus()))")
        XCTAssertTrue(waitUntil { self.rowIsAtTop }, "Seite oben")
        remote.press(.right)
        remote.press(.right)
        remote.press(.right)
        XCTAssertTrue(waitForVersionButtonFocus())
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.versionMenuCells.count == 2 })
        XCTAssertTrue(entryIsChecked(versionMenuCells[0]), "Nach A→B→A trägt A den Haken")
        remote.press(.menu)
        XCTAssertTrue(waitUntil { !self.versionMenuIsOpen })
        XCTAssertTrue(waitForVersionButtonFocus(), "Nach dem Schließen: Fokus auf dem Fassungsknopf (Fokus: \(describeFocus()))")
        // Ein Mensch drückt „Menü“ nicht im selben Augenblick, in dem die Auswahl zugeht.
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        // UF4: Ein „Menü“ verlässt die Detailseite (kein zweiter Schritt über eine Zwischenseite).
        remote.press(.menu)
        XCTAssertTrue(waitUntil(timeout: 8) { !self.primary.exists }, "Ein Menü-Druck verlässt die Detailseite")
        XCTAssertTrue(waitForFocus(anyOf: [filmTab, app.tabBars.buttons["Start"]]), "Der Fokus liegt danach in der Tab-Leiste (Fokus: \(describeFocus()))")
        logFassung("M6/UF4 Seite verlassen")
        shot("m6-uf4-seite-verlassen")
    }

    /// M6 für die Serie: Staffel 2 gewählt, dann Wahl von B (hat nur Staffel 1) — es gilt B's Regel, der Fokus liegt auf „Weiter“.
    func testM6_SerieStaffel2GewaehltDannWahlB_FokusAufWeiter() {
        launchFassung("serie2")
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
        shot("m6-serie-staffel2-gewaehlt")
        for _ in 0..<8 where !seriesMainButton.hasFocus {
            remote.press(.up)
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        }
        XCTAssertTrue(waitForFocus(seriesMainButton), "Zurück auf „Weiter“")
        openVersionMenu(from: seriesMainButton)
        remote.press(.down)
        XCTAssertTrue(waitUntil { self.focusedEntryText?.hasPrefix("Englisch") == true }, "Fokus auf Fassung B")
        remote.press(.select)
        XCTAssertTrue(waitUntil { !self.versionMenuIsOpen }, "Die Auswahl schließt")
        XCTAssertTrue(waitForFocus(seriesMainButton, timeout: 20), "Seite von B: Fokus auf „Weiter“ (Fokus: \(describeFocus()))")
        XCTAssertTrue(waitUntil { self.rowIsAtTop }, "Seite oben")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Staffel 2'")).firstMatch.exists, "B hat keine Staffel 2")
        logFassung("M6 Serie nach Wahl B")
        shot("m6-serie-seite-von-b")
    }

    // MARK: - Fehler- und Leerseite

    /// Fehlerseite der Xtream-Serie (B lädt nicht): Fokus „Erneut versuchen“, „Fassung wählen“ erreichbar, Abbruch der Auswahl
    /// → Fokus auf „Fassung wählen“, Rückwechsel auf A funktioniert (Fokus auf „Weiter“).
    func testFehlerseite_SerieB_RueckwechselUndAbbruch() {
        launchFassung("serieFehlerB")
        openVersionMenu(from: seriesMainButton)
        remote.press(.down)
        XCTAssertTrue(waitUntil { self.focusedEntryText?.hasPrefix("Englisch") == true }, "Fokus auf Fassung B")
        remote.press(.select)
        XCTAssertTrue(waitUntil { !self.versionMenuIsOpen }, "Die Auswahl schließt")
        XCTAssertTrue(retryButton.waitForExistence(timeout: 20), "Fehlerseite von B")
        XCTAssertTrue(waitForFocus(retryButton, timeout: 10), "Fokus auf „Erneut versuchen“ (Fokus: \(describeFocus()))")
        XCTAssertTrue(chooseVersionButton.waitForExistence(timeout: 10), "„Fassung wählen“ steht auf der Fehlerseite")
        logFassung("Fehlerseite")
        shot("fehler-seite-b")
        remote.press(.down)
        XCTAssertTrue(waitUntil { self.hasFocusInside(self.chooseVersionButton) }, "„Fassung wählen“ ist erreichbar (Fokus: \(describeFocus()))")
        shot("fehler-fassung-waehlen-fokus")
        // Abbruch der Auswahl: Fokus auf „Fassung wählen“.
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.versionMenuIsOpen }, "Die Auswahl öffnet sich")
        remote.press(.menu)
        XCTAssertTrue(waitUntil { !self.versionMenuIsOpen }, "Die Auswahl schließt")
        XCTAssertTrue(waitUntil { self.hasFocusInside(self.chooseVersionButton) }, "Abbruch: Fokus auf „Fassung wählen“ (Fokus: \(describeFocus()))")
        logFassung("Fehlerseite nach Abbruch")
        // Rückwechsel auf A.
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.versionMenuIsOpen })
        XCTAssertTrue(entryIsChecked(versionMenuCells[1]), "B trägt den Haken")
        remote.press(.up)
        XCTAssertTrue(waitUntil { self.focusedEntryText?.hasPrefix("Deutsch") == true }, "Fokus auf A")
        remote.press(.select)
        XCTAssertTrue(waitUntil { !self.versionMenuIsOpen })
        XCTAssertTrue(waitForFocus(seriesMainButton, timeout: 20), "Rückwechsel auf A: Fokus auf „Weiter“ (Fokus: \(describeFocus()))")
        XCTAssertTrue(waitUntil { self.rowIsAtTop }, "Seite oben")
        logFassung("Fehlerseite Rückwechsel")
        shot("fehler-rueckwechsel-auf-a")
    }

    /// Leerseite der M3U-Serie (B ist leer): Fokus „Zurück“, „Fassung wählen“ erreichbar, Abbruch → Fokus auf „Fassung wählen“,
    /// Rückwechsel auf A (Fokus auf „Weiter“).
    func testLeerseite_M3UB_RueckwechselUndAbbruch() {
        launchFassung("m3uLeerB")
        openVersionMenu(from: seriesMainButton)
        remote.press(.down)
        XCTAssertTrue(waitUntil { self.focusedEntryText?.hasPrefix("Englisch") == true }, "Fokus auf Fassung B")
        remote.press(.select)
        XCTAssertTrue(waitUntil { !self.versionMenuIsOpen }, "Die Auswahl schließt")
        XCTAssertTrue(backButton.waitForExistence(timeout: 20), "Leerseite von B")
        XCTAssertTrue(waitForFocus(backButton, timeout: 10), "Fokus auf „Zurück“ (Fokus: \(describeFocus()))")
        XCTAssertTrue(chooseVersionButton.waitForExistence(timeout: 10), "„Fassung wählen“ steht auf der Leerseite")
        logFassung("Leerseite")
        shot("leer-seite-b")
        remote.press(.down)
        XCTAssertTrue(waitUntil { self.hasFocusInside(self.chooseVersionButton) }, "„Fassung wählen“ ist erreichbar (Fokus: \(describeFocus()))")
        shot("leer-fassung-waehlen-fokus")
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.versionMenuIsOpen }, "Die Auswahl öffnet sich")
        remote.press(.menu)
        XCTAssertTrue(waitUntil { !self.versionMenuIsOpen }, "Die Auswahl schließt")
        XCTAssertTrue(waitUntil { self.hasFocusInside(self.chooseVersionButton) }, "Abbruch: Fokus auf „Fassung wählen“ (Fokus: \(describeFocus()))")
        logFassung("Leerseite nach Abbruch")
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.versionMenuIsOpen })
        remote.press(.up)
        XCTAssertTrue(waitUntil { self.focusedEntryText?.hasPrefix("Deutsch") == true }, "Fokus auf A")
        remote.press(.select)
        XCTAssertTrue(waitUntil { !self.versionMenuIsOpen })
        XCTAssertTrue(waitForFocus(seriesMainButton, timeout: 20), "Rückwechsel auf A: Fokus auf „Weiter“ (Fokus: \(describeFocus()))")
        XCTAssertTrue(waitUntil { self.rowIsAtTop }, "Seite oben")
        logFassung("Leerseite Rückwechsel")
        shot("leer-rueckwechsel-auf-a")
    }

    // MARK: - M7

    private var rowHasFocus: Bool { primary.hasFocus || details.hasFocus || favorite.hasFocus }

    /// M7: Entfällt der Knopf bei offenem Menü (Deck entwertet, Katalog- oder Sperrwechsel), schließt sich das Menü; es bleiben keine
    /// Namen stehen, der Fokus bleibt in der Knopfreihe und nie in der Tab-Leiste.
    func testM7_KnopfEntfaelltBeiOffenemMenue_MenueSchliesst() {
        launchFassung("film2", extra: ["-UITestTVVersionDevalueAfter", "25"])
        openVersionMenu()
        XCTAssertTrue(versionMenuIsOpen, "Testaufbau: Das Menü war vor dem Entwerten offen (sonst Zeitplan zu knapp)")
        shot("m7-menue-offen-vor-entwerten")
        XCTAssertTrue(waitUntil(timeout: 45) { !self.versionMenuIsOpen }, "Das Menü schließt sich, wenn das Deck entwertet wird")
        XCTAssertTrue(waitUntil(timeout: 10) { !self.versionButton.exists }, "Der Fassungsknopf entfällt")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(app.cells.count, 0, "Es stehen keine Menüeinträge mehr")
        let leftovers = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Englisch' OR label CONTAINS 'Deutsch'"))
        XCTAssertEqual(leftovers.count, 0, "Keine Namen bleiben stehen (\(leftovers.firstMatch.label))")
        XCTAssertFalse(filmTab.hasFocus, "Der Fokus liegt nicht in der Tab-Leiste")
        XCTAssertTrue(waitUntil { self.rowHasFocus }, "Der Fokus bleibt in der Knopfreihe (Fokus: \(describeFocus()))")
        XCTAssertTrue(rowIsAtTop, "M8: Seite oben")
        logFassung("M7 Menü offen, entwertet")
        shot("m7-nach-entwerten-menue-offen")
    }

    /// M7, Fokus auf dem Knopf ohne offenes Menü: Der Knopf entfällt, der Fokus bleibt in der Reihe (Hauptknopf), nie in der Tab-Leiste.
    func testM7_KnopfEntfaelltUnterFokus_FokusBleibtInDerReihe() {
        launchFassung("film2", extra: ["-UITestTVVersionDevalueAfter", "20"])
        XCTAssertTrue(waitForFocus(primary))
        XCTAssertTrue(versionButton.waitForExistence(timeout: 15))
        remote.press(.right)
        remote.press(.right)
        remote.press(.right)
        XCTAssertTrue(waitForVersionButtonFocus(), "Fokus auf dem Fassungsknopf (Fokus: \(describeFocus()))")
        shot("m7-fokus-auf-knopf-vor-entwerten")
        XCTAssertTrue(waitUntil(timeout: 45) { !self.versionButton.exists }, "Der Fassungsknopf entfällt")
        XCTAssertFalse(filmTab.hasFocus, "Der Fokus liegt nicht in der Tab-Leiste")
        XCTAssertTrue(waitUntil { self.rowHasFocus }, "Der Fokus bleibt in der Knopfreihe (Fokus: \(describeFocus()))")
        XCTAssertTrue(waitForFocus(primary), "und zwar auf dem Hauptknopf (Fokus: \(describeFocus()))")
        XCTAssertTrue(rowIsAtTop, "M8: Seite oben")
        logFassung("M7 Fokus auf dem Knopf, entwertet")
        shot("m7-nach-entwerten-fokus-auf-knopf")
    }
}

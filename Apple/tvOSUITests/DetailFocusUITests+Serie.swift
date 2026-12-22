import XCTest

/// Fokuswege der Serien-Detailseite auf dem Apple TV (B-898 R6b, Protokollschritte 9 bis 15, Plan R6 5.3 und
/// Fassung 2), Erweiterung von `DetailFocusUITests`.
///
/// Die App zeigt mit `-UITestTVSeries <Fall>` (nur DEBUG, `TVSeriesDetailFixture`) die echte `TVSeriesDetailLayout`
/// samt Lade- und Fehlerzustand und Info-Blatt mit erfundenen lokalen Werten — ohne Quelle, ohne Netz. Der Prüfstand
/// hat eine Tab-Leiste; Lade- und Fehlerfall sind aus einer Liste **gepusht**, damit „Menü“ zurückführt.
/// Jeder Schritt landet als Zeile „FOKUS: …“ im Protokoll; Bildschirmfotos wie bei den Film-Tests
/// (`R6_SHOT_DIR`, `R6_SHOT_SUFFIX`, `R6_ARRANGEMENT`, `R6_STYLE`).
extension DetailFocusUITests {
    // MARK: - Schritt 9: Serie öffnen, Besetzung, Staffelchips, Folgen

    /// Fokus auf „Weiter“, Seite oben; runter über die Besetzung zu den Staffelchips; Chip wechseln; runter zur ersten
    /// Folge; hoch bis zur Bühne (Seite ganz oben, Hauptknopf).
    func testSerieStartfokusStaffelUndFolgen() {
        launchSeries("rich")
        XCTAssertTrue(waitForFocus(seriesPrimary), "Startfokus liegt auf „Weiter“")
        XCTAssertTrue(waitForSeriesPageAtTop(), "Seite oben")
        logSeries("9 Start")
        shot("20-serie-rich")
        remote.press(.right)
        XCTAssertTrue(waitForFocus(seriesDetails), "Rechts von „Weiter“ liegt „Details“")
        remote.press(.right)
        XCTAssertTrue(waitForFocus(seriesFavorite), "Danach der Favorit")
        remote.press(.left)
        remote.press(.left)
        XCTAssertTrue(waitForFocus(seriesPrimary))
        remote.press(.down)
        XCTAssertTrue(waitForFocusLabel("Rolle"), "Runter von „Weiter“ führt in die Besetzung (Fokus: \(focusedFrame().label))")
        logSeries("9 Besetzung")
        remote.press(.down)
        XCTAssertTrue(waitForFocusLabel("Regie"), "Weiter runter: „Regie · Drehbuch“")
        remote.press(.down)
        let chip1 = seasonChip("Staffel 1")
        // „Runter“ trifft den Chip, der der Lesezeile geometrisch am nächsten liegt (nicht zwingend den gewählten).
        XCTAssertTrue(waitForFocusLabel("Staffel"), "Weiter runter: die Staffelchips (Fokus: \(focusedFrame().label))")
        for _ in 0..<3 where !chip1.hasFocus {
            remote.press(.left)
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        XCTAssertTrue(waitForFocus(chip1), "Links: Staffel 1")
        XCTAssertTrue(chip1.label.contains("ausgewählt"), "Der gewählte Chip trägt die Ansage „ausgewählt“")
        logSeries("9 Staffelchip")
        shot("21-staffelchip-gewaehlt-fokus")
        remote.press(.right)
        let chip2 = seasonChip("Staffel 2")
        XCTAssertTrue(waitForFocus(chip2), "Rechts: Staffel 2")
        shot("22-staffelchip-fokus")
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.seasonChip("Staffel 2").label.contains("ausgewählt") }, "Staffel 2 ist gewählt")
        XCTAssertTrue(waitForFocus(chip2), "Der Fokus bleibt nach der Auswahl auf dem Chip")
        shot("23-staffelchip-gewaehlt-fokus-s2")
        remote.press(.down)
        XCTAssertTrue(waitForFocus(episodeRow("Folge 1,")), "Runter von den Chips: die erste Folge der gewählten Staffel")
        logSeries("9 erste Folge")
        shot("24-folge-fokus")
        remote.press(.up)
        XCTAssertTrue(waitForFocus(chip2), "Hoch zurück auf den Chip")
        remote.press(.up)
        XCTAssertTrue(waitForFocusLabel("Regie"))
        remote.press(.up)
        XCTAssertTrue(waitForFocusLabel("Rolle"))
        remote.press(.up)
        XCTAssertTrue(waitForFocus(seriesPrimary), "Hoch bis zur Bühne: der Hauptknopf")
        XCTAssertTrue(waitForSeriesPageAtTop(), "Seite ganz oben")
        logSeries("9 zurück")
    }

    /// Schritt „Hoch, Runter aus der Tab-Leiste“ der Serienbühne: Runter landet auf dem Hauptknopf.
    func testSerieTabLeisteHochUndRunter() {
        launchSeries("rich")
        XCTAssertTrue(waitForFocus(seriesPrimary))
        remote.press(.up)
        XCTAssertTrue(waitForFocus(anyOf: [seriesTab]), "Hoch von „Weiter“ führt direkt in die Tab-Leiste")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        remote.press(.down)
        XCTAssertTrue(waitForFocus(seriesPrimary), "Runter aus der Tab-Leiste landet auf „Weiter“")
        logSeries("9 Tab-Leiste")
    }

    // MARK: - Schritt 10: Fokusfahrt durch eine lange Folgenliste

    /// 120 Folgen: zwanzigmal runter, zwanzigmal hoch (keine fokussierte Zeile klappt ihre Beschreibung auf, B-957); bis zur
    /// letzten Folge mit langer Beschreibung (vollständig im Bild); zurück bis zur Bühne, Seite ganz oben.
    func testSerieFokusfahrtLangeListe() {
        launchSeries("many")
        XCTAssertTrue(waitForFocus(seriesPrimary))
        for _ in 0..<8 where !episodeRow("Folge 1,").hasFocus {
            remote.press(.down)
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        XCTAssertTrue(waitForFocus(episodeRow("Folge 1,")), "Runter bis zur ersten Folge (eine Staffel: keine Chips)")
        var maxHeight: CGFloat = 0
        for step in 1...20 {
            remote.press(.down)
            RunLoop.current.run(until: Date().addingTimeInterval(0.35))
            maxHeight = max(maxHeight, focusedFrame().height)
            if step == 20 { logSeries("10 zwanzig runter") }
        }
        XCTAssertTrue(focusedFrame().label.hasPrefix("Folge 21,"), "Nach 20 Schritten: Folge 21 (\(focusedFrame().label))")
        for _ in 1...20 {
            remote.press(.up)
            RunLoop.current.run(until: Date().addingTimeInterval(0.35))
        }
        XCTAssertTrue(waitForFocus(episodeRow("Folge 1,")), "Zwanzig hoch: wieder die erste Folge")
        // B-957: Die fokussierte Zeile wächst nicht über ihre feste Höhe mit zwei Beschreibungszeilen (Metrik, obere Grenze)
        // und ist mindestens so hoch wie eine Zeile ohne Beschreibung (Standbild plus Innenabstand).
        XCTAssertLessThanOrEqual(maxHeight, Self.zeilenhoehe(zeilen: 2) + 1.5, "Die fokussierte Zeile klappt nicht auf (Höhe \(maxHeight))")
        XCTAssertGreaterThanOrEqual(maxHeight, 178.25 - 1.5, "Die fokussierte Zeile wurde gemessen (Höhe \(maxHeight))")
        shot("30-folgen-fokus")
        // Bis zur letzten Folge (Folge 120 mit langer Beschreibung).
        for _ in 0..<119 {
            remote.press(.down)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertTrue(waitForFocus(episodeRow("Folge 120,")), "Letzte Folge fokussiert")
        let last = focusedFrame()
        shot("31-letzte-folge")
        XCTAssertGreaterThanOrEqual(last.minY, 0, "Letzte Folge: Oberkante im Bild")
        XCTAssertLessThanOrEqual(last.maxY, 1_080, "Letzte Folge: Unterkante im Bild — die ganze Zeile ist sichtbar")
        logSeries("10 letzte Folge (Höhe \(Int(last.height)))")
        // Zurück bis zur Bühne.
        for _ in 0..<140 where !seriesPrimary.hasFocus {
            remote.press(.up)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertTrue(waitForFocus(seriesPrimary), "Zurück bis zum Hauptknopf")
        XCTAssertTrue(waitForSeriesPageAtTop(timeout: 8), "Seite ganz oben")
        logSeries("10 zurück")
    }

    /// Ruhige Folgenliste (B-957): Die Beschreibung hat mit und ohne Fokus fest zwei Zeilen. Folge 3 (drei harte Zeilen),
    /// Folge 4 (zwölf), Folge 5 (acht) und Folge 6 (eine) messen alle dieselbe Höhe — geschlossen wie fokussiert, eine
    /// kürzere Beschreibung reserviert die zweite Zeile. Die Erwartung folgt
    /// `TVDetailStageMetrics.episodeRowWithDescriptionMaxHeight` (obere Grenze; die Schrift misst rund 34,6 statt 36 pt).
    func testFolgenzeileBehaeltImFokusIhreHoehe() {
        launchSeries("zeilen")
        XCTAssertTrue(waitForFocus(seriesPrimary))
        for _ in 0..<8 where !episodeRow("Folge 1,").hasFocus {
            remote.press(.down)
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        }
        XCTAssertTrue(waitForFocus(episodeRow("Folge 1,")), "Runter bis zur ersten Folge")
        remote.press(.down)
        XCTAssertTrue(waitForFocus(episodeRow("Folge 2,")), "Nachbar von Folge 3 fokussiert")
        let namen = ["Folge 3,", "Folge 4,", "Folge 5,", "Folge 6,"]
        let soll = Self.zeilenhoehe(zeilen: 2)
        // Geschlossen: alle Zeilen mit Beschreibung gleich hoch, unabhängig von der Textlänge.
        var geschlossen: [String: CGFloat] = [:]
        for name in namen {
            let hoehe = episodeRow(name).frame.height
            XCTAssertEqual(hoehe, soll, accuracy: 6, "\(name) geschlossen: \(Int(hoehe)) pt, erwartet rund \(Int(soll)) pt")
            geschlossen[name] = hoehe
        }
        XCTAssertEqual(Set(geschlossen.values.map { Int($0.rounded()) }).count, 1, "Alle Zeilen geschlossen gleich hoch: \(geschlossen)")
        // Dieselbe Zeile fokussiert: keine Höhenänderung, auch nicht nach Ablauf einer Animation.
        for name in namen {
            let row = episodeRow(name)
            remote.press(.down)
            XCTAssertTrue(waitForFocus(row), "\(name) hat den Fokus (Fokus: \(focusedFrame().label))")
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
            XCTAssertTrue(focusedFrame().label.hasPrefix(name), "Die fokussierte Zeile ist die gemessene (\(focusedFrame().label))")
            if let vorher = geschlossen[name] {
                XCTAssertEqual(row.frame.height, vorher, accuracy: 1.5, "\(name) fokussiert gleich hoch wie geschlossen")
            }
            logSeries("10b \(name) \(Int(row.frame.height)) pt")
        }
    }

    /// Höhe der Folgenzeile bei `zeilen` Beschreibungszeilen (Formel von `episodeRowWithDescriptionMaxHeight`).
    private static func zeilenhoehe(zeilen: Int) -> CGFloat {
        let zeilenhoehe: CGFloat = 36   // TVHomeStageMetrics.descriptionHeight (72) / descriptionLineLimit (2): obere Grenze
        let text = zeilenhoehe + 32 + CGFloat(zeilen) * zeilenhoehe + 16
        return max(text, 146.25) + 32
    }

    // MARK: - Schritt 11: Start-Wahl einer Folge

    /// Folge mit Fortsetzungspunkt: „Auswahl“ zeigt den Start-Wahl-Dialog; „Neu beginnen“ startet von vorn; danach
    /// liegt der Fokus auf der Zeile.
    func testSerieStartWahlEinerFolge() {
        launchSeries("rich")
        XCTAssertTrue(waitForFocus(seriesPrimary))
        // Staffel 1: die dritte Folge trägt den Fortsetzungspunkt.
        for _ in 0..<8 where !episodeRow("Folge 3,").hasFocus {
            remote.press(.down)
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        XCTAssertTrue(waitForFocus(episodeRow("Folge 3,")), "Folge 3 fokussiert")
        remote.press(.select)
        XCTAssertTrue(app.buttons["Neu beginnen"].waitForExistence(timeout: 10), "Der Start-Wahl-Dialog erscheint")
        shot("32-startwahl")
        remote.press(.down)
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.lastPlayText.contains("von vorn") }, "„Neu beginnen“ startet von vorn: \(lastPlayText)")
        XCTAssertTrue(waitForFocus(episodeRow("Folge 3,")), "Nach dem Dialog liegt der Fokus auf der Zeile")
        logSeries("11 nach Dialog")
    }

    // MARK: - Schritt 12: Einstieg „Weiterschauen“

    /// Weiterschauen auf Staffel 2, Folge 3: richtige Staffel gewählt, Fokus **auf der Folge** und sichtbar; hoch bis
    /// zur Bühne (Seite oben); runter und wieder hoch: weiterhin oben.
    func testWeiterschauenAufStaffel2() {
        launchSeries("resumeSeason2", pushed: true)
        openPushedSeries()
        let row = episodeRow("Folge 3,")
        XCTAssertTrue(waitForFocus(row), "Der Fokus beginnt auf der Folge (Fokus: \(focusedFrame().label))")
        XCTAssertTrue(seasonChip("Staffel 2").label.contains("ausgewählt"), "Die richtige Staffel ist gewählt")
        let frame = row.frame
        XCTAssertGreaterThanOrEqual(frame.minY, 0, "Zeile sichtbar (Oberkante)")
        XCTAssertLessThanOrEqual(frame.maxY, 1_080, "Zeile sichtbar (Unterkante)")
        logSeries("12 Start auf Folge (Zeile minY \(Int(frame.minY)))")
        shot("40-weiterschauen")
        returnToStage()
        logSeries("12 zurück in der Bühne")
        // Runter und wieder hoch: weiterhin oben.
        remote.press(.down)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        remote.press(.up)
        XCTAssertTrue(waitForFocus(seriesPrimary), "Wieder auf dem Hauptknopf")
        XCTAssertTrue(waitForSeriesPageAtTop(), "Seite weiterhin ganz oben")
        logSeries("12 runter und hoch")
    }

    /// Tief in der Staffel (Folge 60 von 120): Fokus auf der Folge, Rückweg nach oben funktioniert.
    func testWeiterschauenTiefInDerStaffel() {
        launchSeries("resumeDeep", pushed: true)
        openPushedSeries()
        let row = episodeRow("Folge 60,")
        XCTAssertTrue(waitForFocus(row), "Der Fokus beginnt auf Folge 60 (Fokus: \(focusedFrame().label))")
        XCTAssertTrue(seasonChip("Staffel 1").label.contains("ausgewählt"))
        let frame = row.frame
        XCTAssertGreaterThanOrEqual(frame.minY, 0)
        XCTAssertLessThanOrEqual(frame.maxY, 1_080)
        logSeries("12 tief: Folge 60 (minY \(Int(frame.minY)))")
        shot("41-weiterschauen-tief")
        returnToStage(maxSteps: 90)
        logSeries("12 tief: zurück")
    }

    /// Staffelwechsel am Weiterschauen-Einstieg: Die bevorzugte Folge steht in Staffel 2. Wechselt der Nutzer
    /// auf Staffel 1, gilt der Einstieg nicht mehr (die Folge ist nicht sichtbar, `entry` wird `top`) und die Bindung
    /// wandert von der Zeile weg; der Fokus bleibt auf dem Chip, nie im Leeren. Zurück auf Staffel 2 gilt der Einstieg
    /// wieder; „Runter“ führt in die Liste.
    func testStaffelwechselAmWeiterschauenEinstiegVerliertDenFokusNicht() {
        launchSeries("resumeSeason2", pushed: true)
        openPushedSeries()
        XCTAssertTrue(waitForFocus(episodeRow("Folge 3,")), "Start auf der bevorzugten Folge (Fokus: \(focusedFrame().label))")
        for _ in 0..<8 where !focusedFrame().label.hasPrefix("Staffel ") {
            remote.press(.up)
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        }
        XCTAssertTrue(focusedFrame().label.hasPrefix("Staffel "), "Hoch von der Folge: ein Staffelchip (Fokus: \(focusedFrame().label))")
        for _ in 0..<3 where !seasonChip("Staffel 1").hasFocus {
            remote.press(.left)
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        XCTAssertTrue(waitForFocus(seasonChip("Staffel 1")), "Links: Chip Staffel 1 (Fokus: \(focusedFrame().label))")
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.seasonChip("Staffel 1").label.contains("ausgewählt") }, "Staffel 1 ist gewählt")
        XCTAssertTrue(episodeRow("Folge 1,").waitForExistence(timeout: 5), "Die Folgen von Staffel 1 erscheinen")
        XCTAssertTrue(waitForFocus(seasonChip("Staffel 1")), "Nach dem Wechsel bleibt der Fokus auf dem Chip, nicht im Leeren (Fokus: \(focusedFrame().label))")
        // Der Fokusring steht danach auf Staffel 2 (Sichtprobe); die Zugänglichkeit meldet `hasFocus` dort zeitweise nicht.
        // Den Beleg liefert die Auswahl selbst: Nur ein fokussierter Chip nimmt „Auswählen“ an.
        remote.press(.right)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.seasonChip("Staffel 2").label.contains("ausgewählt") }, "Staffel 2 ist wieder gewählt")
        remote.press(.down)
        XCTAssertTrue(waitUntil { self.focusedFrame().label.hasPrefix("Folge ") }, "Runter führt in die Liste (Fokus: \(focusedFrame().label))")
        logSeries("12 Staffelwechsel")
    }

    // MARK: - Schritt 14: keine Fokus-Sackgassen

    /// Serie ohne Folgen: Startziel „Details“, Rest erreichbar.
    func testSerieOhneFolgenStartetAufDetails() {
        launchSeries("noEpisodes")
        XCTAssertTrue(waitForFocus(seriesDetails), "Ohne Folgen fehlt der Hauptknopf: Startziel „Details“")
        XCTAssertFalse(seriesPrimary.exists, "Kein Hauptknopf")
        logSeries("14 ohne Folgen")
        remote.press(.down)
        XCTAssertTrue(waitForFocusLabel("Rolle"), "Runter: die Besetzung ist erreichbar")
        remote.press(.up)
        XCTAssertTrue(waitForFocus(seriesDetails), "Hoch: zurück auf „Details“")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Über die Serie"].waitForExistence(timeout: 10), "„Details“ öffnet das Info-Blatt")
        remote.press(.menu)
        XCTAssertTrue(waitForFocus(seriesDetails), "Menü führt zurück auf „Details“")
    }

    /// M3U ohne Quelle: kein Favorit; die Reihe hat zwei Knöpfe und keine Sackgasse.
    func testSerieOhneQuelleHatKeinenFavoriten() {
        launchSeries("noSource")
        XCTAssertTrue(waitForFocus(seriesPrimary))
        XCTAssertFalse(seriesFavorite.exists, "Ohne Quelle gibt es keinen Favoriten")
        remote.press(.right)
        XCTAssertTrue(waitForFocus(seriesDetails))
        remote.press(.right)
        XCTAssertTrue(waitForFocus(seriesDetails), "Am rechten Rand bleibt der Fokus auf „Details“")
        logSeries("14 ohne Quelle")
    }

    /// Leere Staffel: „Erste Staffel zeigen“ ist erreichbar und führt zurück zu Folgen.
    func testLeereStaffelBietetRueckweg() {
        launchSeries("emptySeason")
        XCTAssertTrue(waitForFocus(seriesPrimary))
        let back = app.buttons["Erste Staffel zeigen"]
        for _ in 0..<6 where !back.hasFocus {
            remote.press(.down)
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        }
        XCTAssertTrue(waitForFocus(back), "„Erste Staffel zeigen“ ist erreichbar")
        shot("50-leere-staffel")
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.seasonChip("Staffel 1").label.contains("ausgewählt") }, "Staffel 1 ist gewählt")
        XCTAssertTrue(episodeRow("Folge 1,").waitForExistence(timeout: 5), "Die Folgen erscheinen")
        logSeries("14 leere Staffel")
    }

    /// Offline: Hinweis „Folgenliste vom …“ über der Liste, für VoiceOver erreichbar (statischer Text).
    func testOfflineHinweisUeberDerListe() {
        launchSeries("offline")
        XCTAssertTrue(waitForFocus(seriesPrimary))
        let notice = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Folgenliste vom'")).firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 5), "Der Hinweis steht über der Liste")
        shot("51-offline")
    }

    // MARK: - Schritt 15: Laden und Fehler

    /// Ladezustand: Der Fokus liegt auf der Seite (nicht in der Tab-Leiste); „Menü“ führt zurück zur Liste, nicht aus
    /// der App. Danach lädt die Seite und setzt ihren Startfokus.
    func testLadezustandMenueFuehrtZurueck() {
        launchSeries("loadingSlow", pushed: true)
        openPushedSeries()
        let loading = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Wird geladen…'")).firstMatch
        XCTAssertTrue(loading.waitForExistence(timeout: 10), "Ladezustand steht")
        XCTAssertTrue(waitForFocus(loading), "Im Ladezustand liegt der Fokus auf der Seite, nicht in der Tab-Leiste")
        shot("60-laden")
        logSeries("15 Laden")
        remote.press(.menu)
        XCTAssertTrue(waitUntil { self.app.buttons["Serie öffnen"].exists }, "Menü führt zurück zur Liste")
        XCTAssertEqual(app.state, .runningForeground, "Die App läuft weiter im Vordergrund")
        logSeries("15 nach Menü")
        // Erneut öffnen: nach dem Laden der Startfokus.
        for _ in 0..<3 where !app.buttons["Serie öffnen"].hasFocus {
            remote.press(.down)
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        }
        remote.press(.select)
        XCTAssertTrue(waitForFocus(seriesPrimary, timeout: 20), "Nach dem Laden: Startfokus auf „Weiter“")
        logSeries("15 nach Laden")
    }

    /// Fehlerzustand: Fokus auf „Erneut versuchen“; die Auswahl lädt und zeigt die Seite.
    func testFehlerzustandHatFokusAufErneutVersuchen() {
        launchSeries("failed", pushed: true)
        let open = app.buttons["Serie öffnen"]
        XCTAssertTrue(open.waitForExistence(timeout: 20))
        for _ in 0..<3 where !open.hasFocus {
            remote.press(.down)
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        }
        remote.press(.select)
        let retry = app.buttons["Erneut versuchen"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForFocus(retry), "Fokus auf „Erneut versuchen“")
        shot("61-fehler")
        logSeries("15 Fehler")
        remote.press(.select)
        XCTAssertTrue(waitForFocus(seriesPrimary, timeout: 20), "Nach „Erneut versuchen“ lädt die Seite und setzt ihren Startfokus")
    }

    // MARK: - M3U-Lauf ohne Angaben

    /// Abgebrochener und ersetzter Versuch ohne Angaben: Solange ein Versuch läuft, sind Meta, Wertung und Beschreibung
    /// reserviert; nach dem Ende entfallen sie einmalig (der Titel rückt nach unten), die Reservierung bleibt nicht stehen.
    func testLaufOhneAngabenLaesstDieReservierungEnden() {
        launchSeries("sparse")
        XCTAssertTrue(waitForFocus(seriesPrimary))
        let title = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Chroniken'")).firstMatch
        let during = title.exists ? title.frame.maxY : 0
        // Nach dem abgebrochenen Versuch (0,6 s) bleibt der ersetzte reserviert (10 s); danach entfallen die Zeilen.
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertEqual(title.frame.maxY, during, accuracy: 1, "Der ersetzte Versuch läuft noch: nichts rückt nach")
        XCTAssertTrue(waitUntil(timeout: 20) { title.frame.maxY > during + 20 }, "Nach dem Ende entfallen die Zeilen: der Titel rückt nach unten")
        shot("52-ohne-angaben")
        logSeries("M3U ohne Angaben")
    }

    /// Der **echte** M3U-Ladepfad: `M3USeriesDetailScreen` mit lokalen Folgen, ohne TMDB-Zugang und damit ohne
    /// nachgelieferte Angaben. Nach dem Ende des Versuchs (`settleHeadReservation`) entfallen Wertungsreihe und
    /// Beschreibung; es bleibt die Meta-Zeile (Staffelzahl entfällt nie). Der Abstand von der Titelgruppe zur Knopfreihe ist
    /// dann Textabstand 16 + Meta 32 + Knopfabstand 24 (`TVHomeStageMetrics`). Bliebe die Reservierung stehen, kämen
    /// Wertungsreihe und Beschreibung dazu (mehr als 150 pt). Die erste Knopfposition wird erst nach dem Startfokus
    /// erfasst; der lokale Versuch kann dann schon beendet sein. Geprüft wird darum nur, dass die Knopfreihe ab diesem
    /// Zeitpunkt still steht — die unveränderliche Sollposition belegt `TVDetailStageMetricsTests`
    /// (`buttonRowStaysPutForEveryCombination`).
    func testM3USeiteOhneAngabenBeendetDieReservierungImEchtenLadepfad() {
        launchSeries("m3uOhneAngaben")
        let geladen = waitForFocus(seriesPrimary, timeout: 30)
        if !geladen { shot("53-m3u-nicht-geladen") }
        XCTAssertTrue(geladen, "Die Seite lädt und setzt ihren Startfokus (Fokus: \(focusedFrame().label))")
        let title = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Kaltenbach'")).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        let buttonsTop = seriesPrimary.frame.minY
        XCTAssertTrue(
            waitUntil(timeout: 10) { self.seriesPrimary.frame.minY - title.frame.maxY < 100 },
            "Der Versuch ist zu Ende: Wertungsreihe und Beschreibung entfallen (Abstand \(Int(self.seriesPrimary.frame.minY - title.frame.maxY)) pt)"
        )
        XCTAssertEqual(seriesPrimary.frame.minY, buttonsTop, accuracy: 1, "Die Knopfreihe steht seit dem Startfokus still")
        shot("53-m3u-echter-ladepfad")
        logSeries("M3U echter Ladepfad")
    }

    // MARK: - Hilfen

    private var seriesPrimary: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Weiter' OR label BEGINSWITH 'Von vorn'")).firstMatch
    }

    private var seriesDetails: XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Details'")).firstMatch }

    private var seriesFavorite: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == 'Zu Favoriten hinzufügen' OR label == 'Aus Favoriten entfernen'")).firstMatch
    }

    private var seriesTab: XCUIElement { app.tabBars.buttons["Serie"] }

    private var lastPlayText: String {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Wiedergabe: '")).firstMatch.label
    }

    /// Wartet, bis das fokussierte Element einen Namen im Label trägt (Besetzung: Der Fokus landet nach „Runter“ auf
    /// der Kachel, die der Knopfreihe geometrisch am nächsten liegt, nicht zwingend auf der ersten).
    private func waitForFocusLabel(_ part: String, timeout: TimeInterval = 6) -> Bool {
        waitUntil(timeout: timeout) { self.focusedFrame().label.contains(part) }
    }

    private func seasonChip(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
    }

    private func episodeRow(_ prefix: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }

    private struct FocusedFrame {
        let label: String
        let frame: CGRect
        var height: CGFloat { frame.height }
        var minY: CGFloat { frame.minY }
        var maxY: CGFloat { frame.maxY }
    }

    private func focusedFrame() -> FocusedFrame {
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        guard focused.exists else { return FocusedFrame(label: "(nichts)", frame: .zero) }
        return FocusedFrame(label: focused.label, frame: focused.frame)
    }

    /// Steht die Seite ganz oben? Die Knopfreihe sitzt dann `bottomInset` über dem Bühnenfuß (≥ 900 pt).
    private func waitForSeriesPageAtTop(timeout: TimeInterval = 5) -> Bool {
        waitUntil(timeout: timeout) { self.seriesPrimary.exists && self.seriesPrimary.frame.minY >= 900 }
    }

    /// Hoch, bis der Hauptknopf den Fokus hat und die Seite oben steht (Rückweg nach oben).
    private func returnToStage(maxSteps: Int = 40) {
        for _ in 0..<maxSteps where !seriesPrimary.hasFocus {
            remote.press(.up)
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        XCTAssertTrue(waitForFocus(seriesPrimary), "Hoch bis zur Bühne: der Hauptknopf")
        XCTAssertTrue(waitForSeriesPageAtTop(timeout: 8), "Seite ganz oben nach der ersten Rückkehr")
    }

    /// Öffnet die gepushte Seite aus der Liste („Serie öffnen“), wie die App sie aus dem Raster pusht.
    private func openPushedSeries() {
        let open = app.buttons["Serie öffnen"]
        XCTAssertTrue(open.waitForExistence(timeout: 20))
        for _ in 0..<3 where !open.hasFocus {
            remote.press(.down)
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        }
        XCTAssertTrue(waitForFocus(open), "Fokus auf „Serie öffnen“")
        remote.press(.select)
    }

    private func logSeries(_ step: String) {
        let focused = focusedFrame()
        let line = "FOKUS: \(step) → \(focused.label) [Hauptknopf minY \(seriesPrimary.exists ? Int(seriesPrimary.frame.minY) : -1)]"
        print(line)
        XCTContext.runActivity(named: line) { _ in }
    }

    private func launchSeries(_ fixture: String, pushed: Bool = false) {
        let environment = ProcessInfo.processInfo.environment
        var arguments = ["-UITestTVSeries", fixture, "-AppleLanguages", "(de)", "-AppleLocale", "de_DE",
            "-debugTitleGroupingReadGate", "NO", "-debugTitleGroupingWriteGate", "NO"
        ]
        arguments += ["-artworkPresentationDetailStyle", environment["R6_ARRANGEMENT"] == "poster" ? "poster" : "backdrop"]
        if let style = environment["R6_STYLE"], !style.isEmpty { arguments += ["-UITestTVDetailStyle", style.lowercased()] }
        if environment["R6_REDUCE_MOTION"] == "1" { arguments += ["-UIAccessibilityReduceMotionEnabled", "1"] }
        app.launchArguments = arguments
        app.launch()
        guard !pushed else { return }
        // Der Prüfstand sitzt in einer Tab-Leiste, die beim Start den Fokus nimmt; „Runter“ bringt ihn in den Inhalt.
        guard seriesTab.waitForExistence(timeout: 30) else { return }
        if waitUntil(timeout: 3, { self.seriesTab.hasFocus }) { remote.press(.down) }
    }
}

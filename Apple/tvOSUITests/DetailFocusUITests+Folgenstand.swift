import XCTest
import notify

/// UT3-M (B-908 P5d-3b, Plan §29.29.4, §29.30 N6): der Folgenstand der M3U-Seite auf dem Apple TV. Prüfstand `TVVersionHarness` mit
/// `-UITestTVVersionEpisodeStand YES`: Der Leser antwortet fest (Folge 1 in der anderen Fassung fertig, Folge 2 mit Teilstand) und
/// `.own`, solange die andere Fassung gesperrt oder das Deck entwertet ist. Die Marken „Wiedergabe“ und „Starts“ kommen aus der
/// **aktiven Serienprobe** (Folgenkennung und Startart). Je Schritt eine Zeile „FOKUS: …“. Läuft nicht in der CI.
extension DetailFocusUITests {
    private func standPost(_ action: String) { notify_post("de.lokalwerk.luminatv.uitest.tvversion." + action) }

    private func standMarker(_ prefix: String) -> String {
        let element = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
        return element.exists ? element.label : "(fehlt)"
    }

    private func standRow(_ number: Int) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Folge \(number)'")).firstMatch
    }

    private func standFocus() -> String {
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        return focused.exists ? "„\(focused.label)“" : "(nichts)"
    }

    /// Fährt „Runter“, bis die Zeile den Fokus hat (zwischen Hauptknopf und Zeilen liegen die Staffelleiste und weitere Ziele).
    private func standFocusRow(_ number: Int) -> Bool {
        for _ in 0..<6 {
            if standRow(number).exists, standRow(number).hasFocus { return true }
            remote.press(.down)
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        }
        return standRow(number).exists && standRow(number).hasFocus
    }

    private func standLog(_ test: String, _ step: String) {
        let line = "FOKUS: \(test) \(step) → \(standFocus()) [Knopf: \(seriesMainButton.exists ? seriesMainButton.label : "fehlt"), " +
            "Folge 1: \(standRow(1).exists ? standRow(1).label : "fehlt"), \(standMarker("Wiedergabe: ")), \(standMarker("Starts: "))]"
        print(line)
        XCTContext.runActivity(named: line) { _ in }
    }

    private func standLaunch(caseName: String = "m3u2", extra: [String] = []) {
        launchFassung(caseName, extra: ["-UITestTVVersionEpisodeStand", "YES"] + extra)
        XCTAssertTrue(seriesMainButton.waitForExistence(timeout: 30), "Der Knopf steht")
    }

    /// „bedienbar“: Knopf „Weiter: S01 E02“, Folge 1 „Gesehen“; `devalue` nimmt die Marke weg, der Fokus auf Folge 1 bleibt; `restore` bringt sie zurück.
    func testUT3M_bedienbar() {
        continueAfterFailure = true
        standLaunch()
        XCTAssertTrue(
            waitUntil(timeout: 20) { self.seriesMainButton.label.hasPrefix("Weiter: S01 E02") }, "Knopf zielt auf Folge 2 (\(seriesMainButton.label))"
        )
        XCTAssertTrue(standRow(1).label.contains("Gesehen"), "Folge 1 trägt „Gesehen“ aus der anderen Fassung (\(standRow(1).label))")
        standLog("UT3-M", "Start")
        shot("UT3-M-bedienbar-start")
        // Fokus auf Folge 1: vom Hauptknopf zu den Zeilen.
        XCTAssertTrue(standFocusRow(1), "Fokus auf Folge 1 (\(standFocus()))")
        standLog("UT3-M", "Fokus auf Folge 1")
        standPost("devalue")
        XCTAssertTrue(waitUntil(timeout: 20) { !self.standRow(1).label.contains("Gesehen") }, "Die Marke ist weg")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        standLog("UT3-M", "devalue")
        shot("UT3-M-bedienbar-nach-devalue")
        let heldDevalue = standRow(1).exists && standRow(1).hasFocus
        XCTAssertTrue(seriesMainButton.label.hasPrefix("Weiter: S01 E01"), "Knopf: Folge 1 (\(seriesMainButton.label))")
        standPost("restore")
        XCTAssertTrue(waitUntil(timeout: 20) { self.standRow(1).label.contains("Gesehen") }, "Die Marke kehrt zurück")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        standLog("UT3-M", "restore")
        shot("UT3-M-bedienbar-nach-restore")
        let heldRestore = standRow(1).exists && standRow(1).hasFocus
        let verdict = heldDevalue && heldRestore ? "Fokus hält" : "Fokus springt"
        print("FOKUS: UT3-M Urteil bedienbar → \(verdict) (devalue: \(heldDevalue), restore: \(heldRestore))")
        XCTAssertTrue(heldDevalue, "devalue: Fokus bleibt auf Folge 1")
        XCTAssertTrue(heldRestore, "restore: Fokus bleibt auf Folge 1")
    }

    /// „Dialog“: Select auf Folge 2 (fremder Teilstand) öffnet den **echten** Dialog; „Fortsetzen“ startet Folge 2 (genau ein Start). Zweiter Lauf:
    /// Dialog offen, `devalue`: Der Dialog ist zu, der Fokus liegt auf Folge 2, es gibt keinen weiteren Start.
    func testUT3M_dialog() {
        continueAfterFailure = true
        standLaunch()
        XCTAssertTrue(waitUntil(timeout: 20) { self.standRow(1).label.contains("Gesehen") }, "Der Titelstand steht")
        XCTAssertTrue(standFocusRow(2), "Fokus auf Folge 2 (\(standFocus()))")
        standLog("UT3-M-Dialog", "Fokus auf Folge 2")
        remote.press(.select)
        let dialog = app.buttons["Fortsetzen"]
        XCTAssertTrue(dialog.waitForExistence(timeout: 10), "Der echte Dialog erscheint")
        shot("UT3-M-dialog-offen")
        standLog("UT3-M-Dialog", "Dialog offen")
        remote.press(.select) // „Fortsetzen“ ist vorbelegt
        XCTAssertTrue(waitUntil { self.standMarker("Starts: ") == "Starts: 1" }, "Genau ein Start")
        XCTAssertEqual(standMarker("Wiedergabe: "), "Wiedergabe: kaltenbach-de-1-2, automatisch", "Folgenkennung und Startart")
        standLog("UT3-M-Dialog", "Fortsetzen")
        // Zweiter Lauf: Dialog offen, Entwertung.
        XCTAssertTrue(standFocusRow(2), "Fokus wieder auf Folge 2 (\(standFocus()))")
        remote.press(.select)
        XCTAssertTrue(app.buttons["Fortsetzen"].waitForExistence(timeout: 10), "Der Dialog ist wieder offen")
        standPost("devalue")
        XCTAssertTrue(waitUntil(timeout: 20) { !self.app.buttons["Fortsetzen"].exists }, "Der Dialog ist zu")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        shot("UT3-M-dialog-nach-devalue")
        standLog("UT3-M-Dialog", "nach devalue")
        XCTAssertTrue(standRow(2).exists && standRow(2).hasFocus, "Der Fokus liegt auf Folge 2 (\(standFocus()))")
        XCTAssertEqual(standMarker("Starts: "), "Starts: 1", "nach der Entwertung kein weiterer Start")
    }

    /// „Jugendschutz“ (nur Verdrahtung): `lockOther` sperrt die andere Fassung; Folge 1 trägt danach keine Marke mehr.
    func testUT3M_jugendschutz() {
        continueAfterFailure = true
        standLaunch(extra: ["-UITestTVVersionLocks", "YES"])
        XCTAssertTrue(waitUntil(timeout: 20) { self.standRow(1).label.contains("Gesehen") }, "Der Titelstand steht")
        standPost("lockOther")
        XCTAssertTrue(waitUntil(timeout: 20) { !self.standRow(1).label.contains("Gesehen") }, "Folge 1 trägt keine Marke mehr")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        standLog("UT3-M-Jugendschutz", "lockOther")
        shot("UT3-M-jugendschutz-nach-lockother")
        XCTAssertTrue(seriesMainButton.label.hasPrefix("Weiter: S01 E01"), "Knopf: eigener Rückfall (\(seriesMainButton.label))")
    }

    /// „Tor zu bei offener Seite“: Schließt das Lese-Tor, fällt die Seite auf den eigenen Stand zurück — und ein
    /// frischer Tipp auf die Zeile startet die eigene Folge (ohne eigenen Teilstand direkt, ohne Dialog).
    func testUT3M_torZuBeiOffenerSeite() {
        continueAfterFailure = true
        standLaunch()
        XCTAssertTrue(waitUntil(timeout: 20) { self.standRow(1).label.contains("Gesehen") }, "Der Titelstand steht")
        XCTAssertTrue(standFocusRow(2), "Fokus auf Folge 2 (\(standFocus()))")
        standPost("gateClosed")
        XCTAssertTrue(waitUntil(timeout: 20) { !self.standRow(1).label.contains("Gesehen") }, "Die Marke ist weg (Tor zu)")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        standLog("UT3-M-Tor", "gateClosed")
        XCTAssertTrue(standRow(2).exists && standRow(2).hasFocus, "Der Fokus bleibt auf Folge 2 (\(standFocus()))")
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.standMarker("Starts: ") == "Starts: 1" }, "Der frische Tipp startet")
        XCTAssertEqual(standMarker("Wiedergabe: "), "Wiedergabe: kaltenbach-de-1-2, automatisch", "die eigene Folge, ohne Dialog")
        standLog("UT3-M-Tor", "nach Tipp")
        shot("UT3-M-tor-zu-nach-tipp")
    }

    // MARK: UT3-X (Xtream-Seite, B-908 P5d-4)

    /// „bedienbar“ (Xtream): Knopf „Weiter: S01 E02“, Folge 1 „Gesehen“; `devalue` nimmt die Marke weg, der Fokus auf Folge 1 bleibt; `restore` bringt sie zurück.
    func testUT3X_bedienbar() {
        continueAfterFailure = true
        standLaunch(caseName: "serie2")
        XCTAssertTrue(
            waitUntil(timeout: 20) { self.seriesMainButton.label.hasPrefix("Weiter: S01 E02") }, "Knopf zielt auf Folge 2 (\(seriesMainButton.label))"
        )
        XCTAssertTrue(standRow(1).label.contains("Gesehen"), "Folge 1 trägt „Gesehen“ aus der anderen Fassung (\(standRow(1).label))")
        standLog("UT3-X", "Start")
        shot("UT3-X-bedienbar-start")
        XCTAssertTrue(standFocusRow(1), "Fokus auf Folge 1 (\(standFocus()))")
        standLog("UT3-X", "Fokus auf Folge 1")
        standPost("devalue")
        XCTAssertTrue(waitUntil(timeout: 20) { !self.standRow(1).label.contains("Gesehen") }, "Die Marke ist weg")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        standLog("UT3-X", "devalue")
        shot("UT3-X-bedienbar-nach-devalue")
        let heldDevalue = standRow(1).exists && standRow(1).hasFocus
        XCTAssertTrue(seriesMainButton.label.hasPrefix("Weiter: S01 E01"), "Knopf: Folge 1 (\(seriesMainButton.label))")
        standPost("restore")
        XCTAssertTrue(waitUntil(timeout: 20) { self.standRow(1).label.contains("Gesehen") }, "Die Marke kehrt zurück")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        standLog("UT3-X", "restore")
        shot("UT3-X-bedienbar-nach-restore")
        let heldRestore = standRow(1).exists && standRow(1).hasFocus
        let verdict = heldDevalue && heldRestore ? "Fokus hält" : "Fokus springt"
        print("FOKUS: UT3-X Urteil bedienbar → \(verdict) (devalue: \(heldDevalue), restore: \(heldRestore))")
        XCTAssertTrue(heldDevalue, "devalue: Fokus bleibt auf Folge 1")
        XCTAssertTrue(heldRestore, "restore: Fokus bleibt auf Folge 1")
    }

    /// „Dialog“ (Xtream): Select auf Folge 2 (fremder Teilstand) öffnet den **echten** Dialog; „Fortsetzen“ startet Folge 2 (genau ein Start). Zweiter Lauf:
    /// Dialog offen, `devalue`: Der Dialog ist zu, der Fokus liegt auf Folge 2, es gibt keinen weiteren Start.
    func testUT3X_dialog() {
        continueAfterFailure = true
        standLaunch(caseName: "serie2")
        XCTAssertTrue(waitUntil(timeout: 20) { self.standRow(1).label.contains("Gesehen") }, "Der Titelstand steht")
        XCTAssertTrue(standFocusRow(2), "Fokus auf Folge 2 (\(standFocus()))")
        standLog("UT3-X-Dialog", "Fokus auf Folge 2")
        remote.press(.select)
        let dialog = app.buttons["Fortsetzen"]
        XCTAssertTrue(dialog.waitForExistence(timeout: 10), "Der echte Dialog erscheint")
        shot("UT3-X-dialog-offen")
        standLog("UT3-X-Dialog", "Dialog offen")
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.standMarker("Starts: ") == "Starts: 1" }, "Genau ein Start")
        XCTAssertEqual(standMarker("Wiedergabe: "), "Wiedergabe: 1012, automatisch", "Folgenkennung und Startart")
        standLog("UT3-X-Dialog", "Fortsetzen")
        XCTAssertTrue(standFocusRow(2), "Fokus wieder auf Folge 2 (\(standFocus()))")
        remote.press(.select)
        XCTAssertTrue(app.buttons["Fortsetzen"].waitForExistence(timeout: 10), "Der Dialog ist wieder offen")
        standPost("devalue")
        XCTAssertTrue(waitUntil(timeout: 20) { !self.app.buttons["Fortsetzen"].exists }, "Der Dialog ist zu")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        shot("UT3-X-dialog-nach-devalue")
        standLog("UT3-X-Dialog", "nach devalue")
        XCTAssertTrue(standRow(2).exists && standRow(2).hasFocus, "Der Fokus liegt auf Folge 2 (\(standFocus()))")
        XCTAssertEqual(standMarker("Starts: "), "Starts: 1", "nach der Entwertung kein weiterer Start")
    }

    /// „Jugendschutz“ (Xtream, nur Verdrahtung): `lockOther` sperrt die andere Fassung; Folge 1 trägt danach keine Marke mehr.
    func testUT3X_jugendschutz() {
        continueAfterFailure = true
        standLaunch(caseName: "serie2", extra: ["-UITestTVVersionLocks", "YES"])
        XCTAssertTrue(waitUntil(timeout: 20) { self.standRow(1).label.contains("Gesehen") }, "Der Titelstand steht")
        standPost("lockOther")
        XCTAssertTrue(waitUntil(timeout: 20) { !self.standRow(1).label.contains("Gesehen") }, "Folge 1 trägt keine Marke mehr")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        standLog("UT3-X-Jugendschutz", "lockOther")
        shot("UT3-X-jugendschutz-nach-lockother")
        XCTAssertTrue(seriesMainButton.label.hasPrefix("Weiter: S01 E01"), "Knopf: eigener Rückfall (\(seriesMainButton.label))")
    }

    /// „Tor zu bei offener Seite“ (Xtream): Schließt das Lese-Tor, fällt die Seite auf den eigenen Stand zurück — und ein
    /// frischer Tipp auf die Zeile startet die eigene Folge (ohne eigenen Teilstand direkt, ohne Dialog).
    func testUT3X_torZuBeiOffenerSeite() {
        continueAfterFailure = true
        standLaunch(caseName: "serie2")
        XCTAssertTrue(waitUntil(timeout: 20) { self.standRow(1).label.contains("Gesehen") }, "Der Titelstand steht")
        XCTAssertTrue(standFocusRow(2), "Fokus auf Folge 2 (\(standFocus()))")
        standPost("gateClosed")
        XCTAssertTrue(waitUntil(timeout: 20) { !self.standRow(1).label.contains("Gesehen") }, "Die Marke ist weg (Tor zu)")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        standLog("UT3-X-Tor", "gateClosed")
        XCTAssertTrue(standRow(2).exists && standRow(2).hasFocus, "Der Fokus bleibt auf Folge 2 (\(standFocus()))")
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.standMarker("Starts: ") == "Starts: 1" }, "Der frische Tipp startet")
        XCTAssertEqual(standMarker("Wiedergabe: "), "Wiedergabe: 1012, automatisch", "die eigene Folge, ohne Dialog")
        standLog("UT3-X-Tor", "nach Tipp")
        shot("UT3-X-tor-zu-nach-tipp")
    }
}

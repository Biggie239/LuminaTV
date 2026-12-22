import XCTest

/// Fokusprotokoll „Überspringen“ und „Nächste Folge“ als Systemaktion auf dem Apple TV (B-907 PR 4b, Projektregel
/// „tvOS: Fokusweg testen“).
///
/// **Läuft nur auf Anforderung:** Der Test braucht Netz (Demo-Playlist, Big Buck Bunny, rund 10 Minuten) und ist ohne die
/// Umgebungsvariable `LUMINA_PR4B_FOKUS` (als `TEST_RUNNER_LUMINA_PR4B_FOKUS=1`) übersprungen; die CI bleibt unberührt.
/// Ist `PR4B_SHOT_DIR` gesetzt (als `TEST_RUNNER_PR4B_SHOT_DIR`), legt er die Bildschirmfotos dort als PNG ab.
///
/// Die Folgen der Serie „Harbor Nights“ sind MP4 und laufen mit `-playbackPrefersNativePlayer YES` über AVKit.
/// Die Systemaktion steht nicht im Zugriffsbaum des Tests: Belege sind Bildschirmfotos und „FOKUS:“-Zeilen. Im
/// Simulator blendet nur Play/Pause die Systemleiste ein, Pfeiltasten nicht.
@MainActor
final class SkipOfferSystemActionsUITests: XCTestCase {
    private lazy var app = XCUIApplication()
    private let remote = XCUIRemote.shared

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["LUMINA_PR4B_FOKUS"] == "1",
            "Fokusprotokoll nur auf Anforderung (LUMINA_PR4B_FOKUS=1)"
        )
    }

    func testIntroUndAbspannAlsSystemaktion() throws {
        launch()
        try openFirstEpisodeOfHarborNights()
        // 1) AVKit belegt: Die Systemleiste erscheint mit Play/Pause (kein CINÉ-Overlay).
        remote.press(.playPause)
        pause(1)
        shot("01-avkit-systemleiste")
        logFocus("AVKit-Systemleiste nach Play/Pause")
        remote.press(.playPause)

        // 2) Intro (10–70 s): Die Kapsel „Überspringen“ steht bei ausgeblendeter Leiste, fokussiert.
        pause(14)
        shot("02-intro-ueberspringen")
        logFocus("Intro, Leiste ausgeblendet")
        // Play/Pause blendet die Leiste ein: Die Kapsel verschwindet, nach dem Ausblenden ist sie wieder da.
        remote.press(.playPause)
        pause(1)
        shot("03-intro-leiste-sichtbar-kapsel-weg")
        logFocus("Intro, Leiste sichtbar")
        remote.press(.playPause)
        pause(6)
        shot("04-intro-kapsel-wieder-da")
        logFocus("Intro, Leiste wieder ausgeblendet")
        remote.press(.select)
        pause(3)
        shot("05-intro-nach-select")
        logFocus("Intro, nach Select (Sprung nach 70 s)")

        // 3) Abspann (ab etwa 416 s): „Nächste Folge“ erscheint und löst nie von selbst aus.
        for _ in 0..<35 { remote.press(.right); pause(0.3) }
        remote.press(.playPause)
        pause(1)
        remote.press(.playPause)
        pause(6)
        shot("06-abspann-naechste-folge")
        logFocus("Abspann, Aktion „Nächste Folge“")
        // Mindestens 15 s beobachten: kein Wechsel ohne Druck.
        pause(16)
        shot("07-abspann-nach-16s-ohne-druck")
        logFocus("Abspann, 16 s ohne Druck")
        remote.press(.select)
        pause(8)
        shot("08-abspann-nach-select-neue-folge")
        logFocus("Abspann, nach Select (Folgenwechsel)")

        // 4) Menü verlässt den Player.
        remote.press(.menu)
        pause(2)
        shot("09-menue-verlaesst-player")
        logFocus("Menü")
    }

    /// Ein Film trägt keinen Abschnitt: Auch nach 20 s Wiedergabe steht keine Systemaktion (Belege: Foto, FOKUS-Zeile).
    func testFilmOhneSystemaktion() throws {
        launch()
        XCTAssertTrue(app.tabBars.buttons["Filme"].waitForExistence(timeout: 120), "Tab „Filme“")
        focusTab("Filme")
        remote.press(.select)
        pause(1.5)
        remote.press(.down)
        pause(1)
        remote.press(.select)
        pause(1.5)
        shot("10-film-liste")
        remote.press(.select)
        pause(1.5)
        shot("11-film-detail")
        remote.press(.select)
        if app.buttons["Neu beginnen"].waitForExistence(timeout: 3) { remote.press(.select) }
        pause(20)
        shot("12-film-nach-20s-ohne-aktion")
        logFocus("Film nach 20 s, keine Systemaktion erwartet")
    }

    // MARK: - Hilfen

    private func launch() {
        app.launchArguments = [
            "-LuminaTestData", "demo",
            "-UITestEpisodeSegments", "YES",
            "-hasCompletedOnboarding", "YES",
            "-playbackPrefersNativePlayer", "YES",
            "-AppleLanguages", "(de)", "-AppleLocale", "de_DE",
            "-debugTitleGroupingReadGate", "NO", "-debugTitleGroupingWriteGate", "NO"
        ]
        app.launch()
    }

    /// Weg wie im PR-4-Fokustest (`SkipOfferFocusUITestSupport`, verworfen): Start → Tab „Serien“ → Kategorie
    /// „Serien“ → „Harbor Nights“ → Abspielen (Dialog „Neu beginnen“ bestätigen). Die Demo-Quelle legt
    /// `-LuminaTestData demo` an; der Import kann bis 180 s dauern.
    private func openFirstEpisodeOfHarborNights() throws {
        XCTAssertTrue(app.tabBars.buttons["Start"].waitForExistence(timeout: 60), "Startseite erscheint")
        XCTAssertTrue(app.tabBars.buttons["Serien"].waitForExistence(timeout: 60), "Tab „Serien“")
        focusTab("Serien")
        remote.press(.select)
        pause(1.5)
        remote.press(.down)
        let category = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Serien, '")).firstMatch
        if !category.waitForExistence(timeout: 180) { shot("00-fehler-kategorie-fehlt") }
        XCTAssertTrue(category.exists, "Kategorie „Serien“")
        for _ in 0..<4 where !category.hasFocus { remote.press(.down); pause(0.4) }
        remote.press(.select)
        let series = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Harbor Nights'")).firstMatch
        if !series.waitForExistence(timeout: 20) { shot("00-fehler-serie-fehlt") }
        XCTAssertTrue(series.exists, "Serie „Harbor Nights“")
        for _ in 0..<4 where !series.hasFocus { remote.press(.down); pause(0.4) }
        remote.press(.select)
        let play = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Weiter' OR label BEGINSWITH 'Abspielen'")).firstMatch
        if !play.waitForExistence(timeout: 20) { shot("00-fehler-detailseite") }
        XCTAssertTrue(play.exists, "Detailseite mit Abspielen-Knopf")
        XCTAssertTrue(waitForFocus(play), "Abspielen-Knopf ist vorfokussiert")
        remote.press(.select)
        if app.buttons["Neu beginnen"].waitForExistence(timeout: 10) { remote.press(.select) }
        pause(8)
    }

    /// Bringt den Fokus in der Tab-Leiste auf den Tab mit der Beschriftung.
    private func focusTab(_ label: String) {
        let tab = app.tabBars.buttons[label]
        logFocus("Vor dem Tab-Weg")
        shot("00-vor-tab-weg")
        for _ in 0..<5 where !app.tabBars.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch.exists {
            remote.press(.up)
            pause(0.6)
        }
        logFocus("Nach Hoch")
        for _ in 0..<6 where !tab.hasFocus && !focusedLabel.hasPrefix(label) { remote.press(.left); pause(0.4) }
        for _ in 0..<6 where !tab.hasFocus && !focusedLabel.hasPrefix(label) { remote.press(.right); pause(0.4) }
        logFocus("Tab „\(label)“ angesteuert")
        shot("00-tab-angesteuert")
        XCTAssertTrue(tab.hasFocus || focusedLabel.hasPrefix(label), "Tab „\(label)“ ist fokussiert")
    }

    private func waitForFocus(_ element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if element.exists && element.hasFocus { return true }
            pause(0.2)
        } while Date() < deadline
        return false
    }

    private func pause(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private var focusedLabel: String {
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        return focused.exists ? focused.label : "(nichts)"
    }

    private func logFocus(_ step: String) {
        let label = focusedLabel
        let line = "FOKUS: \(step) → \(label)"
        print(line)
        XCTContext.runActivity(named: line) { _ in }
    }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let directory = ProcessInfo.processInfo.environment["PR4B_SHOT_DIR"], !directory.isEmpty else { return }
        let url = URL(fileURLWithPath: directory).appendingPathComponent("\(name).png")
        do {
            try screenshot.pngRepresentation.write(to: url)
        } catch {
            XCTFail("Bildschirmfoto \(name) nicht abgelegt: \(error)")
        }
    }
}

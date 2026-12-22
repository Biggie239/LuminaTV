import XCTest

/// Fokusweg „laufende Sendung von vorn" auf dem Apple TV (B-891 PR 5, Projektregel „tvOS: Fokusweg
/// testen").
///
/// Die App zeigt mit `-UITestArchivePlayer <Modus>` (nur DEBUG, `TVArchivePlayerFixture`) die echte
/// Player-Bedienung über einer ungeladenen Engine, in einem `fullScreenCover` wie der echte Player (B-942) — ohne
/// Sitzung, ohne Quelle, ohne Netz. Geprüft
/// wird damit die Bedienung selbst: Chips, Vorfokus, Spulen und die Fokus-Rückfälle. Die Sitzung
/// (Neuabruf, erstes Bild, Ansage) prüfen die Paket-Tests.
///
/// Jeder Schritt landet als Zeile „FOKUS: …" im Protokoll. Ist `PR5_SHOT_DIR` gesetzt (als
/// `TEST_RUNNER_PR5_SHOT_DIR`), legt der Test seine Bildschirmfotos zusätzlich dort als PNG ab;
/// als Anhänge stehen sie immer im Ergebnispaket. Texte statt Kennungen: Sprache per
/// Launch-Argument auf Deutsch.
@MainActor
final class ArchivePlayerFocusUITests: XCTestCase {
    private lazy var app = XCUIApplication()
    private let remote = XCUIRemote.shared

    private var scrubber: XCUIElement { app.buttons["Wiedergabefortschritt"] }
    private var playbackChip: XCUIElement { app.buttons["Wiedergabe-Einstellungen"] }
    private var fromStartChip: XCUIElement { app.buttons["Von vorn"] }
    private var returnToLiveButton: XCUIElement { app.buttons["Zurück zu Live"] }
    private var fitFillChip: XCUIElement { app.buttons["Bildformat, Füllen"] }
    /// Spaltenkopf des Panels „Wiedergabe“ – eindeutig, steht nur im offenen Panel.
    private var panelColumn: XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "Tonspur")).firstMatch
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // MARK: - Abläufe

    /// Live mit Angebot → „Von vorn" → zeitversetzt (Scrubber vorfokussiert, spult) → „Zurück zu
    /// Live" → Fokus auf „Wiedergabe".
    func testVonVornUndZurueckZuLive() {
        launch(.offered)
        XCTAssertTrue(fromStartChip.waitForExistence(timeout: 30), "Chip „Von vorn“ erscheint")
        // Pause hält die Bedienung offen (kein Ausblenden nach 3,5 s während des Ablaufs).
        remote.press(.playPause)
        XCTAssertTrue(waitForFocus(playbackChip), "Live ohne Scrubber: Vorfokus auf „Wiedergabe“")
        logFocus("Start Live mit Angebot")
        XCTAssertTrue(app.staticTexts["Livewiedergabe"].exists, "LIVE-Pille im Kopf")
        shot("01-live-mit-angebot")

        remote.press(.right)
        XCTAssertTrue(waitForFocus(fromStartChip), "Rechts von „Wiedergabe“ liegt „Von vorn“")
        logFocus("Rechts")
        shot("02-fokus-von-vorn")

        remote.press(.select)
        XCTAssertTrue(scrubber.waitForExistence(timeout: 10), "Zeitversetzt erscheint der Scrubber")
        XCTAssertTrue(waitForFocus(scrubber), "Scrubber ist vorfokussiert")
        logFocus("Auswahl „Von vorn“")
        XCTAssertTrue(app.staticTexts["Zeitversetzte Wiedergabe"].exists, "Kopfpille „Zeitversetzt“")
        XCTAssertFalse(app.staticTexts["Livewiedergabe"].exists, "keine LIVE-Pille mehr")
        XCTAssertFalse(fromStartChip.exists, "„Von vorn“ ist durch „Zurück zu Live“ ersetzt")
        XCTAssertTrue(returnToLiveButton.exists, "„Zurück zu Live“ steht am selben Platz")
        XCTAssertTrue(app.staticTexts["Wischen: Spulen · Klick: Pause · Zurück: Beenden"].exists, "Hinweiszeile wie beim Film")
        let start = scrubberValue
        XCTAssertTrue(start.hasPrefix("0 Sekunden von 45 Minuten"), "Wert in Sendungszeit: \(start)")
        shot("03-zeitversetzt-scrubber")

        remote.press(.right)
        XCTAssertTrue(waitForValue(prefix: "10 Sekunden von 45 Minuten"), "Rechts spult +10 s: \(scrubberValue)")
        logFocus("Rechts am Scrubber → \(scrubberValue)")
        remote.press(.right)
        XCTAssertTrue(waitForValue(prefix: "40 Sekunden von 45 Minuten"), "zügig weiter: +30 s: \(scrubberValue)")
        logFocus("Rechts zügig → \(scrubberValue)")
        shot("04-zeitversetzt-gespult")
        remote.press(.left)
        XCTAssertTrue(waitForValue(prefix: "30 Sekunden von 45 Minuten"), "Richtungswechsel: −10 s: \(scrubberValue)")
        logFocus("Links → \(scrubberValue)")

        moveFocusFromScrubberToReturnToLive()
        shot("05-fokus-zurueck-zu-live")

        remote.press(.select)
        XCTAssertTrue(fromStartChip.waitForExistence(timeout: 10), "Zurück bei Live mit Angebot")
        XCTAssertFalse(scrubber.exists, "Live hat keinen Scrubber")
        XCTAssertTrue(waitForFocus(playbackChip), "Fokus landet auf „Wiedergabe“, nicht im Nichts")
        logFocus("Auswahl „Zurück zu Live“")
    }

    /// Zeitversetzt bei ausgeblendeter Bedienung: Links/Rechts blendet ein und spult (statt zu zappen).
    func testAusgeblendetSpultLinksRechts() {
        launch(.timeShifted)
        XCTAssertTrue(scrubber.waitForExistence(timeout: 30))
        XCTAssertTrue(waitForFocus(scrubber), "Scrubber ist vorfokussiert")
        logFocus("Start zeitversetzt")
        // Ausgeblendet nimmt die Bedienung sich aus der Fokuskette; der Fokus geht an die Bildfläche.
        XCTAssertTrue(waitForFocusLoss(scrubber, timeout: 15), "Bedienung blendet nach 3,5 s aus")
        logFocus("ausgeblendet")
        // Ausblenden ist eine 0,2-s-Animation; das Foto soll den Endzustand zeigen.
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        shot("06-ausgeblendet")

        remote.press(.right)
        XCTAssertTrue(waitForValue(prefix: "12 Minuten und 44 Sekunden von 45 Minuten"), "Rechts blendet ein und spult +10 s: \(scrubberValue)")
        XCTAssertTrue(app.staticTexts["Zeitversetzte Wiedergabe"].exists, "Kopfpille sichtbar")
        logFocus("Rechts bei ausgeblendeter Bedienung → \(scrubberValue)")
        shot("07-eingeblendet-gespult-kopfpille")
        remote.press(.left)
        XCTAssertTrue(waitForValue(prefix: "12 Minuten und 34 Sekunden von 45 Minuten"), "Links spult zurück: \(scrubberValue)")
        logFocus("Links → \(scrubberValue)")
        // Kein Fokus im Nichts: Nach dem Einblenden liegt der Fokus auf dem Scrubber — XCUITest meldet
        // ihn dort direkt nach dem Einblenden nicht immer, der Schritt nach unten belegt ihn.
        remote.press(.down)
        logFocus("Runter")
        shot("07b-runter-nach-einblenden")
        // B-941: Nach dem Einblenden meldet XCUITest auch den Fokus auf „Wiedergabe“ nicht (im Bild liegt er dort,
        // Diagnose 2026-12-06). Belegt wird er über die Wirkung: Rechts neben „Wiedergabe“ steht „Zurück zu Live“, und die
        // Auswahl führt zu Live. Vom früheren Ziel „Bildformat“ aus gibt es rechts nichts, die Auswahl schaltete nur das Bildformat.
        remote.press(.right)
        remote.press(.select)
        XCTAssertTrue(fromStartChip.waitForExistence(timeout: 10), "Runter → Rechts → Auswahl führt zu Live (B-941)")
        logFocus("Rechts, Auswahl")
    }

    /// B-942: Ein Klick bei ausgeblendeter Bedienung blendet sie ein, der Fokus liegt danach auf dem Startfokus Spulleiste.
    /// Vorher blieb der Fokus beim Ausblenden an der gesperrten Spulleiste hängen, die Bildfläche bekam den Klick nie.
    func testKlickBlendetAusgeblendeteBedienungEin() {
        launch(.timeShifted)
        XCTAssertTrue(scrubber.waitForExistence(timeout: 30))
        XCTAssertTrue(waitForFocus(scrubber), "Scrubber ist vorfokussiert")
        XCTAssertTrue(waitForFocusLoss(scrubber, timeout: 15), "Bedienung blendet nach 3,5 s aus")
        logFocus("ausgeblendet")
        remote.press(.select)
        XCTAssertTrue(waitForFocus(scrubber), "Klick blendet ein, Fokus auf der Spulleiste (B-942)")
        logFocus("Klick")
        shot("13-klick-eingeblendet")
        // Auch das zweite Ausblenden gibt den Fokus ab.
        XCTAssertTrue(waitForFocusLoss(scrubber, timeout: 15), "Bedienung blendet wieder aus")
        remote.press(.select)
        XCTAssertTrue(waitForFocus(scrubber), "Auch der zweite Klick blendet ein")
        logFocus("zweiter Klick")
    }

    /// B-942 bei Live: Klick blendet ein, der Fokus liegt auf „Wiedergabe“. Belegt über die Wirkung (XCUITest meldet den
    /// Fokus direkt nach dem Einblenden nicht verlässlich, s. B-941): Rechts neben „Wiedergabe“ steht „Von vorn“.
    func testKlickBlendetLiveBedienungEin() {
        launch(.offered)
        XCTAssertTrue(playbackChip.waitForExistence(timeout: 30))
        XCTAssertTrue(waitForFocus(playbackChip), "„Wiedergabe“ ist vorfokussiert")
        XCTAssertTrue(waitForFocusLoss(playbackChip, timeout: 15), "Bedienung blendet nach 3,5 s aus")
        logFocus("ausgeblendet")
        remote.press(.select)
        remote.press(.right)
        remote.press(.select)
        XCTAssertTrue(scrubber.waitForExistence(timeout: 10), "Klick blendet ein, Rechts + Auswahl startet „Von vorn“ (B-942)")
        logFocus("Klick, Rechts, Auswahl")
    }

    /// B-941: „Runter“ von der Spulleiste landet auf dem ersten Chip „Wiedergabe“ (nicht auf „Bildformat“ unter der Mitte),
    /// und nach dem Schließen des Panels kehrt der Fokus auf den Chip zurück, der es geöffnet hat (Nutzerentscheid 2026-12-06;
    /// vorher griff beim Film und zeitversetzt der Startfokus Spulleiste).
    func testRunterAufWiedergabeUndZurueckAusDemPanel() {
        launch(.timeShifted)
        XCTAssertTrue(scrubber.waitForExistence(timeout: 30))
        XCTAssertTrue(waitForFocus(scrubber), "Scrubber ist vorfokussiert")
        // Pause hält die Bedienung offen.
        remote.press(.playPause)
        logFocus("Start zeitversetzt, Pause")

        remote.press(.down)
        XCTAssertTrue(waitForFocus(playbackChip), "Runter landet auf „Wiedergabe“")
        logFocus("Runter")
        shot("10-runter-wiedergabe")

        remote.press(.select)
        XCTAssertTrue(panelColumn.waitForExistence(timeout: 5), "Panel „Wiedergabe“ ist offen (Spalte „Tonspur“)")
        XCTAssertTrue(waitForFocusLoss(playbackChip, timeout: 5), "Panel nimmt den Fokus")
        logFocus("Auswahl „Wiedergabe“ → Panel")
        shot("11-panel-offen")
        remote.press(.menu)
        XCTAssertTrue(waitUntilGone(panelColumn, timeout: 5), "Menü schließt das Panel")
        XCTAssertTrue(waitForFocus(playbackChip), "Nach dem Schließen zurück auf „Wiedergabe“, nicht auf den Scrubber")
        logFocus("Menü → Panel zu")
        shot("12-panel-zu-fokus-wiedergabe")

        remote.press(.up)
        XCTAssertTrue(waitForFocus(scrubber), "Hoch führt zurück auf den Scrubber")
        logFocus("Hoch")
    }

    /// Endet die Sendung, verschwindet „Von vorn" — der Fokus darunter wandert auf „Wiedergabe".
    func testChipVerschwindetUnterDemFokus() {
        launch(.expiring)
        XCTAssertTrue(fromStartChip.waitForExistence(timeout: 30))
        remote.press(.playPause)
        XCTAssertTrue(waitForFocus(playbackChip))
        remote.press(.right)
        XCTAssertTrue(waitForFocus(fromStartChip), "„Von vorn“ fokussiert")
        logFocus("Rechts")
        XCTAssertTrue(waitUntilGone(fromStartChip, timeout: 45), "Mit dem Sendungsende verschwindet der Chip")
        XCTAssertTrue(waitForFocus(playbackChip), "Fokus wandert auf „Wiedergabe“")
        logFocus("Sendungsende")
        shot("08-chip-weg-fokus-wiedergabe")
    }

    /// F3: „lässt sich nicht von vorn abspielen" — „Zurück zu Live" ist fokussiert und führt zu Live.
    func testFehleransichtZurueckZuLive() {
        launch(.failed)
        XCTAssertTrue(app.staticTexts["Diese Sendung lässt sich gerade nicht von vorn abspielen."].waitForExistence(timeout: 30))
        XCTAssertTrue(waitForFocus(returnToLiveButton), "„Zurück zu Live“ trägt den Fokus")
        XCTAssertFalse(app.buttons["Erneut versuchen"].exists, "kein „Erneut versuchen“")
        logFocus("Fehleransicht")
        shot("09-fehleransicht")

        remote.press(.select)
        XCTAssertTrue(fromStartChip.waitForExistence(timeout: 10), "Zurück bei Live")
        XCTAssertTrue(waitForFocus(playbackChip), "Fokus landet auf „Wiedergabe“")
        logFocus("Auswahl „Zurück zu Live“")
    }

    // MARK: - Hilfen

    /// Vom Scrubber nach unten auf „Wiedergabe“ (B-941) und rechts daneben auf „Zurück zu Live“.
    private func moveFocusFromScrubberToReturnToLive() {
        remote.press(.down)
        XCTAssertTrue(waitForFocus(playbackChip), "Runter landet auf „Wiedergabe“ (B-941)")
        logFocus("Runter")
        remote.press(.right)
        logFocus("Rechts")
        XCTAssertTrue(waitForFocus(returnToLiveButton), "„Zurück zu Live“ rechts neben „Wiedergabe“")
    }

    private enum Mode: String {
        case offered, expiring, timeShifted, failed
    }

    private func launch(_ mode: Mode) {
        app.launchArguments = [
            "-UITestArchivePlayer", mode.rawValue,
            "-AppleLanguages", "(de)", "-AppleLocale", "de_DE"
        ]
        app.launch()
    }

    private var scrubberValue: String { scrubber.value as? String ?? "" }

    private func waitForFocus(_ element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        waitForFocus(anyOf: [element], timeout: timeout)
    }

    private func waitForFocus(anyOf elements: [XCUIElement], timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if elements.contains(where: { $0.exists && $0.hasFocus }) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        } while Date() < deadline
        return false
    }

    private func waitForFocusLoss(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if !(element.exists && element.hasFocus) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        } while Date() < deadline
        return false
    }

    private func waitForValue(prefix: String, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if scrubberValue.hasPrefix(prefix) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        } while Date() < deadline
        return false
    }

    private func waitUntilGone(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let gone = NSPredicate(format: "exists == false")
        return XCTWaiter().wait(
            for: [XCTNSPredicateExpectation(predicate: gone, object: element)], timeout: timeout
        ) == .completed
    }

    private func logFocus(_ step: String) {
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        let label = focused.exists ? focused.label : "(nichts)"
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
        guard let directory = ProcessInfo.processInfo.environment["PR5_SHOT_DIR"], !directory.isEmpty else { return }
        let style = ProcessInfo.processInfo.environment["PR5_SHOT_SUFFIX"] ?? ""
        let url = URL(fileURLWithPath: directory).appendingPathComponent("\(name)\(style).png")
        do {
            try screenshot.pngRepresentation.write(to: url)
        } catch {
            XCTFail("Bildschirmfoto \(name) nicht abgelegt: \(error)")
        }
    }
}

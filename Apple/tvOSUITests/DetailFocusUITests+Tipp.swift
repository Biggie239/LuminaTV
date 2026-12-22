import XCTest

/// Der frühe Tipp auf „Abspielen“ und „Neu starten“ auf dem Apple TV (B-908 P4d-1, Plan §27.3, HF8 und TV3):
/// Der Prüfstand `TVMovieTapHarness` zeigt die **echte, gepushte** `MovieDetailScreen` über `MovieDetailEntry` mit der
/// Betriebsart der Fassungswahl und netzfreien Lesern (`-UITestTVTap <Fall>`, `-debugTitleGroupingReadGate YES`). Die Lesungen
/// eines Falls halten an, bis die Seite den ersten Tastendruck quittiert hat, und kommen danach drei Sekunden später. Ein
/// Start öffnet keinen Player, sondern erscheint als „Wiedergabe: …“ und „Starts: n“. Die Bereitschaft liest der Test an der
/// Kennung des Knopfes, die das Layout aus dem Wert der Seite bildet („tv-primary-ready“ / „tv-primary-dimmed“).
/// Jeder Schritt landet als Zeile „FOKUS: …“ im Protokoll. Läuft nicht in der CI (wie die übrigen tvOS-UI-Tests).
extension DetailFocusUITests {
    private var tippRestart: XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Neu starten'")).firstMatch }
    private func marker(_ prefix: String) -> String {
        let element = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
        return element.exists ? element.label : "(fehlt)"
    }
    private var tippPlay: String { marker("Wiedergabe: ") }
    private var tippStarts: String { marker("Starts: ") }
    private var primaryReady: Bool { primary.identifier == "tv-primary-ready" }

    private func launchTipp(_ fixture: String) {
        let environment = ProcessInfo.processInfo.environment
        var arguments = ["-UITestTVTap", fixture, "-debugTitleGroupingReadGate", "YES", "-debugTitleGroupingWriteGate", "NO"]
        arguments += ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE", "-artworkPresentationDetailStyle", "backdrop"]
        if let style = environment["R6_STYLE"], !style.isEmpty { arguments += ["-UITestTVDetailStyle", style.lowercased()] }
        app.launchArguments = arguments
        app.launch()
        guard primary.waitForExistence(timeout: 30) else { return }
        // Der Prüfstand sitzt in einer Tab-Leiste, die beim Start den Fokus nimmt: „Runter“ bringt ihn in den Inhalt.
        if waitUntil(timeout: 3, { self.filmTab.exists && self.filmTab.hasFocus }) { remote.press(.down) }
    }

    /// HF8: Sofortdruck, während der eigene Fortschritt noch liest und einen Fortsetzpunkt liefert — kein Start; danach
    /// stehen „Fortsetzen“ und „Neu starten“ sichtbar in der Reihe, der Fokus bleibt auf dem Hauptknopf.
    func testTippFrueh_MitFortsetzpunkt_StartetNichtUndZeigtDieKnoepfe() {
        launchTipp("resumeSlow")
        XCTAssertTrue(waitForFocus(primary))
        XCTAssertEqual(primary.identifier, "tv-primary-dimmed", "Fortschritt liest noch: Hauptknopf gedimmt")
        remote.press(.select)
        XCTAssertEqual(tippPlay, "Wiedergabe: keiner", "Kein stiller Start trotz Fortsetzpunkt")
        XCTAssertTrue(waitUntil(timeout: 25) { self.primaryReady && self.tippRestart.exists }, "Der Fortschritt trifft ein")
        XCTAssertTrue(primary.label.hasPrefix("Fortsetzen"), "Der Hauptknopf heißt jetzt: \(primary.label)")
        XCTAssertTrue(tippRestart.exists, "„Neu starten“ steht sichtbar in der Reihe")
        XCTAssertEqual(tippPlay, "Wiedergabe: keiner", "Auch danach kein Start")
        XCTAssertEqual(tippStarts, "Starts: 0")
        XCTAssertTrue(waitForFocus(primary), "Der Fokus bleibt auf dem Hauptknopf")
        logFocus("Tipp früh mit Fortsetzpunkt")
        shot("tipp-01-fortsetzpunkt")
    }

    /// TV3: Eigener Fortschritt aufgelöst, der Titelstand liest noch — Sofortdruck startet nicht, der Hauptknopf ist
    /// gedimmt; nach Eintreffen des Stands startet ein Druck mit dem Titelstand, genau einmal.
    func testTippWaehrendTitelstandLiest_StartetNichtDanachMitTitelstand() {
        launchTipp("standSlow")
        XCTAssertTrue(waitForFocus(primary))
        XCTAssertTrue(waitUntil(timeout: 10) { self.primary.identifier == "tv-primary-dimmed" }, "Titelstand liest: gedimmt")
        XCTAssertTrue(primary.label.hasPrefix("Abspielen"), "Noch ohne Stand: \(primary.label)")
        logFocus("TV3 gedimmt")
        shot("tipp-02-gedimmt")
        remote.press(.select)
        XCTAssertEqual(tippPlay, "Wiedergabe: keiner", "Sofortdruck startet nicht")
        XCTAssertEqual(tippStarts, "Starts: 0")
        XCTAssertTrue(waitUntil(timeout: 25) { self.primaryReady }, "Der Titelstand trifft ein")
        XCTAssertEqual(tippPlay, "Wiedergabe: keiner", "Das Eintreffen startet nichts von allein")
        XCTAssertTrue(primary.label.hasPrefix("Fortsetzen"), "Mit dem Titelstand: \(primary.label)")
        XCTAssertTrue(waitForFocus(primary))
        logFocus("TV3 bereit")
        shot("tipp-03-bereit")
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.tippStarts == "Starts: 1" }, "Ein Druck startet")
        XCTAssertEqual(tippPlay, "Wiedergabe: automatisch mit Titelstand", "und zwar mit dem Titelstand")
    }

    /// „Neu starten“ beachtet dieselbe Bereitschaft. Eigener Fortsetzpunkt, Titelstand liest noch: Beide Knöpfe
    /// sind gedimmt und starten nicht; nach Eintreffen des Stands starten beide.
    func testNeuStartenUnterTV3_BeideKnoepfeStartenErstNachDemTitelstand() {
        launchTipp("standSlowResume")
        XCTAssertTrue(waitForFocus(primary))
        XCTAssertTrue(waitUntil(timeout: 10) { self.tippRestart.exists && self.tippRestart.identifier == "tv-restart-dimmed" })
        XCTAssertEqual(primary.identifier, "tv-primary-dimmed", "Titelstand liest: Hauptknopf gedimmt")
        remote.press(.right)
        XCTAssertTrue(waitForFocus(tippRestart), "Rechts vom Hauptknopf liegt „Neu starten“")
        remote.press(.select)
        XCTAssertEqual(tippPlay, "Wiedergabe: keiner", "Gedimmtes „Neu starten“ startet nicht")
        remote.press(.left)
        XCTAssertTrue(waitForFocus(primary))
        remote.press(.select)
        XCTAssertEqual(tippPlay, "Wiedergabe: keiner", "Gedimmter Hauptknopf startet nicht")
        XCTAssertEqual(tippStarts, "Starts: 0")
        logFocus("Neu starten gedimmt")
        shot("tipp-04-neu-starten-gedimmt")
        XCTAssertTrue(waitUntil(timeout: 25) { self.primaryReady && self.tippRestart.identifier == "tv-restart-ready" }, "Der Stand trifft ein")
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.tippStarts == "Starts: 1" }, "Der Hauptknopf startet")
        XCTAssertEqual(tippPlay, "Wiedergabe: automatisch mit Titelstand")
        remote.press(.right)
        XCTAssertTrue(waitForFocus(tippRestart))
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.tippStarts == "Starts: 2" }, "„Neu starten“ startet nach der Bereitschaft")
        XCTAssertTrue(tippPlay.hasPrefix("Wiedergabe: von vorn"), tippPlay)
        logFocus("Neu starten bereit")
    }

    /// Gegenprobe: Bei bereitem Knopf startet ein Druck genau einmal.
    func testTippBeiBereitemKnopf_StartetGenauEinmal() {
        launchTipp("ready")
        XCTAssertTrue(waitForFocus(primary))
        XCTAssertTrue(waitUntil(timeout: 10) { self.primaryReady }, "Der Knopf ist bereit")
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.tippStarts == "Starts: 1" }, "Der Druck startet")
        XCTAssertTrue(tippPlay.hasPrefix("Wiedergabe: automatisch"), tippPlay)
        XCTAssertTrue(waitUntil(timeout: 2) { self.tippStarts != "Starts: 1" } == false, "und bleibt bei genau einem Start")
        logFocus("Gegenprobe bereit")
    }
}

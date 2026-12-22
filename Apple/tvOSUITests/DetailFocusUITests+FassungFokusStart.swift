import XCTest

/// UF2 (B-908 P4d-2, Plan §27.8): Fokus und Haken der Auswahl auf der Seite von B.
extension DetailFocusUITests {
    /// UF2: **Systemmenü, Nutzerentscheid 2026-12-04.** Der Fokus des Systemmenüs startet oben, auf dem ersten Eintrag (dem Einstieg A),
    /// auch wenn B gezeigt wird; der Haken liegt auf der gezeigten Fassung B. Der Test hält genau dieses Systemverhalten fest.
    func testUF2_SystemmenueFokusStartetObenHakenLiegtAufDerGezeigtenFassung() {
        launchFassung("film2")
        openVersionMenu()
        remote.press(.down)
        XCTAssertTrue(waitUntil { self.focusedEntryText?.hasPrefix("Englisch") == true }, "Fokus auf Fassung B")
        remote.press(.select)
        XCTAssertTrue(waitUntil { !self.versionMenuIsOpen })
        XCTAssertTrue(waitForFocus(primary, timeout: 10), "Seite von B")
        remote.press(.right)
        remote.press(.right)
        XCTAssertTrue(waitForVersionButtonFocus())
        remote.press(.select)
        XCTAssertTrue(waitUntil { self.versionMenuCells.count == 2 })
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        logFassung("UF2 Menü auf der Seite von B")
        shot("uf2-menue-auf-seite-von-b")
        let cells = versionMenuCells
        XCTAssertTrue(focusedEntryText?.hasPrefix("Deutsch") == true, "Systemverhalten: Der Fokus startet oben (Fokus: \(describeFocus()))")
        XCTAssertTrue(entryText(cells[1]).hasPrefix("Englisch") && entryIsChecked(cells[1]), "Der Haken liegt auf der gezeigten Fassung B")
        XCTAssertFalse(entryIsChecked(cells[0]), "A trägt keinen Haken")
    }
}

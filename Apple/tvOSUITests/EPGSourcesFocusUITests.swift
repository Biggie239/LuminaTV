import XCTest

/// **Fokuswege für „TV-Programm“ auf Apple TV** (B-905 PR 7b, Plan §25.7/§25.10, P7-N6, AT-6):
/// Prüft F-1 (Rail → Pane → Karten → Detail → Aktionen → Menü zurück auf dieselbe Karte),
/// F-3 („Nach unten“ bis zum Rand → Fokus wechselt auf „Nach oben“),
/// F-4 (Löschen mit vorfokussiertem „Abbrechen“ → Nachbarkarte fokussiert)
/// sowie den geschlossenen Schalter (V-01: kein Bereich „TV-Programm“ in der Rail).
///
/// Jeder Schritt protokolliert eine Zeile „FOKUS: …“. Ist `TEST_RUNNER_EPG_SHOT_DIR` gesetzt,
/// landen dort zusätzlich Bildschirmfotos (hell/dunkel über `appearance`).
@MainActor
final class EPGSourcesFocusUITests: XCTestCase {
    lazy var app = XCUIApplication()
    let remote = XCUIRemote.shared

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // MARK: - V-01 Geschlossener Schalter

    func testClosedGateHidesTVProgrammeArea() {
        launch(mode: "closed", appearance: "dark")
        let sourcesRail = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Quellen'")).firstMatch
        XCTAssertTrue(sourcesRail.waitForExistence(timeout: 8), "Rail ist sichtbar")
        let tvProgramme = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'TV-Programm'")).firstMatch
        XCTAssertFalse(tvProgramme.exists, "Bei geschlossenem Schalter fehlt „TV-Programm“ in der Rail")
        logFocus("V-01 Geschlossen: Rail ohne TV-Programm")
        shot("00-closed-rail-dark")
    }

    // MARK: - F-1 Rail → Karten → Detail → Menü → dieselbe Karte

    func testF1RailToDetailAndBackToSameCard() {
        launch(mode: "open", appearance: "dark")
        openTVProgrammePane()
        shot("01-pane-dark")

        // Rechts ins Pane → abwärts durch Playlist + eigene Quellen (inkl. „Adresse fehlt“ bei Quelle Drei).
        remote.press(.right)
        let playlistCard = card(startingWith: "Demo Playlist")
        XCTAssertTrue(waitForFocus(playlistCard), "Erster Fokus im Pane liegt auf der Playlist-Karte")
        logFocus("F-1 Pane Eintritt: Demo Playlist")

        remote.press(.down)
        let q1 = card(startingWith: "Quelle Eins")
        XCTAssertTrue(waitForFocus(q1), "Abwärts erreicht Quelle Eins")
        logFocus("F-1 Karte: Quelle Eins")

        remote.press(.down)
        let q2 = card(startingWith: "Quelle Zwei")
        XCTAssertTrue(waitForFocus(q2), "Abwärts erreicht Quelle Zwei")
        logFocus("F-1 Karte: Quelle Zwei")

        remote.press(.down)
        let q3 = card(startingWith: "Quelle Drei")
        XCTAssertTrue(waitForFocus(q3), "Abwärts erreicht Quelle Drei")
        XCTAssertTrue(
            (q3.value as? String)?.contains("Adresse fehlt auf diesem Gerät") == true,
            "Quelle Drei meldet „Adresse fehlt auf diesem Gerät“ (V-03)"
        )
        logFocus("F-1 Karte: Quelle Drei (Adresse fehlt)")

        // Zurück auf Quelle Zwei und Detail öffnen.
        remote.press(.up)
        XCTAssertTrue(waitForFocus(q2))
        remote.press(.select)

        let sixHours = button(named: "Alle 6 Stunden")
        XCTAssertTrue(sixHours.waitForExistence(timeout: 6), "Detail öffnet")
        XCTAssertTrue(
            waitForAnyFocused(label: "Quelle Zwei", timeout: 4),
            "Detail öffnet, Statuskarte wird übersprungen und Fokus steht auf dem Schalter (V-12)"
        )
        logFocus("F-1 Detail Eintritt: Schalter (Statuskarte nicht fokussierbar)")
        shot("02-detail-dark")

        // Abwärts durch „Adresse ändern“, Intervall, Synchronisieren, Reihenfolge, Löschen.
        remote.press(.down)
        XCTAssertTrue(waitForFocus(button(named: "Adresse ändern")), "Abwärts erreicht „Adresse ändern“")
        logFocus("F-1 Detail: Adresse ändern")

        remote.press(.down)
        XCTAssertTrue(waitForFocus(sixHours), "Abwärts erreicht Intervall 6h")
        logFocus("F-1 Detail: Intervall 6h")

        // Menü kehrt zurück auf dieselbe Karte (Quelle Zwei).
        remote.press(.menu)
        XCTAssertTrue(waitForFocus(q2, timeout: 6), "Menü kehrt zurück auf Quelle Zwei")
        logFocus("F-1 Rückkehr: Quelle Zwei")
    }

    // MARK: - F-3 „Nach unten“ bis zum Rand

    func testF3MoveDownToEdgeHandsFocusToMoveUp() {
        launch(mode: "open", appearance: "light")
        openTVProgrammePane()
        shot("03-pane-light")

        remote.press(.right)
        let playlistCard = card(startingWith: "Demo Playlist")
        XCTAssertTrue(waitForFocus(playlistCard))
        remote.press(.down)
        let q1 = card(startingWith: "Quelle Eins")
        XCTAssertTrue(waitForFocus(q1))
        remote.press(.select)

        let moveDown = button(named: "Nach unten")
        let moveUp = button(named: "Nach oben")
        XCTAssertTrue(moveDown.waitForExistence(timeout: 6))

        // Bis zu „Nach unten“ herunterfahren (Status übersprungen, Schalter + 5 Intervalle + Sync + Nach oben (disabled) → Nach unten).
        for _ in 0..<12 where !moveDown.hasFocus {
            remote.press(.down)
        }
        XCTAssertTrue(waitForFocus(moveDown), "Fokus steht auf „Nach unten“")
        logFocus("F-3 Vor Zug: Nach unten (Platz 1 von 3)")
        shot("04-detail-light")

        // 1. Zug: Platz 1 → 2 (Nach unten bleibt aktiv)
        remote.press(.select)
        XCTAssertTrue(staticText(caseInsensitive: "Platz 2 von 3").waitForExistence(timeout: 5), "Platz 2 von 3 erreicht")
        logFocus("F-3 Nach 1. Zug: Platz 2 von 3")

        // 2. Zug: Platz 2 → 3 (unterer Rand → Nach unten gesperrt, Fokus wechselt auf Nach oben!)
        remote.press(.select)
        XCTAssertTrue(staticText(caseInsensitive: "Platz 3 von 3").waitForExistence(timeout: 5), "Platz 3 von 3 erreicht")
        XCTAssertTrue(waitForFocus(moveUp, timeout: 5), "Am unteren Rand wandert der Fokus auf „Nach oben“ (V-08)")
        logFocus("F-3 Rand erreicht: Fokus auf Nach oben (Platz 3 von 3)")
    }

    // MARK: - F-4 Löschen → Nachbarkarte

    func testF4DeleteFocusesNeighbourCard() {
        launch(mode: "open", appearance: "dark")
        openTVProgrammePane()

        remote.press(.right)
        XCTAssertTrue(waitForFocus(card(startingWith: "Demo Playlist")))
        remote.press(.down)
        XCTAssertTrue(waitForFocus(card(startingWith: "Quelle Eins")))
        remote.press(.down)
        let q2 = card(startingWith: "Quelle Zwei")
        XCTAssertTrue(waitForFocus(q2))
        remote.press(.select)

        let deleteBtn = button(named: "Quelle löschen…")
        XCTAssertTrue(deleteBtn.waitForExistence(timeout: 6))
        for _ in 0..<15 where !deleteBtn.hasFocus {
            remote.press(.down)
        }
        XCTAssertTrue(waitForFocus(deleteBtn), "Fokus auf „Quelle löschen…“")
        logFocus("F-4 Detail: Quelle löschen…")
        remote.press(.select)

        // Alert: „Abbrechen“ ist vorfokussiert (V-09).
        let cancelBtn = app.alerts.buttons.matching(NSPredicate(format: "label == 'Abbrechen'")).firstMatch
        let confirmDeleteBtn = app.alerts.buttons.matching(NSPredicate(format: "label == 'Löschen'")).firstMatch
        XCTAssertTrue(cancelBtn.waitForExistence(timeout: 5), "Bestätigungs-Alert erscheint")
        XCTAssertTrue(waitForFocus(cancelBtn, timeout: 3), "„Abbrechen“ ist vorfokussiert (V-09)")
        logFocus("F-4 Alert: Abbrechen vorfokussiert")

        // Auf „Löschen“ wechseln (tvOS-Alert: je nach Layout rechts oder unten) und bestätigen.
        remote.press(.right)
        if !confirmDeleteBtn.hasFocus { remote.press(.down) }
        XCTAssertTrue(waitForFocus(confirmDeleteBtn, timeout: 3), "Fokus wechselt auf „Löschen“")
        remote.press(.select)

        // Detail schließt, Fokus landet auf der Nachbarkarte „Quelle Drei“ (V-09).
        let q3 = card(startingWith: "Quelle Drei")
        XCTAssertTrue(waitForFocus(q3, timeout: 6), "Nach dem Löschen von Quelle Zwei liegt der Fokus auf Quelle Drei")
        logFocus("F-4 Nach Löschen: Fokus auf Quelle Drei")
    }

    // MARK: - Live-Abruf im Detail (Start → Abbrechen → Ende) und abgewiesener Schalter

    func testDetailLiveSyncAndRejectedToggle() {
        launch(mode: "open", appearance: "dark", extraArguments: ["-UITestRejectToggle"])
        openTVProgrammePane()

        remote.press(.right)
        XCTAssertTrue(waitForFocus(card(startingWith: "Demo Playlist")))
        remote.press(.down)
        XCTAssertTrue(waitForFocus(card(startingWith: "Quelle Eins")))
        remote.press(.select)

        let sixHours = button(named: "Alle 6 Stunden")
        XCTAssertTrue(sixHours.waitForExistence(timeout: 6))

        // P3-1: Abgewiesener Schalter bleibt auf „Ein“ (kein optimistisches Kippen) und zeigt Meldung.
        remote.press(.select)
        let toggle = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == 'Quelle Eins' AND value == 'Ein'")).firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 4), "Nach Abweisung zeigt der Schalter weiter „Ein“")
        logFocus("P3-1 Abgewiesener Schalter bleibt auf Ein")

        // P2-1: „Jetzt synchronisieren“ im offenen Detail wechselt live auf „Abbrechen“ und zurück.
        let syncBtn = button(named: "Jetzt synchronisieren")
        for _ in 0..<10 where !syncBtn.hasFocus {
            remote.press(.down)
        }
        XCTAssertTrue(waitForFocus(syncBtn), "Fokus auf „Jetzt synchronisieren“")
        remote.press(.select)

        let cancelSyncBtn = button(named: "Abbrechen")
        XCTAssertTrue(cancelSyncBtn.waitForExistence(timeout: 5), "Statusstrom im Detail zeigt „Abbrechen“ (P2-1)")
        logFocus("P2-1 Detail-Abruf läuft: Knopf zeigt Abbrechen")

        remote.press(.select)
        XCTAssertTrue(syncBtn.waitForExistence(timeout: 5), "Nach Abbruch zeigt das Detail wieder „Jetzt synchronisieren“")
        logFocus("P2-1 Detail-Abruf abgebrochen: Knopf wieder Jetzt synchronisieren")
    }

    func testAddressScreenClosesWhenSourceIsAlreadyMissing() {
        launch(mode: "open", appearance: "dark", extraArguments: ["-UITestMissingTVEPGAddressSource"])
        let open = button(named: "Testquelle öffnen")
        XCTAssertTrue(waitForFocus(open, timeout: 8))
        remote.press(.select)
        let field = app.textFields["tv-epg-address-field"]
        let neverShowsField = expectation(for: NSPredicate(format: "exists == true"), evaluatedWith: field)
        neverShowsField.isInverted = true
        wait(for: [neverShowsField], timeout: 2)
        XCTAssertTrue(waitForFocus(open), "Ohne Quelle kehrt das Formular zum vorherigen Bildschirm zurück")
    }

    func testAddressScreenClosesWhenSourceDisappearsWhileEditing() {
        launch(mode: "open", appearance: "dark", extraArguments: ["-UITestDeleteTVEPGAddressSource"])
        let open = button(named: "Testquelle öffnen")
        XCTAssertTrue(waitForFocus(open, timeout: 8))
        remote.press(.select)
        let field = app.textFields["tv-epg-address-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let delete = button(named: "Fernlöschung auslösen")
        focusElement(delete, direction: .up, maxSteps: 4)
        remote.press(.select)
        XCTAssertTrue(waitForFocus(open), "Nach dem Löschen kehrt das Formular zurück")
        XCTAssertFalse(field.exists)
    }

    // MARK: - F-2 (PR 7c): „XMLTV-Adresse hinzufügen“ und „Adresse eingeben/ändern“ (E-01, E-02, E-05, N-5, AT-5, AT-8)

    func testF2AddSourceAndAddressScreen() {
        launch(mode: "open", appearance: "dark")
        openTVProgrammePane()

        // 1. Zur Karte „XMLTV-Adresse hinzufügen“ fahren und öffnen.
        remote.press(.right)
        let addCard = button(named: "XMLTV-Adresse hinzufügen")
        for _ in 0..<10 where !addCard.hasFocus {
            remote.press(.down)
        }
        XCTAssertTrue(waitForFocus(addCard), "Fokus auf „XMLTV-Adresse hinzufügen“")
        remote.press(.select)

        // Sichern ist bei leerem Feld gesperrt; Hinweis T-1 (AT-8) steht sichtbar.
        let saveBtn = button(named: "Sichern")
        XCTAssertTrue(saveBtn.waitForExistence(timeout: 5), "Hinzufügen-Seite offen")
        XCTAssertFalse(saveBtn.isEnabled, "Sichern ist bei leerer Adresse gesperrt")
        XCTAssertTrue(
            app.staticTexts["Die Adresse gilt nur für dieses Apple TV."].exists,
            "Hinweis T-1 (AT-8) ist sichtbar"
        )
        logFocus("F-2 Hinzufügen offen: Sichern gesperrt, T-1 sichtbar")
        shot("05-add-dark")

        // 2. Texteingabe + Abbruch ohne Sichern: Entwurf wird verworfen, beim Neuöffnen ist Sichern gesperrt (E-02, E-06).
        let addressField = app.textFields["tv-epg-address-field"]
        XCTAssertTrue(addressField.waitForExistence(timeout: 5), "XMLTV-Adresse-Feld vorhanden")
        focusElement(addressField, direction: .down, maxSteps: 6)
        enterTextAndCommit(on: addressField, text: "https://epg.example.test/abgebrochen.xml")
        XCTAssertTrue(waitForEnabled(saveBtn, timeout: 5), "Gültige Adresse aktiviert „Sichern“")
        remote.press(.menu)
        XCTAssertTrue(addCard.waitForExistence(timeout: 5), "Nach Abbruch wieder im TV-Programm-Pane")
        XCTAssertFalse(card(startingWith: "Eigene Quelle 4").exists, "Abbruch legt keine Quelle an")
        focusElement(addCard, direction: .down, maxSteps: 10)
        remote.press(.select)
        XCTAssertTrue(saveBtn.waitForExistence(timeout: 5))
        XCTAssertFalse(saveBtn.isEnabled, "Nach Abbruch startet das Formular wieder leer (E-06)")
        logFocus("F-2 Abbruch verworfen: keine Quelle angelegt, Formular wieder leer")

        // 3. Gültige Adresse eingeben, übernehmen und sichern → Fokus auf „Eigene Quelle 4“ (AT-5).
        focusElement(addressField, direction: .down, maxSteps: 6)
        enterTextAndCommit(on: addressField, text: "https://epg.example.test/neu.xml")
        XCTAssertTrue(waitForEnabled(saveBtn, timeout: 5), "Gültige Adresse aktiviert „Sichern“")
        focusElement(saveBtn, direction: .down, maxSteps: 6)
        remote.press(.select)

        let newCard = card(startingWith: "Eigene Quelle 4")
        XCTAssertTrue(newCard.waitForExistence(timeout: 6), "Neue Karte „Eigene Quelle 4“ erscheint")
        XCTAssertTrue(waitForFocus(newCard, timeout: 6), "Fokus landet auf neuer Karte (AT-5)")
        logFocus("F-2 Gesichert: Fokus auf Eigene Quelle 4")

        // Sofortiger Wechsel nach links in die Rail darf nicht zurück ins Pane gezogen werden.
        let tvProgrammeRail = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'TV-Programm'")).firstMatch
        remote.press(.left)
        XCTAssertTrue(waitForFocus(tvProgrammeRail, timeout: 4), "Fokus wechselt nach links in die Rail")
        RunLoop.current.run(until: Date().addingTimeInterval(1.0))
        XCTAssertTrue(tvProgrammeRail.hasFocus, "Verzögerter Fokusauftrag zieht Fokus nicht aus der Rail zurück")
        logFocus("F-2 Wechsel in die Rail bleibt stabil")
        remote.press(.right)

        // Wechsel auf Nachbarkarte im Pane bleibt ebenfalls stabil.
        let neighbourQ3 = card(startingWith: "Quelle Drei")
        focusElement(neighbourQ3, direction: .down, maxSteps: 8)
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        XCTAssertTrue(neighbourQ3.hasFocus, "Fokus auf Nachbarkarte Quelle Drei bleibt stabil")
        logFocus("F-2 Nutzerbewegung auf Quelle Drei bleibt stabil")

        // 4. „Adresse ändern“ auf Quelle Eins (mit gespeicherter Adresse): Feld startet leer (N-5).
        let q1 = card(startingWith: "Quelle Eins")
        focusElement(q1, direction: .up, maxSteps: 10)
        remote.press(.select)

        let changeAddressBtn = button(named: "Adresse ändern")
        XCTAssertTrue(changeAddressBtn.waitForExistence(timeout: 6), "Quelle Eins bietet „Adresse ändern“")
        XCTAssertFalse(
            button(named: "Vom iPhone übertragen").exists,
            "Quelle Eins (Adresse lokal vorhanden) zeigt keinen „Vom iPhone übertragen“-Knopf (§6.3)"
        )
        focusElement(changeAddressBtn, direction: .down, maxSteps: 6)
        remote.press(.select)

        let changeSaveBtn = button(named: "Sichern")
        XCTAssertTrue(changeSaveBtn.waitForExistence(timeout: 5))
        XCTAssertFalse(changeSaveBtn.isEnabled, "„Adresse ändern“ startet trotz gespeicherter Adresse leer (N-5)")
        XCTAssertTrue(
            app.staticTexts["Die gespeicherte Adresse wird nicht angezeigt."].exists,
            "Adressseite zeigt N-5-Hinweis"
        )
        logFocus("F-2 Quelle Eins Adresse ändern: leer trotz gespeicherter Adresse (N-5)")
        remote.press(.menu)
        XCTAssertTrue(changeAddressBtn.waitForExistence(timeout: 5))
        remote.press(.menu)

        // 5. „Adresse eingeben“ auf Quelle Drei (fehlende Adresse, E-05) → Sichern beseitigt „Adresse fehlt“.
        let q3 = card(startingWith: "Quelle Drei")
        XCTAssertTrue(q3.waitForExistence(timeout: 5))
        focusElement(q3, direction: .down, maxSteps: 8)
        remote.press(.select)

        let enterAddressBtn = button(named: "Adresse eingeben")
        XCTAssertTrue(enterAddressBtn.waitForExistence(timeout: 6), "Detail bietet „Adresse eingeben“ (E-05)")
        focusElement(enterAddressBtn, direction: .down, maxSteps: 6)
        remote.press(.select)

        XCTAssertTrue(
            app.staticTexts["Die gespeicherte Adresse wird nicht angezeigt."].waitForExistence(timeout: 5),
            "Adressseite zeigt N-5-Hinweis"
        )
        XCTAssertTrue(
            app.staticTexts["Die Adresse gilt nur für dieses Apple TV."].exists,
            "Adressseite zeigt T-1 (AT-8)"
        )
        let addressSaveBtn = button(named: "Sichern")
        XCTAssertTrue(addressSaveBtn.exists && !addressSaveBtn.isEnabled, "Adressfeld startet leer, Sichern gesperrt (N-5)")
        logFocus("F-2 Adresse eingeben offen: leer, N-5 und T-1 sichtbar")
        shot("06-address-dark")

        let q3AddressField = app.textFields["tv-epg-address-field"]
        focusElement(q3AddressField, direction: .up, maxSteps: 6)
        enterTextAndCommit(on: q3AddressField, text: "https://epg.example.test/q3.xml")
        XCTAssertTrue(waitForEnabled(addressSaveBtn, timeout: 5), "Gültige Adresse aktiviert „Sichern“")
        focusElement(addressSaveBtn, direction: .down, maxSteps: 6)
        remote.press(.select)

        let updatedChangeBtn = button(named: "Adresse ändern")
        XCTAssertTrue(
            updatedChangeBtn.waitForExistence(timeout: 6),
            "Nach Sichern auf Quelle Drei wechselt der Knopf auf „Adresse ändern“ (Adresse vorhanden)"
        )
        XCTAssertFalse(
            app.staticTexts["Adresse fehlt auf diesem Gerät"].exists,
            "Hinweis „Adresse fehlt auf diesem Gerät“ ist verschwunden"
        )
        XCTAssertFalse(
            button(named: "Vom iPhone übertragen").exists,
            "Nach Sichern verschwindet „Vom iPhone übertragen“ (§6.3)"
        )
        logFocus("F-2 Quelle Drei gesichert: Adresse vorhanden, Knopf zeigt Adresse ändern")
    }
}

extension EPGSourcesFocusUITests {
    // MARK: - PR 8 (§6.3): „Vom iPhone übertragen“ nur bei fehlender Adresse

    func testPR8TransferFromIPhoneButtonAndScreen() {
        launch(mode: "open", appearance: "dark")
        openTVProgrammePane()

        remote.press(.right)
        let q3 = card(startingWith: "Quelle Drei")
        focusElement(q3, direction: .down, maxSteps: 8)
        remote.press(.select)

        let transferBtn = button(named: "Vom iPhone übertragen")
        XCTAssertTrue(transferBtn.waitForExistence(timeout: 6), "Quelle Drei (Adresse fehlt) bietet „Vom iPhone übertragen“ (§6.3)")
        focusElement(transferBtn, direction: .down, maxSteps: 6)
        shot("07-detail-transfer-dark")
        remote.press(.select)

        let retryQRBtn = button(named: "Neu anzeigen")
        XCTAssertTrue(retryQRBtn.waitForExistence(timeout: 6), "Kopplungs-Empfangsseite öffnet mit QR-Sitzung")
        shot("08-transfer-qr-dark")
        logFocus("PR 8 Kopplung: Vom iPhone übertragen offen für Quelle Drei")

        remote.press(.menu)
        XCTAssertTrue(transferBtn.waitForExistence(timeout: 6), "Menü kehrt zurück ins Detail von Quelle Drei")
    }
}

extension EPGSourcesFocusUITests {
    // MARK: - E8a: Knopfbreite im Entwurfsempfang (N7)

    /// Auf dem Entwurfsempfang („Vom iPhone übertragen“) sind „Code neu anzeigen“ und „Abbrechen“ **gleich breit**
    /// (±1 pt) und mindestens 340 pt breit (`DialogButtonLayout`). Weg: Rail „Quellen“ → „Quelle hinzufügen“ →
    /// Karte „Vom iPhone übertragen“. „Abbrechen“ trägt den Vorfokus (B-569, N10).
    func testE8aDraftReceiveButtonsAreEquallyWide() {
        launch(mode: "open", appearance: "light")
        let sourcesRail = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Quellen'")).firstMatch
        XCTAssertTrue(sourcesRail.waitForExistence(timeout: 8))
        if !sourcesRail.hasFocus { remote.press(.down) }
        XCTAssertTrue(waitForFocus(sourcesRail, timeout: 5), "Fokus auf Rail-Eintrag „Quellen“")
        remote.press(.select)
        remote.press(.right)
        let add = app.buttons.matching(NSPredicate(format: "label == 'Quelle hinzufügen'")).firstMatch
        focusElement(add, direction: .down, maxSteps: 12)
        remote.press(.select)

        let phoneCard = app.buttons.matching(NSPredicate(format: "label == 'Vom iPhone übertragen'")).firstMatch
        XCTAssertTrue(phoneCard.waitForExistence(timeout: 8), "Typwahl zeigt die Karte „Vom iPhone übertragen“")
        for _ in 0..<4 where !phoneCard.hasFocus { remote.press(.right) }
        XCTAssertTrue(waitForFocus(phoneCard), "Fokus auf „Vom iPhone übertragen“")
        remote.press(.select)

        let reload = button(named: "Code neu anzeigen")
        let cancel = button(named: "Abbrechen")
        XCTAssertTrue(reload.waitForExistence(timeout: 8), "Entwurfsempfang zeigt „Code neu anzeigen“")
        XCTAssertTrue(cancel.exists)
        XCTAssertTrue(waitForFocus(cancel), "„Abbrechen“ ist vorfokussiert")
        XCTAssertEqual(reload.frame.width, cancel.frame.width, accuracy: 1, "beide Knöpfe gleich breit")
        XCTAssertGreaterThanOrEqual(cancel.frame.width, 339, "mindestens 340 pt")
        logFocus("E8a Entwurfsempfang: Breiten \(reload.frame.width) / \(cancel.frame.width)")
        remote.press(.menu)
    }
}

private extension EPGSourcesFocusUITests {
    // MARK: - Hilfen

    func launch(mode: String, appearance: String, extraArguments: [String] = []) {
        app.launchArguments = [
            "-AppleLanguages", "(de)",
            "-AppleLocale", "de_DE",
            "-UITestTVEPGSources", mode,
            "-UITestAppearance", appearance
        ] + extraArguments
        app.launch()
    }

    func openTVProgrammePane() {
        let sourcesRail = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Quellen'")).firstMatch
        XCTAssertTrue(sourcesRail.waitForExistence(timeout: 8))
        let tvProgramme = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'TV-Programm'")).firstMatch
        XCTAssertTrue(tvProgramme.waitForExistence(timeout: 5), "„TV-Programm“ steht in der Rail")
        if !tvProgramme.hasFocus {
            remote.press(.down)
        }
        XCTAssertTrue(waitForFocus(tvProgramme, timeout: 5), "Fokus auf Rail-Eintrag „TV-Programm“")
        remote.press(.select)
        logFocus("Rail: TV-Programm gewählt")
    }

    func card(startingWith prefix: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }

    func button(named label: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    func staticText(caseInsensitive label: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", label)).firstMatch
    }

    func waitForAnyFocused(label: String, timeout: TimeInterval = 4) -> Bool {
        let query = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label))
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if query.allElementsBoundByIndex.contains(where: { $0.exists && $0.hasFocus }) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return query.allElementsBoundByIndex.contains(where: { $0.exists && $0.hasFocus })
    }

    func waitForFocus(_ element: XCUIElement, timeout: TimeInterval = 4) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists && element.hasFocus { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return element.exists && element.hasFocus
    }

    func focusElement(_ element: XCUIElement, direction: XCUIRemote.Button, maxSteps: Int) {
        for _ in 0..<maxSteps where !element.hasFocus {
            remote.press(direction)
        }
        XCTAssertTrue(waitForFocus(element), "Fokus auf \(element.label)")
    }

    func enterTextAndCommit(on field: XCUIElement, text: String) {
        remote.press(.select)
        field.typeText(text + "\n")
        remote.press(.menu)
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
    }

    func waitForEnabled(_ element: XCUIElement, timeout: TimeInterval = 4) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists && element.isEnabled { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return element.exists && element.isEnabled
    }

    func logFocus(_ step: String) {
        print("FOKUS: \(step)")
    }

    func shot(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["EPG_SHOT_DIR"], !dir.isEmpty else { return }
        let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name).png")
        try? FileManager.default.createDirectory(at: URL(fileURLWithPath: dir), withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: url)
    }
}

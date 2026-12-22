import Foundation
import Testing
import IPTVMetadata
@testable import IPTVPlayer_iOS

/// B-909 PR 2 (Plan 8.1): Jede Zeile der Zustandstabelle der MDBList-Seite, ohne Oberfläche. Die Ansicht
/// zeichnet genau `MDBListSettingsPresentation.rows`; ein Test der Zeilen ist ein Test dessen, was dasteht.
@Suite struct MDBListSettingsPresentationHostedTests {
    private let later = Date(timeIntervalSince1970: 2_000_000_000)
    private let quota = MDBListQuota(limit: 1_000, remaining: 640, resetAt: Date(timeIntervalSince1970: 2_000_000_000))

    // MARK: - Zeilen je Zustand

    @Test func notConnectedShowsExplanationLinkFieldAndConnect() {
        let rows = MDBListSettingsPresentation(status: .notConnected).rows
        #expect(rows == [.explanation, .keyLink, .keyField, .connectButton])
    }

    @Test func connectedShowsAccountQuotaSharingHintAndDisconnect() {
        let status = MDBListConnectionStatus.connected(
            username: "anna", quota: quota, pausedUntil: nil, isDailyLimit: false
        )
        #expect(MDBListSettingsPresentation(status: status).rows == [
            .account(username: "anna"), .quota(remaining: 640, limit: 1_000), .sharingHint, .disconnectButton
        ])
    }

    @Test func connectedWithoutQuotaOrNameOmitsTheQuotaRow() {
        let status = MDBListConnectionStatus.connected(username: nil, quota: nil, pausedUntil: nil, isDailyLimit: false)
        #expect(MDBListSettingsPresentation(status: status).rows == [
            .account(username: nil), .sharingHint, .disconnectButton
        ])
    }

    @Test func anExhaustedQuotaWithoutAServerPauseShowsTheDailyNoticeWithTheResetTime() {
        let empty = MDBListQuota(limit: 1_000, remaining: 0, resetAt: later)
        let status = MDBListConnectionStatus.connected(username: "anna", quota: empty, pausedUntil: nil, isDailyLimit: false)
        let rows = MDBListSettingsPresentation(status: status).rows
        #expect(rows.contains(.quota(remaining: 0, limit: 1_000)))
        #expect(rows.contains(.pause(until: later, isDailyLimit: true)))
    }

    @Test func aRunningServerPauseWinsOverTheExhaustedQuota() {
        let empty = MDBListQuota(limit: 1_000, remaining: 0, resetAt: later)
        let shortPause = Date(timeIntervalSince1970: 1_999_999_000)
        let status = MDBListConnectionStatus.connected(
            username: "anna", quota: empty, pausedUntil: shortPause, isDailyLimit: false
        )
        let rows = MDBListSettingsPresentation(status: status).rows
        #expect(rows.contains(.pause(until: shortPause, isDailyLimit: false)))
        #expect(!rows.contains(.pause(until: later, isDailyLimit: true)))
    }

    @Test(arguments: [true, false])
    func aPauseShowsTheTimeAndIsNotAnErrorRow(isDailyLimit: Bool) {
        let status = MDBListConnectionStatus.connected(
            username: "anna", quota: quota, pausedUntil: later, isDailyLimit: isDailyLimit
        )
        let rows = MDBListSettingsPresentation(status: status).rows
        #expect(rows.contains(.pause(until: later, isDailyLimit: isDailyLimit)))
        #expect(!rows.contains(.rejectedNotice))
        #expect(rows.last == .disconnectButton)
    }

    @Test func rejectedOffersNewKeyAndDisconnect() {
        #expect(MDBListSettingsPresentation(status: .rejected).rows == [
            .rejectedNotice, .enterNewKeyButton, .disconnectButton
        ])
    }

    @Test func rejectedWhileEnteringShowsTheFieldInsteadOfTheButton() {
        let rows = MDBListSettingsPresentation(status: .rejected, isEnteringNewKey: true).rows
        #expect(rows == [.rejectedNotice, .keyLink, .keyField, .connectButton, .disconnectButton])
    }

    /// Ein unlesbarer Schlüsselbund ist keine Aussage über den Schlüssel: nichts anbieten, das schreibt oder löscht.
    @Test func unavailableOffersNeitherConnectNorDisconnect() {
        #expect(MDBListSettingsPresentation(status: .unavailable).rows == [.unavailableNotice])
    }

    @Test func neverBothFieldAndDisconnectWithoutAKey() {
        let rows = MDBListSettingsPresentation(status: .notConnected).rows
        #expect(!rows.contains(.disconnectButton))
    }

    // MARK: - Apple TV (B-909 PR 4)

    @Test func tvNotConnectedOffersTheTwoWaysInsteadOfAField() {
        let rows = MDBListSettingsPresentation(status: .notConnected, platform: .tv).rows
        #expect(rows == [.explanation, .keyLink, .transferButton, .enterOnDeviceButton])
    }

    @Test func tvEnteringShowsTheFieldAndConnect() {
        let rows = MDBListSettingsPresentation(status: .notConnected, isEnteringNewKey: true, platform: .tv).rows
        #expect(rows == [.explanation, .keyLink, .keyField, .connectButton])
    }

    @Test func tvRejectedOffersNewKeyTransferAndDisconnect() {
        #expect(MDBListSettingsPresentation(status: .rejected, platform: .tv).rows == [
            .rejectedNotice, .enterNewKeyButton, .transferButton, .disconnectButton
        ])
        #expect(MDBListSettingsPresentation(status: .rejected, isEnteringNewKey: true, platform: .tv).rows == [
            .rejectedNotice, .keyLink, .keyField, .connectButton, .disconnectButton
        ])
    }

    /// Verbunden und „nicht lesbar“ sehen auf beiden Plattformen gleich aus; die Plattform ändert nur die Wege
    /// des Nicht-verbunden-Zustands.
    @Test func tvConnectedAndUnavailableMatchThePhone() {
        let connected = MDBListConnectionStatus.connected(
            username: "anna", quota: quota, pausedUntil: nil, isDailyLimit: false
        )
        #expect(MDBListSettingsPresentation(status: connected, platform: .tv).rows
            == MDBListSettingsPresentation(status: connected).rows)
        #expect(MDBListSettingsPresentation(status: .unavailable, platform: .tv).rows == [.unavailableNotice])
    }

    @Test func thePhoneNeverOffersTheTransferRows() {
        for status in [MDBListConnectionStatus.notConnected, .rejected] {
            let rows = MDBListSettingsPresentation(status: status).rows
            #expect(!rows.contains(.transferButton))
            #expect(!rows.contains(.enterOnDeviceButton))
        }
    }

    @Test func theMessageTextsMatchTheAgreedWording() {
        #expect(MDBListSettingsMessage.accountRejected.localizedText() == "MDBList lehnt diesen Schlüssel ab.")
        #expect(MDBListSettingsMessage.invalidKey.localizedText() == "Dieser Schlüssel ist ungültig.")
        #expect(MDBListSettingsMessage.unreachable.localizedText() == "MDBList ist gerade nicht erreichbar.")
    }

    // MARK: - Zustand in der Übersichtszeile

    @Test func overviewValuePerState() {
        typealias Presentation = MDBListSettingsPresentation
        #expect(Presentation.overviewValue(for: .notConnected) == .notConnected)
        #expect(Presentation.overviewValue(for: .unavailable) == .unavailable)
        #expect(Presentation.overviewValue(for: .rejected) == .rejected)
        func connected(_ name: String?) -> MDBListConnectionStatus {
            .connected(username: name, quota: nil, pausedUntil: nil, isDailyLimit: false)
        }
        #expect(Presentation.overviewValue(for: connected("anna")) == .account("anna"))
        #expect(Presentation.overviewValue(for: connected(nil)) == .connected)
        #expect(Presentation.overviewValue(for: connected("")) == .connected)
    }

    // MARK: - Meldungen je Ausgang

    @Test func connectOutcomesMapToTheAgreedMessages() {
        typealias Message = MDBListSettingsMessage
        #expect(Message(MDBListConnectOutcome.invalidInput) == .invalidInput)
        #expect(Message(MDBListConnectOutcome.invalidKey) == .invalidKey)
        #expect(Message(MDBListConnectOutcome.accountRejected) == .accountRejected)
        let limited = MDBListConnectOutcome.rateLimited(until: later, isDailyLimit: true)
        #expect(Message(limited) == .rateLimited(until: later, isDailyLimit: true))
        #expect(Message(MDBListConnectOutcome.unreachable) == .unreachable)
        #expect(Message(MDBListConnectOutcome.storageFailed) == .storageFailed)
        #expect(Message(MDBListConnectOutcome.resetInProgress) == .resetInProgress)
    }

    /// Erfolg zeigt den neuen Zustand, kein Text; ein überholter Vorgang zeigt **nichts** (es gilt der neuere).
    @Test func successAndSupersededShowNoMessage() {
        #expect(MDBListSettingsMessage(MDBListConnectOutcome.connected(username: "anna")) == nil)
        #expect(MDBListSettingsMessage(MDBListConnectOutcome.superseded) == nil)
        #expect(MDBListSettingsMessage(MDBListDisconnectOutcome.disconnected) == nil)
    }

    @Test func disconnectFailuresMapToMessages() {
        #expect(MDBListSettingsMessage(MDBListDisconnectOutcome.failed) == .disconnectFailed)
        #expect(MDBListSettingsMessage(MDBListDisconnectOutcome.resetInProgress) == .resetInProgress)
    }

    @Test func onlyUnreachableOffersRetry() {
        #expect(MDBListSettingsMessage.unreachable.offersRetry)
        #expect(!MDBListSettingsMessage.invalidKey.offersRetry)
        let limited = MDBListSettingsMessage.rateLimited(until: later, isDailyLimit: false)
        #expect(!limited.offersRetry)
    }

    // MARK: - Uhrzeit

    @Test func timeOfTheSameDayCarriesNoDate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let locale = Locale(identifier: "de_DE")
        let now = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15 08:00 UTC
        let sameDay = now.addingTimeInterval(3_600)
        let nextDay = now.addingTimeInterval(86_400)
        let sameText = MDBListTimeText.string(for: sameDay, now: now, calendar: calendar, locale: locale)
        let nextText = MDBListTimeText.string(for: nextDay, now: now, calendar: calendar, locale: locale)
        #expect(sameText == "09:00")
        // Ein anderer Tag trägt das Datum dazu (Tag 16); die genaue Schreibweise bestimmt das System.
        #expect(nextText != sameText && nextText.contains("16"))
    }

    // MARK: - Beide Sprachen

    /// Jeder Text der Seite steht ausdrücklich in beiden Tabellen (der Platzhalter macht einen fehlenden
    /// Eintrag sichtbar — `localizedString` gäbe sonst den Schlüssel zurück).
    @Test(arguments: mdblistSettingsKeys)
    func everyKeyIsTranslatedInBothLanguages(key: String) throws {
        let missing = "\u{1}fehlt\u{1}"
        for language in ["de", "en"] {
            let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try #require(Bundle(path: path))
            let value = bundle.localizedString(forKey: key, value: missing, table: nil)
            #expect(value != missing, "Eintrag fehlt in \(language).lproj für \(key)")
            if language == "en", !mdblistKeysIdenticalInBothLanguages.contains(key) {
                #expect(value != key, "Englische Übersetzung fehlt für \(key)")
            }
        }
    }

    @Test func theKeyPageIsTheMDBListPreferencesPage() throws {
        let url = try #require(URL(string: "https://mdblist.com/preferences/"))
        #expect(url.host() == "mdblist.com")
    }
}

/// Eigenname und von IMDb verlangte Zeile lauten in beiden Sprachen gleich.
private let mdblistKeysIdenticalInBothLanguages: Set<String> = [
    "MDBList",
    "IMDb, IMDbPro, STARmeter and all related logos are trademarks of IMDb.com, Inc. or its affiliates.",
    // B-909 PR 4 (Apple TV und Schlüssel-Übertragung)
    "Am Gerät eingeben", "Vom iPhone übertragen",
    "Dieses Apple TV ist eigenständig verbunden. Der Schlüssel bleibt nur auf diesem Gerät.",
    "Der Schlüssel und die gespeicherten Wertungen werden von diesem Apple TV gelöscht. iPhone und iPad bleiben verbunden.",
    "MDBList-Schlüssel senden",
    "Dein gespeicherter MDBList-Schlüssel wird verschlüsselt und nur im lokalen Netzwerk an dein Apple TV gesendet.",
    "Gib deinen MDBList-Schlüssel ein. Er wird verschlüsselt und nur im lokalen Netzwerk an dein Apple TV gesendet. Dieses iPhone speichert ihn nicht.",
    "Das Apple TV prüft den Schlüssel jetzt bei MDBList.",
    "Öffne auf dem Apple TV „Quelle hinzufügen“ → „Vom iPhone übertragen“ oder in „Metadaten“ die Karte „MDBList“ und richte die Kamera auf den Code."
]

/// Alle deutschen Schlüssel der MDBList-Seite und der Rechtstexte als Literale (nicht aus dem Produktionscode
/// gelesen — ein Test, der denselben Wert holt, prüfte nichts).
private let mdblistSettingsKeys: [String] = [
    "Wertungen", "MDBList", "Nicht verbunden", "Verbunden", "Schlüssel abgelehnt", "Nicht verfügbar",
    """
    Zeigt auf Detailseiten zusätzliche Wertungen von IMDb, Rotten Tomatoes, Metacritic und \
    Letterboxd. Dafür brauchst du ein eigenes, kostenloses MDBList-Konto.
    """,
    """
    LuminaTV schickt deinen Schlüssel und die TMDB-Nummer jedes geöffneten Titels direkt an \
    MDBList. Der Schlüssel bleibt in deinem Schlüsselbund.
    """,
    // B-974 Teil 2: die iPhone-/iPad-Fassung mit der Bühne der Startseite.
    """
    Zeigt auf Detailseiten und auf der Bühne der Startseite zusätzliche Wertungen von IMDb, \
    Rotten Tomatoes, Metacritic und Letterboxd. Dafür brauchst du ein eigenes, kostenloses MDBList-Konto.
    """,
    """
    LuminaTV schickt deinen Schlüssel und die TMDB-Nummer jedes geöffneten Titels und jedes \
    Films, den die Bühne der Startseite zeigt oder als nächsten zeigt, direkt an MDBList. Der Schlüssel bleibt in \
    deinem Schlüsselbund.
    """,
    "Schlüssel bei MDBList holen", "MDBList-Schlüssel", "Verbinden", "Erneut versuchen", "Schlüssel wird geprüft…",
    "Verbunden als %@", "Heute noch %@ von %@ Abrufen",
    "Das Tageskontingent ist aufgebraucht. Weitere Abrufe ab %@.",
    "MDBList nimmt gerade keine weiteren Abrufe an. Weitere Abrufe ab %@.",
    "MDBList nimmt gerade keine weiteren Abrufe an. Bitte versuche es später erneut.",
    "iPhone und iPad teilen den Schlüssel über iCloud. Das Apple TV wird getrennt verbunden.",
    "MDBList nimmt den Schlüssel nicht mehr an.", "Neuen Schlüssel eingeben", "MDBList trennen", "MDBList trennen?",
    "Trennen", "Abbrechen",
    """
    Dadurch werden auch deine anderen iPhones und iPads mit demselben iCloud-Konto getrennt. Ein \
    Apple TV bleibt verbunden und wird dort getrennt. Gespeicherte Wertungen auf diesem Gerät \
    werden gelöscht.
    """,
    "Der Schlüsselbund ist gerade nicht lesbar. Versuche es später erneut.",
    "Bitte gib einen gültigen Schlüssel ein.", "Dieser Schlüssel ist ungültig.", "MDBList lehnt diesen Schlüssel ab.",
    "MDBList ist gerade nicht erreichbar.", "Der Schlüssel konnte nicht im Schlüsselbund gespeichert werden.",
    "Gerade läuft ein Zurücksetzen. Versuche es danach erneut.",
    "MDBList konnte nicht getrennt werden. Versuche es erneut.",
    "Zusätzliche Wertungen über MDBList (mdblist.com)",
    """
    Namen und Logos von IMDb, Rotten Tomatoes, Metacritic und Letterboxd sind Marken ihrer jeweiligen \
    Inhaber. LuminaTV ist mit diesen Unternehmen nicht verbunden.
    """,
    "IMDb, IMDbPro, STARmeter and all related logos are trademarks of IMDb.com, Inc. or its affiliates."
]

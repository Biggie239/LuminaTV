import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-906 PR D: Die App-Seite der Seite „Inhalt“ (Plan 5.1/5.2/5.4/6) — Einstiege, Zugangsregeln, Zeilentexte,
/// Anbindung an den Paketspeicher und Sperrlogik. Ohne eine View zu hosten: Die Regeln sind reine Werte; der
/// Speicher läuft mit den Produktivformen von Leser und Schreiber auf einem Speicher im Arbeitsspeicher.
@Suite @MainActor struct ContentOverviewHostedTests {
    private static let german = Locale(identifier: "de_DE")
    private static let english = Locale(identifier: "en_US")

    private func bundle(_ language: String) throws -> Bundle {
        let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
        return try #require(Bundle(path: path))
    }

    // MARK: - Einstiege (Plan 5.1)

    @Test func theContentTileSitsBeforeParentalControlAndWithoutIt() {
        // B-908 P7-1 (E34 a): „Inhalt“ ist keine eigene Zeile der Übersicht mehr, sondern eine Zeile der Mediathek.
        #expect(SettingsPage.pages(in: .content, parentalControlOffered: true).suffix(2) == [.storage, .parentalControl])
        #expect(SettingsPage.pages(in: .content, parentalControlOffered: false).last == .storage)
    }

    @Test func theContentPageHasNoGateOfItsOwn() {
        // Die Seite verlangt kein Tor: Die Schlösser fragen die PIN selbst. Ein Tor würde die Liste vor der PIN verbergen.
        #expect(SettingsPage.library.gatedArea == nil)
    }

    @Test func eachEntryPreselectsItsSection() throws {
        let defaults = try #require(UserDefaults(suiteName: "ContentOverviewHostedTests.entry"))
        defer { defaults.removePersistentDomain(forName: "ContentOverviewHostedTests.entry") }
        for kind in ChannelKind.allCases {
            #expect(ContentOverviewEntry.tabHeader(kind).initialKind(defaults: defaults) == kind)
        }
        #expect(ContentOverviewEntry.settingsTile.initialKind(defaults: defaults) == .live)
        #expect(ContentOverviewEntry.parentalControl.initialKind(defaults: defaults) == .live)
    }

    @Test func settingsAndParentalControlOpenWithTheFirstSectionVisibleOnThisDevice() throws {
        let defaults = try #require(UserDefaults(suiteName: "ContentOverviewHostedTests.hidden"))
        defer { defaults.removePersistentDomain(forName: "ContentOverviewHostedTests.hidden") }
        #expect(ContentSectionVisibility.setVisible(false, for: .liveTV, defaults: defaults))
        #expect(ContentOverviewEntry.settingsTile.initialKind(defaults: defaults) == .vod)
        #expect(ContentOverviewKind.isSectionHidden(.live, defaults: defaults))
        #expect(!ContentOverviewKind.isSectionHidden(.vod, defaults: defaults))
        // Der Kopfknopf eines Tabs bleibt bei seinem Bereich, auch wenn dieser ausgeblendet ist.
        #expect(ContentOverviewEntry.tabHeader(.live).initialKind(defaults: defaults) == .live)
    }

    @Test func sectionsAreOrderedLikeTheTabs() {
        #expect(ContentOverviewKind.order == [.live, .vod, .series])
    }

    // MARK: - Zugang und Schloss-Tipp (Plan 5.2/5.4)

    @Test func accessFollowsTheSessionAndTheListHealth() {
        func access(
            offered: Bool = true, loaded: Bool = true, _ session: ParentalSession, _ health: ParentalLockListHealth = .ok
        ) -> ContentOverviewAccess {
            ContentOverviewAccess.resolve(isOffered: offered, isLoaded: loaded, session: session, listHealth: health)
        }
        #expect(access(offered: false, .locked) == .content(.notOffered))
        #expect(access(loaded: false, .locked) == .loading)
        #expect(access(.unavailable) == .unavailable)
        #expect(access(.noPIN) == .content(.noPIN))
        #expect(access(.locked) == .content(.pinRequired))
        #expect(access(.locked, .unreadable) == .lockedUnreadable)
        #expect(access(.locked, .unknownVersion) == .lockedUnreadable)
        #expect(access(.unlocked) == .content(.open))
        #expect(access(.unlocked, .unreadable) == .content(.openListUnreadable))
    }

    @Test func onlyReadableStatesList() {
        #expect(!ContentOverviewAccess.loading.allowsListing)
        #expect(!ContentOverviewAccess.unavailable.allowsListing)
        #expect(!ContentOverviewAccess.lockedUnreadable.allowsListing)
        #expect(ContentOverviewAccess.content(.pinRequired).allowsListing)
    }

    @Test func theSessionRowStandsWheneverAPINExists() {
        #expect(ContentOverviewAccess.content(.pinRequired).showsSessionRow)
        #expect(ContentOverviewAccess.content(.open).showsSessionRow)
        #expect(ContentOverviewAccess.lockedUnreadable.showsSessionRow)
        #expect(!ContentOverviewAccess.content(.noPIN).showsSessionRow)
        #expect(!ContentOverviewAccess.content(.notOffered).showsSessionRow)
        #expect(!ContentOverviewAccess.unavailable.showsSessionRow)
    }

    @Test func aLockTapDependsOnTheSessionNotOnTheRow() {
        typealias Tap = ContentOverviewLockTap
        #expect(Tap.resolve(mode: .notOffered, isLockClosed: false) == .none)
        #expect(Tap.resolve(mode: .noPIN, isLockClosed: false) == .setUpPIN)
        #expect(Tap.resolve(mode: .pinRequired, isLockClosed: false) == .presentPIN(.unlock))
        #expect(Tap.resolve(mode: .pinRequired, isLockClosed: true) == .presentPIN(.unlock))
        #expect(Tap.resolve(mode: .open, isLockClosed: false) == .close)
        #expect(Tap.resolve(mode: .open, isLockClosed: true) == .open)
        #expect(Tap.resolve(mode: .openListUnreadable, isLockClosed: false) == .none)
    }

    // MARK: - Zeilentexte (Plan 5.2)

    private func row(
        hidden: Bool = false, lock: ContentOverviewRow.LockState = .none, count: Int = 212, recognized: Bool = false
    ) -> ContentOverviewRow {
        ContentOverviewRow(
            key: HiddenGroupKey(sourceID: UUID(), kind: .vod, groupTitle: "Kino"), channelCount: count,
            isHidden: hidden, lockState: lock, isRecognized: recognized
        )
    }

    @Test func stateIsWrittenInWordsInTheSubtitle() throws {
        let de = try bundle("de")
        let en = try bundle("en")
        func subtitle(_ row: ContentOverviewRow, _ b: Bundle, _ l: Locale) -> String {
            ContentOverviewRowText.subtitle(for: row, kind: .vod, bundle: b, locale: l)
        }
        #expect(subtitle(row(), de, Self.german) == "212 Filme")
        #expect(subtitle(row(count: 1), de, Self.german) == "1 Film")
        #expect(subtitle(row(hidden: true), de, Self.german) == "212 Filme · Ausgeblendet")
        #expect(subtitle(row(lock: .locked), de, Self.german) == "212 Filme · Gesperrt")
        #expect(subtitle(row(hidden: true, lock: .recognized), de, Self.german) == "212 Filme · Ausgeblendet · Gesperrt · erkannt")
        #expect(subtitle(row(lock: .recognizedReleased), de, Self.german) == "212 Filme · Erkannt · freigegeben")
        #expect(subtitle(row(hidden: true, lock: .locked), en, Self.english) == "212 movies · Hidden · Locked")
        #expect(subtitle(row(lock: .recognizedReleased), en, Self.english) == "212 movies · Recognized · released")
    }

    @Test func aRowWithoutACountNamesOnlyItsStateWords() throws {
        let de = try bundle("de")
        let noCount = ContentOverviewRow(
            key: HiddenGroupKey(sourceID: UUID(), kind: .vod, groupTitle: "Kino"), channelCount: nil,
            isHidden: true, lockState: .none
        )
        #expect(ContentOverviewRowText.subtitle(for: noCount, kind: .vod, bundle: de, locale: Self.german) == "Ausgeblendet")
        let plain = ContentOverviewRow(
            key: noCount.key, channelCount: nil, isHidden: false, lockState: .none
        )
        #expect(ContentOverviewRowText.subtitle(for: plain, kind: .vod, bundle: de, locale: Self.german).isEmpty)
    }

    @Test func lockClosedMeansLockedOrRecognizedButNotReleased() {
        #expect(ContentOverviewRowText.isLockClosed(row(lock: .locked)))
        #expect(ContentOverviewRowText.isLockClosed(row(lock: .recognized)))
        #expect(!ContentOverviewRowText.isLockClosed(row(lock: .recognizedReleased)))
        #expect(!ContentOverviewRowText.isLockClosed(row(lock: .none)))
    }

    @Test func theLockValueClaimsNothingBeforeThePIN() {
        #expect(ContentOverviewRowText.lockValue(for: row(), mode: .pinRequired) == nil)
        #expect(ContentOverviewRowText.lockValue(for: row(), mode: .notOffered) == nil)
        #expect(ContentOverviewRowText.lockValue(for: row(), mode: .noPIN) == .notLocked)
        #expect(ContentOverviewRowText.lockValue(for: row(lock: .locked), mode: .open) == .locked)
        #expect(ContentOverviewRowText.lockValue(for: row(lock: .recognized), mode: .open) == .lockedRecognized)
        #expect(ContentOverviewRowText.lockValue(for: row(lock: .recognizedReleased), mode: .open) == .recognizedReleased)
    }

    @Test func eyeAndLockSymbolsFollowTheState() {
        #expect(ContentOverviewRowText.eyeSymbol(for: row()) == "eye")
        #expect(ContentOverviewRowText.eyeSymbol(for: row(hidden: true)) == "eye.slash")
        #expect(ContentOverviewRowText.eyeValue(for: row(hidden: true)) == .hidden)
        #expect(ContentOverviewRowText.eyeValue(for: row()) == .visible)
        #expect(ContentOverviewRowText.lockSymbol(for: row(lock: .locked), mode: .open) == "lock.fill")
        #expect(ContentOverviewRowText.lockSymbol(for: row(lock: .none), mode: .open) == "lock.open")
        // Vor der PIN steht das Schloss offen, auch wenn der Paketspeicher nichts Gesperrtes kennt.
        #expect(ContentOverviewRowText.lockSymbol(for: row(), mode: .pinRequired) == "lock.open")
    }

    // MARK: - Sammelknöpfe

    @Test func bulkButtonsAreOffWithoutEffect() {
        typealias Bulk = ContentOverviewBulkIntent
        #expect(!Bulk.showAll.isEnabled(totalCount: 10, hiddenCount: 0, allowsWriting: true, isBusy: false))
        #expect(Bulk.showAll.isEnabled(totalCount: 10, hiddenCount: 3, allowsWriting: true, isBusy: false))
        #expect(!Bulk.hideAll.isEnabled(totalCount: 10, hiddenCount: 10, allowsWriting: true, isBusy: false))
        #expect(Bulk.hideAll.isEnabled(totalCount: 10, hiddenCount: 3, allowsWriting: true, isBusy: false))
        #expect(!Bulk.hideAll.isEnabled(totalCount: 0, hiddenCount: 0, allowsWriting: true, isBusy: false))
        #expect(!Bulk.hideAll.isEnabled(totalCount: 10, hiddenCount: 0, allowsWriting: false, isBusy: false))
        #expect(!Bulk.hideAll.isEnabled(totalCount: 10, hiddenCount: 0, allowsWriting: true, isBusy: true))
    }

    @Test func confirmationsNameTheCountThePageShows() throws {
        let de = try bundle("de")
        let en = try bundle("en")
        let hide = ContentOverviewBulkIntent.hideAll
        let show = ContentOverviewBulkIntent.showAll
        #expect(hide.confirmationTitle(count: 212, bundle: de, locale: Self.german) == "Alle 212 Kategorien ausblenden?")
        #expect(hide.confirmationTitle(count: 1, bundle: de, locale: Self.german) == "1 Kategorie ausblenden?")
        #expect(show.confirmationTitle(count: 3, bundle: de, locale: Self.german) == "Alle 3 ausgeblendeten Kategorien anzeigen?")
        #expect(show.confirmationTitle(count: 1, bundle: de, locale: Self.german) == "1 ausgeblendete Kategorie anzeigen?")
        #expect(hide.confirmationTitle(count: 212, bundle: en, locale: Self.english) == "Hide all 212 categories?")
        #expect(show.confirmationTitle(count: 1, bundle: en, locale: Self.english) == "Show 1 hidden category?")
    }

    @Test func aStaleRestoreReasonIsSaidInTheConfirmation() throws {
        // Die Rückfrage vor „Alle ausblenden“ sagt, dass „Alle anzeigen“ auch einzeln Ausgeblendetes einblendet.
        let de = try bundle("de")
        // swiftlint:disable:next line_length
        let key = "Gilt für den Bereich „%@“ der aktiven Quelle und über iCloud auf deinen anderen Geräten. „Alle anzeigen“ blendet später alle wieder ein, auch Kategorien, die du vorher einzeln ausgeblendet hattest."
        let value = de.localizedString(forKey: key, value: "\u{1}fehlt\u{1}", table: nil)
        #expect(value.contains("einzeln ausgeblendet"))
    }

    // MARK: - Änderungskennung

    @Test func theHiddenTokenChangesWithTheSetOfRowsNotWithTheirOrder() {
        let first = UUID(), second = UUID(), third = UUID()
        let token = ContentOverviewJobFactory.hiddenToken(ids: [first, second])
        #expect(token == ContentOverviewJobFactory.hiddenToken(ids: [second, first]))
        #expect(token != ContentOverviewJobFactory.hiddenToken(ids: [first]))
        #expect(token != ContentOverviewJobFactory.hiddenToken(ids: [first, second, third]))
        // Gleiche Anzahl, andere Zeile (ein Gerät blendet ein, ein anderes aus): die Kennung folgt.
        #expect(token != ContentOverviewJobFactory.hiddenToken(ids: [first, third]))
    }

    // MARK: - Beide Sprachen (Plan 6)

    /// Jeder Text der Seite steht ausdrücklich in beiden Tabellen (der Platzhalter macht einen fehlenden Eintrag
    /// sichtbar — `localizedString` gäbe sonst den Schlüssel zurück). Die Schlüssel stehen hier als Literale, nicht aus
    /// dem Produktionscode gelesen — ein Test, der denselben Wert holt, prüfte nichts.
    @Test(arguments: contentOverviewKeys)
    func everyKeyIsTranslatedInBothLanguages(key: String) throws {
        let missing = "\u{1}fehlt\u{1}"
        for language in ["de", "en"] {
            let bundle = try bundle(language)
            let value = bundle.localizedString(forKey: key, value: missing, table: nil)
            #expect(value != missing, "Eintrag fehlt in \(language).lproj für \(key)")
            if language == "en", !identicalKeys.contains(key) {
                #expect(value != key, "Englische Übersetzung fehlt für \(key)")
            }
        }
    }

    @Test func theStateWordsAreCatalogKeys() throws {
        // Die Zustandsworte laufen als Variable durch die Oberfläche — die Extraktion findet sie nicht.
        let de = try bundle("de")
        for word in ContentOverviewStateWord.allCases {
            let value = de.localizedString(forKey: word.key, value: "\u{1}fehlt\u{1}", table: nil)
            #expect(value != "\u{1}fehlt\u{1}", "Zustandswort fehlt im Katalog: \(word.key)")
        }
        for kind in ChannelKind.allCases {
            let value = de.localizedString(forKey: ContentOverviewKind.titleKey(kind), value: "\u{1}fehlt\u{1}", table: nil)
            #expect(value != "\u{1}fehlt\u{1}")
        }
    }
}

/// Eigenname bzw. in beiden Sprachen gleich.
private let identicalKeys: Set<String> = []

private let contentOverviewKeys: [String] = [
    "Inhalt", "Inhalt verwalten", "Bereich", "Alle anzeigen", "Alle ausblenden",
    "Alle %lld Kategorien ausblenden?", "Alle %lld ausgeblendeten Kategorien anzeigen?",
    // swiftlint:disable:next line_length
    "Gilt für den Bereich „%@“ der aktiven Quelle und über iCloud auf deinen anderen Geräten. „Alle anzeigen“ blendet später alle wieder ein, auch Kategorien, die du vorher einzeln ausgeblendet hattest.",
    "Gilt für den Bereich „%@“ der aktiven Quelle und über iCloud auf deinen anderen Geräten.",
    "Ausgeblendet", "Sichtbar", "Nicht gesperrt", "Gesperrt", "Gesperrt · erkannt", "Erkannt · freigegeben",
    "%@ ausblenden", "%@ einblenden", "%@ sperren", "%@ entsperren",
    "Sperren brauchen eine PIN. Richtet eine PIN ein.", "Fragt nach der PIN",
    "Sperren anzeigen und bearbeiten", "Wieder sperren", "Verbirgt gesperrte Inhalte wieder",
    "Gesperrte Sender", "Keine gesperrten Sender",
    "Einzelne Live-Sender sperrst du im Kontextmenü eines Senders.",
    "Keine Quelle", "Füge eine Quelle hinzu, um ihre Kategorien zu verwalten.",
    "Katalog wird aktualisiert", "Die Kategorien erscheinen, sobald die Aktualisierung fertig ist.",
    "Keine Kategorien in diesem Bereich", "Die Kategorien konnten nicht geladen werden.",
    "Die Liste konnte nicht aktualisiert werden.",
    "Der Bereich %@ ist auf diesem Gerät ausgeblendet. Einblenden unter Einstellungen › Mediathek › Bereiche.",
    "Ausblenden gilt über iCloud auf allen deinen Geräten. Sperren gelten nur auf diesem Gerät.",
    "Sperren brauchen eine PIN. Tippe auf ein Schloss, um eine einzurichten.",
    "Sperren brauchen eine PIN. Wähle ein Schloss, um eine einzurichten.", "Nicht verfügbar", "Zurück",
    "Der Katalog wird gerade aktualisiert. Ausblenden und Sperren sind erst danach möglich.",
    "Änderung nicht gespeichert", "Die Änderung konnte nicht gespeichert werden.",
    "Sperre nicht gespeichert", "Die Sperre konnte nicht gespeichert werden. Versuche es noch einmal.",
    "Die Sperrliste ist voll. Entsperre zuerst eine Kategorie oder einen Sender.",
    "Gerätecode nötig",
    "Zum Einrichten braucht dieses Gerät einen Gerätecode. Lege ihn in den iOS-Einstellungen unter „Face ID & Code“ fest.",
    "Der Anbieter hat sie vermutlich umbenannt. Die Sperre greift dort nicht mehr. Entferne sie am Ende der Liste.",
    "Nicht mehr vorhanden", "Entfernen", "Veraltete Sperre entfernen", "Entsperren", "Sender entsperren",
    "Gib deine Jugendschutz-PIN ein, um diese Liste zu sehen.", "Weitere anzeigen", "Ohne Gruppe",
    "Der Schlüsselbund antwortet gerade nicht. Zur Sicherheit bleibt die Seite gesperrt.",
    "Die Sperrliste lässt sich nicht lesen oder stammt von einer neueren Version der App. Zur Sicherheit bleibt alles gesperrt.",
    "Sperren verwalten", "Öffnet die Seite Inhalt",
    "Kategorien und Sender sperrst und entsperrst du auf der Seite „Inhalt“.",
    "Live-TV", "Filme", "Serien", "Erneut versuchen", "Quelle hinzufügen", "Abbrechen",
    "1 gesperrte Kategorie nicht mehr vorhanden", "%@ gesperrte Kategorien nicht mehr vorhanden"
]

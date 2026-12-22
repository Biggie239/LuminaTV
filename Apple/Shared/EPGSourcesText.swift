import SwiftUI
import IPTVSync

/// **Alle Texte der Oberfläche „TV-Programm“** (B-905 PR 6, Plan §24.8 samt der präzisierten Fußnote aus §24.15 N-9).
///
/// Sie stehen ab PR 6a vollständig in `Localizable.xcstrings` (Deutsch und Englisch, von Hand: Der Extraktor findet
/// `LocalizedStringKey`-Werte nicht), damit PR 6b bis 6d nicht an der Sprachtabelle kollidieren. Der Rechtstext
/// (`privacyEPGSourcesAddendum`) steht seit 6d in `LegalNoticesText`, nicht hier. `allKeys` nennt jeden Schlüssel
/// wörtlich; der gehostete Sprachtest prüft sie in beiden Tabellen.
/// `@MainActor` wie `LegalNoticesText`: `LocalizedStringKey` ist nicht `Sendable`, alle Aufrufer sind Views.
@MainActor
enum EPGSourcesText {
    // MARK: - Seite und Abschnitte

    static let pageTitle: LocalizedStringKey = "TV-Programm"
    static let playlistsHeader: LocalizedStringKey = "Playlists"
    static let ownSourcesHeader: LocalizedStringKey = "Eigene Quellen"
    static let playlistsFooter: LocalizedStringKey = """
        Programm, das der Anbieter mitliefert. Automatisch aktualisiert wird die aktive Playlist. Ein ausgeschaltetes \
        Anbieter-Programm wird vom Gerät entfernt, sobald eine andere Programmquelle es ersetzt, und beim Einschalten \
        neu geladen.
        """
    static let ownSourcesFooter: LocalizedStringKey = """
        Wird aktualisiert, während LuminaTV geöffnet ist. Höchstens 5 aktive Quellen.
        """
    static let emptyOwnSources: LocalizedStringKey = """
        Noch keine eigene Quelle. Eine XMLTV-Adresse ergänzt Sender, für die der Anbieter kein Programm liefert.
        """

    // MARK: - Status

    static let notLoaded: LocalizedStringKey = "Noch nicht geladen"
    static let waiting: LocalizedStringKey = "Wartet auf Aktualisierung …"
    static let running: LocalizedStringKey = "Wird aktualisiert …"
    static let addressMissing: LocalizedStringKey = "Adresse fehlt auf diesem Gerät"
    static let notUsed: LocalizedStringKey = "Wird nicht verwendet – höchstens 5 aktive Quellen"
    static let providerFailed: LocalizedStringKey = "Aktualisierung fehlgeschlagen"
    static let providerUnavailable: LocalizedStringKey = "Kein Programm vom Anbieter verfügbar"

    static func updated(_ when: String) -> LocalizedStringKey { "Aktualisiert \(when)" }
    /// Das Zählwort kommt aus `CountedText.programmes` (Einzahl/Mehrzahl, Tausenderpunkt), nicht aus dem Satz.
    static func runningCount(_ count: Int) -> LocalizedStringKey { "Wird aktualisiert … (\(CountedText.programmes(count)))" }
    static func truncated(_ count: Int) -> LocalizedStringKey { "Gekürzt auf \(CountedText.programmes(count))" }
    static func failure(_ reason: Text) -> LocalizedStringKey { "Fehler: \(reason)" }

    // MARK: - Fehlerwörter

    static let failureDownload: LocalizedStringKey = "Server nicht erreichbar"
    static let failureBlocked: LocalizedStringKey = "Zugriff vom Server abgelehnt"
    static let failureTooLarge: LocalizedStringKey = "Datei zu groß"
    static let failureUnpack: LocalizedStringKey = "Datei konnte nicht entpackt werden"
    static let failureNotXMLTV: LocalizedStringKey = "kein XMLTV-Programm"
    static let failureInsecureRedirect: LocalizedStringKey = "unsichere Weiterleitung"
    static let failureWrite: LocalizedStringKey = "Speichern auf dem Gerät fehlgeschlagen"

    // MARK: - Hinweise der Anbieter-Zeile

    static func keepsPreviousState(_ name: String) -> LocalizedStringKey {
        "Zeigt den bisherigen Stand, bis „\(name)“ geladen ist"
    }

    static func waitsForReplacement(_ name: String) -> LocalizedStringKey {
        "Wartet, bis „\(name)“ geladen ist"
    }

    // MARK: - Namen

    static func defaultName(_ position: Int) -> LocalizedStringKey { "Eigene Quelle \(position.formatted())" }
    static func legacyName(_ playlist: String) -> LocalizedStringKey { "XMLTV-Adresse von \(playlist)" }

    // MARK: - Aktionen (ab 6b/6c)

    static let addSource: LocalizedStringKey = "XMLTV-Adresse hinzufügen"
    static let syncAll: LocalizedStringKey = "Alle jetzt synchronisieren"
    static let syncSingle: LocalizedStringKey = "Jetzt synchronisieren"
    static let checkAddress: LocalizedStringKey = "Adresse prüfen"
    static let changeAddress: LocalizedStringKey = "Adresse ändern"
    static let enterAddress: LocalizedStringKey = "Adresse eingeben"
    static let deleteSource: LocalizedStringKey = "Quelle löschen…"

    // MARK: - Intervall

    static let intervalHeader: LocalizedStringKey = "Automatisch aktualisieren"
    static let every6Hours: LocalizedStringKey = "Alle 6 Stunden"
    static let every12Hours: LocalizedStringKey = "Alle 12 Stunden"
    static let every24Hours: LocalizedStringKey = "Alle 24 Stunden"
    static let every48Hours: LocalizedStringKey = "Alle 48 Stunden"
    static let manualOnly: LocalizedStringKey = "Nur von Hand"

    // MARK: - Adressprobe

    static let probing: LocalizedStringKey = "Adresse wird geprüft …"
    static let probeReachable: LocalizedStringKey = "Die Adresse ist erreichbar."
    static let probeUnreachable: LocalizedStringKey = "Die Adresse ist derzeit nicht erreichbar. Sichern ist trotzdem möglich."
    static let probeInvalid: LocalizedStringKey = "Die Adresse ist ungültig."
    static let probeInsecureRedirect: LocalizedStringKey = """
        Die Adresse leitet auf eine unverschlüsselte Verbindung um und wird nicht geladen.
        """

    // MARK: - Löschen und Meldungen

    static let deleteConfirmation: LocalizedStringKey = """
        Quelle löschen? Die Quelle und ihr geladenes Programm werden auf allen Geräten mit diesem iCloud-Konto entfernt.
        """
    static let limitReached: LocalizedStringKey = "Höchstens 5 aktive Quellen."
    static let unknownSource: LocalizedStringKey = "Diese Quelle gibt es nicht mehr."
    static let deletedElsewhere: LocalizedStringKey = "Diese Quelle wurde auf einem anderen Gerät gelöscht."
    static let keychainUnreadable: LocalizedStringKey = "Der Schlüsselbund ist gerade nicht lesbar."
    static let saveFailed: LocalizedStringKey = "Speichern fehlgeschlagen."
    static let addressNotShown: LocalizedStringKey = "Die gespeicherte Adresse wird nicht angezeigt."

    // MARK: - Formulare (PR 6c)

    static let addressFieldLabel: LocalizedStringKey = "Adresse"
    /// Der freigegebene Satz unter dem Adressfeld (E10, Plan §23.15) — wörtlich, nicht umformulieren.
    static let addressDisclosure: LocalizedStringKey = """
        Die App ruft diese Adresse regelmäßig direkt ab. Der Betreiber der Adresse sieht dabei Ihre IP-Adresse und die \
        Abrufzeiten. Die Adresse wird im Apple-Schlüsselbund gespeichert.
        """

    // MARK: - VoiceOver

    static let moveUp: LocalizedStringKey = "Nach oben"
    static let moveDown: LocalizedStringKey = "Nach unten"
    static let details: LocalizedStringKey = "Details"

    // MARK: - Apple TV (PR 7b)

    static let changeOnPhone: LocalizedStringKey = "Am iPhone oder iPad ändern"
    /// Hinweis T-1 (AT-8): ohne den Halbsatz über andere Geräte.
    static let appleTVAddressOnly: LocalizedStringKey = "Die Adresse gilt nur für dieses Apple TV."
    static func position(_ current: Int, of total: Int) -> LocalizedStringKey {
        "Platz \(current.formatted()) von \(total.formatted())"
    }
    static func positionString(_ current: Int, of total: Int) -> String {
        String(localized: "Platz \(current.formatted()) von \(total.formatted())")
    }
    static let selectToOpenDetails: LocalizedStringKey = "Auswählen: Details öffnen"

    static func relative(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named))
    }

    /// Jeder Schlüssel dieser Datei, wörtlich wie im Quelltext (Interpolationen als `%@`/`%lld`). Die Sprachtests
    /// halten ihn gegen beide Tabellen; ein neuer Text gehört hierher UND in `Localizable.xcstrings`.
    nonisolated static let allKeys: [String] = [
        "TV-Programm", "Playlists", "Eigene Quellen",
        """
        Programm, das der Anbieter mitliefert. Automatisch aktualisiert wird die aktive Playlist. Ein ausgeschaltetes \
        Anbieter-Programm wird vom Gerät entfernt, sobald eine andere Programmquelle es ersetzt, und beim Einschalten \
        neu geladen.
        """,
        "Wird aktualisiert, während LuminaTV geöffnet ist. Höchstens 5 aktive Quellen.",
        "Noch keine eigene Quelle. Eine XMLTV-Adresse ergänzt Sender, für die der Anbieter kein Programm liefert.",
        "Noch nicht geladen", "Wartet auf Aktualisierung …", "Wird aktualisiert …", "Adresse fehlt auf diesem Gerät",
        "Wird nicht verwendet – höchstens 5 aktive Quellen", "Aktualisierung fehlgeschlagen",
        "Kein Programm vom Anbieter verfügbar",
        "Aktualisiert %@", "Wird aktualisiert … (%@)", "Gekürzt auf %@", "Fehler: %@",
        "Server nicht erreichbar", "Zugriff vom Server abgelehnt", "Datei zu groß", "Datei konnte nicht entpackt werden",
        "kein XMLTV-Programm", "unsichere Weiterleitung", "Speichern auf dem Gerät fehlgeschlagen",
        "Zeigt den bisherigen Stand, bis „%@“ geladen ist", "Wartet, bis „%@“ geladen ist",
        "Eigene Quelle %@", "XMLTV-Adresse von %@",
        "XMLTV-Adresse hinzufügen", "Alle jetzt synchronisieren", "Jetzt synchronisieren", "Adresse prüfen",
        "Adresse ändern", "Adresse eingeben", "Quelle löschen…",
        "Automatisch aktualisieren", "Alle 6 Stunden", "Alle 12 Stunden", "Alle 24 Stunden", "Alle 48 Stunden",
        "Nur von Hand",
        "Adresse wird geprüft …", "Die Adresse ist erreichbar.",
        "Die Adresse ist derzeit nicht erreichbar. Sichern ist trotzdem möglich.", "Die Adresse ist ungültig.",
        "Die Adresse leitet auf eine unverschlüsselte Verbindung um und wird nicht geladen.",
        "Quelle löschen? Die Quelle und ihr geladenes Programm werden auf allen Geräten mit diesem iCloud-Konto entfernt.",
        "Höchstens 5 aktive Quellen.", "Diese Quelle gibt es nicht mehr.",
        "Diese Quelle wurde auf einem anderen Gerät gelöscht.", "Der Schlüsselbund ist gerade nicht lesbar.",
        "Speichern fehlgeschlagen.", "Die gespeicherte Adresse wird nicht angezeigt.",
        "Adresse",
        """
        Die App ruft diese Adresse regelmäßig direkt ab. Der Betreiber der Adresse sieht dabei Ihre IP-Adresse und die \
        Abrufzeiten. Die Adresse wird im Apple-Schlüsselbund gespeichert.
        """,
        "Nach oben", "Nach unten", "Details",
        "Am iPhone oder iPad ändern",
        "Die Adresse gilt nur für dieses Apple TV.",
        "Platz %@ von %@",
        "Auswählen: Details öffnen"
    ]
}

@MainActor
extension EPGSourceFailure {
    /// Das Wort hinter „Fehler: …“; Anbieter-Fehler haben ein eigenes, vollständiges Wort (`statusText`).
    /// Die ganze Statuszeile: „Fehler: …“ oder, für Anbieter und Altfeld, das eigene Wort.
    var statusText: Text {
        switch self {
        case .providerFailed: Text(EPGSourcesText.providerFailed)
        case .providerUnavailable: Text(EPGSourcesText.providerUnavailable)
        default: reason.map { Text(EPGSourcesText.failure(Text($0))) } ?? Text(EPGSourcesText.providerFailed)
        }
    }

    var reason: LocalizedStringKey? {
        switch self {
        case .download: EPGSourcesText.failureDownload
        case .blocked: EPGSourcesText.failureBlocked
        case .tooLarge: EPGSourcesText.failureTooLarge
        case .unpack: EPGSourcesText.failureUnpack
        case .notXMLTV: EPGSourcesText.failureNotXMLTV
        case .insecureRedirect: EPGSourcesText.failureInsecureRedirect
        case .write: EPGSourcesText.failureWrite
        case .providerFailed, .providerUnavailable: nil
        }
    }
}

@MainActor
extension EPGSourceRowStatus.Phase {
    /// Das Wort der Statuszeile. Die Fehlerwörter gehen als eigener Text in „Fehler: %@“ ein, damit beide Teile
    /// einzeln übersetzt sind.
    func text(updatedAt format: (Date) -> String) -> Text {
        switch self {
        case .waiting: Text(EPGSourcesText.waiting)
        case .running(let count):
            if count > 0 { Text(EPGSourcesText.runningCount(count)) } else { Text(EPGSourcesText.running) }
        case .addressMissing: Text(EPGSourcesText.addressMissing)
        case .notUsed: Text(EPGSourcesText.notUsed)
        case .failed(let failure): failure.statusText
        case .truncated(let count): Text(EPGSourcesText.truncated(count))
        case .updated(let date): Text(EPGSourcesText.updated(format(date)))
        case .notLoaded: Text(EPGSourcesText.notLoaded)
        }
    }
    /// Das Symbol je Zustand (Plan V-4). Nur Form, nie allein Farbe. Geteilt von iOS und tvOS (B-13).
    nonisolated var symbolName: String {
        switch self {
        case .waiting: "clock.arrow.circlepath"
        case .running: "arrow.triangle.2.circlepath"
        case .addressMissing: "key.slash"
        case .notUsed: "pause.circle"
        case .failed: "exclamationmark.triangle.fill"
        case .truncated: "scissors"
        case .updated: "checkmark.circle"
        case .notLoaded: "clock"
        }
    }

    nonisolated var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}

extension EPGSourceRowStatus.Phase {
    /// Dieselben Wörter als Zeichenkette für die Ansage von VoiceOver (gleiche Schlüssel, keine neuen Texte).
    func announcementText(updatedAt format: (Date) -> String) -> String {
        switch self {
        case .waiting: String(localized: "Wartet auf Aktualisierung …")
        case .running(let count):
            if count > 0 {
                String(localized: "Wird aktualisiert … (\(String(CountedText.programmes(count))))")
            } else {
                String(localized: "Wird aktualisiert …")
            }
        case .addressMissing: String(localized: "Adresse fehlt auf diesem Gerät")
        case .notUsed: String(localized: "Wird nicht verwendet – höchstens 5 aktive Quellen")
        case .failed(let failure): failure.statusString
        case .truncated(let count): String(localized: "Gekürzt auf \(String(CountedText.programmes(count)))")
        case .updated(let date): String(localized: "Aktualisiert \(String(format(date)))")
        case .notLoaded: String(localized: "Noch nicht geladen")
        }
    }
}

extension EPGSourceFailure {
    /// Das Fehlerwort als Zeichenkette (nur für die Ansage; die Anzeige nutzt `reason`).
    var statusString: String {
        switch self {
        case .providerFailed, .providerUnavailable: reasonString
        default: String(localized: "Fehler: \(String(reasonString))")
        }
    }

    var reasonString: String {
        switch self {
        case .download: String(localized: "Server nicht erreichbar")
        case .blocked: String(localized: "Zugriff vom Server abgelehnt")
        case .tooLarge: String(localized: "Datei zu groß")
        case .unpack: String(localized: "Datei konnte nicht entpackt werden")
        case .notXMLTV: String(localized: "kein XMLTV-Programm")
        case .insecureRedirect: String(localized: "unsichere Weiterleitung")
        case .write: String(localized: "Speichern auf dem Gerät fehlgeschlagen")
        case .providerFailed: String(localized: "Aktualisierung fehlgeschlagen")
        case .providerUnavailable: String(localized: "Kein Programm vom Anbieter verfügbar")
        }
    }
}

@MainActor
extension EPGSourceRow {
    /// Der Titel der Zeile: Anbieter und Altfeld nennen ihre Playlist, eine eigene Quelle ihren Namen oder, ohne Namen,
    /// den lokalisierten Vorgabenamen (B-4: Die App gibt nie einen deutschen Namen aus dem Paket weiter).
    var titleText: Text {
        switch kind {
        case .provider: Text(verbatim: name)
        case .own:
            if name.isEmpty { Text(EPGSourcesText.defaultName(position)) } else { Text(verbatim: name) }
        case .legacy: Text(EPGSourcesText.legacyName(name))
        }
    }

    /// Der Name, unter dem eine Handlung das Altfeld dieser Playlist übernimmt — immer lokalisiert von der Oberfläche
    /// (B-4: Das Paket gibt nie einen deutschen Namen weiter).
    var adoptionName: String { String(localized: "XMLTV-Adresse von \(String(name))") }

    var titleString: String {
        switch kind {
        case .provider: name
        case .own: name.isEmpty ? String(localized: "Eigene Quelle \(position.formatted())") : name
        case .legacy: String(localized: "XMLTV-Adresse von \(String(name))")
        }
    }
}

@MainActor
extension EPGSourceRowNote {
    var text: Text {
        switch self {
        case .keepsPreviousState(let name): Text(EPGSourcesText.keepsPreviousState(name))
        case .waitsForReplacement(let name): Text(EPGSourcesText.waitsForReplacement(name))
        }
    }
}

import Foundation

/// Reine Auflösung der M3U-EPG-Adresse (B-733). Kein I/O, kein Logger, kein Keychain —
/// alle Eingaben kommen vom Aufrufer. Die Priorität ist die verbindliche Produktregel:
/// eigene XMLTV-Adresse → Playlist-Kopf → Xtream-Muster `get.php` → `xmltv.php` → kein EPG.
public enum M3UEPGAddressResolution {
    public enum Origin: Sendable, Equatable {
        case custom
        case playlistHeader
        case derived

        /// Nicht-sensibler Speicher-/Log-Wert: `custom` / `header` / `derived`.
        public var storageRaw: String {
            switch self {
            case .custom: "custom"
            case .playlistHeader: "header"
            case .derived: "derived"
            }
        }
    }

    public enum Outcome: Sendable, Equatable {
        /// Bereits validierte Feed-Adressen (custom/derived: genau eine; header: bis `epgFeedLimit`).
        /// `droppedHeaderCandidates` ist die Zahl der durch den Deckel verworfenen GÜLTIGEN
        /// Kopf-Kandidaten (B-733 PR 3, Punkt 2) — bei `custom`/`derived` immer `0`, denn dort gibt
        /// es keinen Deckel. Eine Berechnung, eine Wahrheit: Der Importer benutzt in JEDEM Zweig
        /// genau diese `feeds` und protokolliert die Deckelung nur noch anhand dieser Zahl, statt
        /// die Kopf-Kandidaten für die Protokollzeile ein zweites Mal aufzulösen.
        case feeds([URL], origin: Origin, droppedHeaderCandidates: Int = 0)
        /// Kein Feed — der Grund ist nicht-sensibel und trägt nie eine Adresse.
        case none(NoFeedReason)
    }

    public enum NoFeedReason: Sendable, Equatable {
        /// Weder Kopfadresse noch ableitbares Muster noch eigene Adresse.
        case noAddress
        /// Der Kopf nennt nur Unbrauchbares und es gibt weder eigene Adresse noch Ableitung.
        case unusableHeaderAddress
        /// Eine eigene Adresse ist laut Marker gesetzt, liegt aber auf DIESEM Gerät nicht vor.
        case customAddressMissingOnDevice
    }

    /// Deckel auf die Zahl gültiger Kopf-Feeds — derselbe Wert wie bisher im Importer.
    /// Modulintern: Aufrufer liegen ausschließlich in `IPTVSync`.
    static let epgFeedLimit = 5

    public static func resolve(
        customAddress: String?,
        overrideExpected: Bool,
        rawHeaderValue: String?,
        playlistURL: URL
    ) -> Outcome {
        let trimmedCustom = customAddress?.trimmingCharacters(in: .whitespacesAndNewlines)
        let presentCustom = (trimmedCustom?.isEmpty == false) ? trimmedCustom : nil
        // Eine Stufe früher aufgelöst: "nicht vorhanden" und "vorhanden, aber unbrauchbar"
        // landen dadurch im selben Zweig — beides heißt „keine benutzbare eigene Adresse" und
        // darf laut Produktregel 8 nicht still auf die Automatik zurückfallen.
        let usableCustom = presentCustom.flatMap(validHTTPURL)

        if let usableCustom {
            return .feeds([usableCustom], origin: .custom)
        }
        if overrideExpected {
            return .none(.customAddressMissingOnDevice)
        }

        let (header, droppedHeaderCandidates) = headerFeeds(from: rawHeaderValue)
        if !header.isEmpty {
            return .feeds(header, origin: .playlistHeader, droppedHeaderCandidates: droppedHeaderCandidates)
        }
        if let derived = derivedXMLTVURL(from: playlistURL) {
            return .feeds([derived], origin: .derived)
        }

        let named = rawHeaderValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return .none(named.isEmpty ? .noAddress : .unusableHeaderAddress)
    }

    /// Identisch zur bisherigen Importer-Prüfung: http/https mit nicht-leerem Host.
    ///
    /// PR 5: EINZIGE http/https-Prüfung im ganzen Schreib-/Prüfpfad — vorher hatte
    /// `SourceFormLogic.isValidHTTPURL` (App-Schicht) eine eigene, leichter zufriedene Fassung
    /// (`url.host != nil`, das veraltete `URL.host`). Der Kern-Fassung hier (`url.host()`, Host
    /// nicht leer) gewinnt bewusst: Sie ist bereits die Wahrheit für Encoder (`M3UCredentialPayload
    /// .secretData`) und Netzprüfung (`EPGAddressProbe`) — Formular und Sichern-Knopf müssen exakt
    /// das erlauben, was diese beiden danach auch tatsächlich verarbeiten, sonst kann der
    /// Sichern-Knopf aktiv sein, während `encodeSecret()` `nil` liefert. Ändert sich dadurch etwas
    /// für ECHTE Eingaben: praktisch nicht — beide Fassungen parsen mit `URL(string:)` und lehnen
    /// dieselben Nicht-http(s)-Schemata ab; der einzige Unterschied ist eine http(s)-URL OHNE Host
    /// (z. B. `"http://"`), die vorher als „gültig" durchging und jetzt konsequent abgelehnt wird —
    /// so einer Adresse hätte `encodeSecret()` ohnehin nie ein Secret erzeugt.
    ///
    /// B-905 PR 1: Die Prüfung steht seit der Liste eigener Quellen in `EPGFeedAddress.validated` —
    /// dort einmal für beide Wege. Diese Funktion bleibt als Name für die bestehenden Aufrufer.
    public static func validHTTPURL(_ raw: String?) -> URL? {
        EPGFeedAddress.validated(raw)
    }

    /// Rohkandidaten aus dem `url-tvg`-Kopf — Trennung nur an Schema-Grenzen, vor der Validierung.
    static func headerCandidateValues(from raw: String?) -> [String] {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return [] }
        return trimmed
            .split(separator: /,\s*(?=[A-Za-z][A-Za-z0-9+.-]*:\/\/)/)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// Liefert die gültigen, auf `epgFeedLimit` gedeckelten Kopf-Feeds sowie die Zahl der
    /// dadurch verworfenen — nur der über den Deckel hinausgehenden — gültigen Kandidaten.
    /// Eine Berechnung, eine Wahrheit: `SourceImporter.epgFeedCandidates` protokolliert nur
    /// noch dieses Ergebnis, statt dieselbe Kette ein zweites Mal auszuführen.
    static func headerFeeds(from raw: String?) -> (feeds: [URL], droppedCount: Int) {
        let valid = headerCandidateValues(from: raw).compactMap(validHTTPURL)
        let used = Array(valid.prefix(epgFeedLimit))
        return (used, valid.count - used.count)
    }

    /// Liefert genau dann einen Kandidaten, wenn Schema http/https, Host nicht leer und die
    /// letzte Pfadkomponente exakt `get.php` ist (case-sensitiv). Dann wird nur diese
    /// Komponente durch `xmltv.php` ersetzt — Schema, Host, Port, Pfad-Präfix und Query
    /// bleiben über `URLComponents` erhalten. Ein `get.php` in der Query wird nie getroffen.
    ///
    /// Arbeitet auf `percentEncodedPath` statt auf `path`: Letzteres liefert den dekodierten
    /// Pfad, sodass Zerlegen/Zurückschreiben ihn neu kodiert — ein kodierter Trenner (`%2F`)
    /// im Pfad würde dadurch zu einem echten `/` und die Ressource ändert sich. Über
    /// `percentEncodedPath` bleibt ein kodierter Trenner kodiert und damit Teil seines Segments.
    ///
    /// Query, Benutzer und Passwort werden ebenso als bereits kodierte Werte eingefroren und nach
    /// dem Setzen des Pfads unverändert zurückgeschrieben — dasselbe Muster wie `XtreamClient.apiURL`.
    /// Ohne das könnte `URLComponents` sie beim erneuten Zusammenbauen der `url` umkodieren, sodass
    /// z. B. ein `+` im Passwort seine Bedeutung ändert und die abgerufene EPG-Adresse falsch wird.
    static func derivedXMLTVURL(from playlistURL: URL) -> URL? {
        guard let scheme = playlistURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        guard var components = URLComponents(url: playlistURL, resolvingAgainstBaseURL: false),
              let host = components.host, !host.isEmpty else { return nil }

        let parts = components.percentEncodedPath
            .split(separator: "/", omittingEmptySubsequences: false)
            .map(String.init)
        guard parts.last == "get.php" else { return nil }
        var replaced = parts
        replaced[replaced.count - 1] = "xmltv.php"

        let percentEncodedUser = components.percentEncodedUser
        let percentEncodedPassword = components.percentEncodedPassword
        let percentEncodedQuery = components.percentEncodedQuery
        let percentEncodedFragment = components.percentEncodedFragment

        components.percentEncodedPath = replaced.joined(separator: "/")
        components.percentEncodedUser = percentEncodedUser
        components.percentEncodedPassword = percentEncodedPassword
        components.percentEncodedQuery = percentEncodedQuery
        components.percentEncodedFragment = percentEncodedFragment

        return components.url
    }
}

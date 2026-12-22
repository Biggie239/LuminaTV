import Foundation

/// Herkunftsstatus der Programmdaten für die Einstellungen (B-733). Nur Statusworte,
/// nie eine Adresse. Ableitung aus lokaler Nutzlast, Marker und lokalem `epgOriginRaw`.
///
/// `CaseIterable`: erlaubt Tests, die ALLE Fälle durchlaufen (z. B. „jedes Statuswort existiert in
/// beiden Lokalisierungstabellen"), statt eine von Hand gepflegte Liste zu duplizieren, die beim
/// nächsten neuen Fall stillschweigend veraltet (B-733 PR 5, Punkt 3/T3 — derselbe Einwand wie bei
/// `statusWordsNeverContainAddressOrCredentials`, Punkt 4).
public enum EPGOriginStatus: Sendable, Equatable, CaseIterable {
    /// Lokale v2-Nutzlast trägt eine eigene XMLTV-Adresse.
    case customAddress
    /// Marker gesetzt, lokale Nutzlast hat die Adresse nicht (tvOS / Keychain-Nachlauf).
    case customAddressMissingOnDevice
    /// Letzter erfolgreicher Import stammte aus der Ableitung.
    case automaticallyConfigured
    /// Letzter erfolgreicher Import stammte aus dem Playlist-Kopf.
    case fromPlaylist
    /// Kein bekannter Programmführer.
    case unavailable

    /// **Der angezeigte Status folgt der AKTUELLEN Nutzlast und dem Marker, nie dem gespeicherten
    /// `originRaw` für den Custom-Fall** (B-733 PR 5, Punkt 2/T4). `epgOriginRaw` ist laut
    /// `CachedSourceMeta`-Doku ein VERLAUF („woher kam der zuletzt erfolgreich importierte
    /// Programmführer"), kein Zustand — dieselbe Entscheidung aus PR 3, hier nicht neu getroffen,
    /// nur konsequent angewandt: Löscht der Nutzer eine zuvor erfolgreiche eigene Adresse und
    /// aktualisiert danach nicht, bleiben `hasLocalOverride` und `overrideExpected` beide `false`,
    /// aber `originRaw` steht weiter auf `"custom"` (der letzte ERFOLGREICHE Import war damit). Ein
    /// `case "custom":`-Zweig hier würde diesen veralteten Verlaufswert als aktuellen Zustand
    /// zeigen — „Eigene Adresse", obwohl keine mehr existiert. Erreicht `resolve` diesen Switch,
    /// steht bereits fest, dass KEINE aktive Übersteuerung vorliegt (beide Marker-Prüfungen oben
    /// sind durchgelaufen); `originRaw == "custom"` fällt deshalb bewusst auf `default` statt auf
    /// einen eigenen Fall.
    public static func resolve(
        hasLocalOverride: Bool,
        overrideExpected: Bool,
        originRaw: String?
    ) -> EPGOriginStatus {
        if hasLocalOverride { return .customAddress }
        if overrideExpected { return .customAddressMissingOnDevice }
        switch originRaw {
        case "derived": return .automaticallyConfigured
        case "header": return .fromPlaylist
        default: return .unavailable
        }
    }

    /// Feste Statusworte — bewusst ohne Adresse, damit Tests mit credential-behafteten URLs
    /// nachweisen können, dass nichts davon durchsickert.
    public var statusWord: String {
        switch self {
        case .customAddress: "Eigene Adresse"
        case .customAddressMissingOnDevice: "Eigene Adresse fehlt auf diesem Gerät"
        case .automaticallyConfigured: "Automatisch eingerichtet"
        case .fromPlaylist: "Aus der Playlist"
        case .unavailable: "Kein Programm verfügbar"
        }
    }
}

/// Ergänzender Hinweistext, wenn `EPGOriginStatus.customAddressMissingOnDevice` gilt (B-733) — je
/// Plattform, weil der Ausweg unterschiedlich ist (tvOS: Übertragung vom iPhone, iOS/iPadOS: Warten
/// auf CloudKit-Sync). Beide Sätze sind fest und ohne Interpolation — können konstruktionsbedingt
/// keine Adresse tragen.
///
/// **Ort (B-733 PR 5, Punkt 6):** vorher am Ende von `SourceFormLogic.swift` (Formular-Validierung)
/// — gehört aber zu den übrigen Statustexten hier, neben `EPGOriginStatus`, dessen Fall
/// (`customAddressMissingOnDevice`) er ergänzt. Zwei Plattform-Ansichten lesen ihn
/// (`SourceEditForm+Fields.swift`, `TVSourceDetailScreen+Zugang.swift`), keine Formularlogik.
public enum EPGMissingOnDeviceHint {
    // swiftlint:disable line_length
    /// Bleibt gültig, auch nachdem tvOS beim SELBST-Eintragen keinen Marker mehr setzt
    /// (B-733 PR 4 Blocker 1, Nutzerentscheid 2026-08-21 auf PR #387): Der hier beschriebene Fall
    /// tritt weiterhin ein, wenn die Übersteuerung auf einem ANDEREN Gerät (iPhone/iPad) gesetzt
    /// wurde — deren Marker synchronisiert über CloudKit, das Secret selbst nie (Architekturregel
    /// 4, B-517). Für eine hier lokal eingetragene Adresse gilt dagegen `.customAddress` (das
    /// Secret trägt sie sofort lokal), dieser Hinweis erscheint dafür nicht.
    ///
    /// **Wieder „eingeben ODER übertragen" (Nutzerentscheid 2026-08-22, PR 6):** `TVSourceEPGScreen`
    /// macht das Eintragen einer eigenen Adresse jetzt auch AUF DER APPLE TV selbst möglich
    /// (`Apple/tvOS/Settings/TVSourceEPGScreen.swift`) — der einzige heute LIVE lesende tvOS-Ort
    /// (`TVSourceDetailScreen+Zugang.swift`) darf das Eintragen deshalb wieder nennen, PR 5 hatte
    /// es hier bewusst gestrichen, weil es damals noch kein Feld gab.
    public static let tvOS = "Eigene XMLTV-Adresse auf diesem Apple TV eingeben oder vom iPhone übertragen. Bis dahin kann ein älterer Programmstand sichtbar bleiben."
    public static let iOS = "Die eigene Programmführer-Adresse ist auf diesem Gerät noch nicht verfügbar. Bis sie ankommt, kann ein älterer Programmstand sichtbar bleiben."
    // swiftlint:enable line_length
}

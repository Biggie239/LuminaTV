import Foundation
import IPTVMetadata
import IPTVModels
import IPTVSync

/// Gemeinsamer `missingCredential`-Text (B-301): CloudKit und iCloud Keychain syncen unabhängig —
/// auf einem zweiten Gerät kann die Quelle vor ihrem Secret ankommen. Der Text nennt deshalb den
/// Warte-Weg statt nur „nicht gefunden" (Retry existiert an allen Aufruf-Stellen).
///
/// B-517: Auf tvOS ist „warte kurz, synchronisiert gerade" FALSCH — Apple TV kann per iCloud
/// Keychain gesyncte Secrets grundsätzlich nie empfangen (Apple-Grenze),
/// da kommt nie etwas an, wie lange
/// man auch wartet. Dort stattdessen der Direkteingabe-Weg. iOS/iPadOS bleiben unverändert, dort
/// trifft die Zugangsdaten per iCloud-Keychain-Sync tatsächlich ein.
private var missingCredentialMessage: String {
    #if os(tvOS)
    String(localized: """
        Keine Zugangsdaten für diese Quelle gefunden. Bitte gib die Zugangsdaten direkt auf \
        diesem Apple TV ein.
        """)
    #else
    String(localized: """
        Keine Zugangsdaten für diese Quelle gefunden. Wird die Quelle gerade von einem anderen \
        Gerät synchronisiert, warte kurz und versuche es erneut.
        """)
    #endif
}

/// Fehlertext-Katalog (B-210): bündelt die bislang identisch in `PlayerScreen` (2×),
/// `SeriesDetailScreen` und `MovieDetailScreen` stehenden `message(for:)`-Funktionen. Texte
/// WORTGLEICH aus dem Bestand übernommen — reine Verschiebung, keine Umformulierung
/// (UX-Guardrail). ADR 0002: nie URL-/Credential-Bestandteile in einer Meldung.
extension ResolveError {
    var userMessage: String {
        switch self {
        case .missingCredential:
            return missingCredentialMessage
        case .credentialUnavailable:
            // **Bewusst ohne Ursachenbehauptung** (B-746): Der Fall entsteht, wenn der
            // Schlüsselbund gerade nichts herausgibt — am Gerät der Sperrbildschirm. Wer diesen
            // Text liest, schaut aber auf einen entsperrten Bildschirm; „entsperre dein Gerät"
            // wäre dort schlicht falsch. Der Text sagt deshalb nur, was stimmt: gerade nicht,
            // gleich wieder.
            return String(localized: """
                Die Zugangsdaten konnten gerade nicht gelesen werden. Bitte versuche es gleich \
                noch einmal.
                """)
        case .invalidSource:
            return String(localized: "Die Quelle konnte nicht gelesen werden.")
        case .unsupportedKind:
            return String(localized: "Serien werden hier noch nicht unterstützt.")
        case .channelNotFound:
            return String(localized: """
                Dieser Kanal wurde in der Playlist nicht gefunden. Aktualisiere die Quelle in der \
                Quellen-Liste und versuche es erneut.
                """)
        case .network(let code):
            return UserFacingErrorText.offlineReason(for: code)
                ?? String(localized: "Verbindung zur Quelle fehlgeschlagen.")
        }
    }
}

extension PlaybackError {
    var userMessage: String {
        switch self {
        // B-661: Der Grund wurde hier bisher **verworfen** — jeder Fehlschlag las sich gleich, ob
        // nicht unterstütztes Format, verweigerter Zugriff oder abgerissene Verbindung. Die Engine
        // hatte den echten Text die ganze Zeit in der Hand. Leer bleibt der Rückfall, damit eine
        // Engine ohne Auskunft nicht in eine leere Fehleransicht führt.
        case let .loadFailed(detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? String(localized: "Die Wiedergabe ist fehlgeschlagen.") : trimmed
        case .engineUnavailable:
            return String(localized: "Kein passender Player für diesen Stream verfügbar.")
        }
    }
}

extension SeriesLoadError {
    var userMessage: String {
        switch self {
        case .missingCredential:
            return missingCredentialMessage
        case .invalidSource:
            return String(localized: "Die Quelle konnte nicht gelesen werden.")
        case .network(let code):
            return UserFacingErrorText.offlineReason(for: code)
                ?? String(localized: "Verbindung zur Quelle fehlgeschlagen.")
        case .badResponse:
            return String(localized: "Die Antwort der Quelle konnte nicht gelesen werden.")
        }
    }
}

extension MetadataError {
    var userMessage: String {
        switch self {
        case .missingCredential:
            return missingCredentialMessage
        case .invalidSource:
            return String(localized: "Die Quelle konnte nicht gelesen werden.")
        case .network(let code):
            return UserFacingErrorText.offlineReason(for: code)
                ?? String(localized: "Verbindung zur Quelle fehlgeschlagen.")
        case .badResponse:
            return String(localized: "Die Antwort der Quelle konnte nicht gelesen werden.")
        }
    }
}

extension ImportError {
    /// Konsistent zum B-210-Katalog hierher gezogen (vorher privat in `SourceListView`);
    /// Texte wortgleich außer `missingCredential` (B-301, sync-bewusst).
    var userMessage: String {
        switch self {
        case .missingCredential:
            return missingCredentialMessage
        case .invalidURL:
            return String(localized: "Die gespeicherte Adresse ist ungültig.")
        // B-701: Der Fall trug den sanitierten Code die ganze Zeit — er wurde hier nur verworfen.
        // Wer im Flugmodus aktualisierte, las „Verbindung zur Quelle fehlgeschlagen"; die Meldung
        // beschuldigte den Anbieter für etwas, das am eigenen Gerät lag.
        //
        // **B-744 (Nutzerentscheid 2026-08-27): erst die feine, dann die grobe Auskunft.** Der
        // unter B-701 bewusst getragene Preis ist am Gerät eingetreten und war teuer: Wird die App
        // während eines Imports eingefroren, stirbt die laufende Übertragung als
        // `.networkConnectionLost` — und `NoConnectionClassification` zählt den Code als „kein
        // Netz". Auf dem Schirm stand „Keine Internetverbindung.", während das WLAN nachweislich
        // stand; die Meldung beschuldigte das Netz des Nutzers für etwas, das die App selbst
        // ausgelöst hatte. Der Import überträgt minutenlang große Kataloge, deshalb trifft ihn
        // dieser Fall härter als die kurzen Abrufe, für die jene Abwägung geschrieben wurde.
        //
        // **Bewusst nur hier.** Die Reihenfolge und ihre Begründung stehen bei
        // `UserFacingErrorText.detailedNetworkReason`, damit sie nicht an zwei Orten gepflegt
        // werden müssen; insbesondere entsteht dort KEINE zweite Antwort auf die Frage „ist das
        // Gerät offline?" (B-700). Die drei Nachbarn oben — Wiedergabe, Serien, Metadaten —
        // bleiben absichtlich bei `offlineReason`: Für ihre kurzen Abrufe ist der B-701-Kompromiss
        // nicht spürbar, und ihre Meldungen sollen sich nicht ohne Anlass ändern.
        case .network(let code):
            return UserFacingErrorText.detailedNetworkReason(for: code)
                ?? String(localized: "Verbindung zur Quelle fehlgeschlagen.")
        case .authentication:
            return String(localized: "Der Anbieter hat die Zugangsdaten abgelehnt.")
        // B-892 (Nutzerentscheid 2026-11-16): Ein abgelaufenes Abo ist kein falsches Passwort —
        // der Nutzer muss beim Anbieter verlängern, nicht seine Eingaben prüfen.
        case .accountExpired:
            return String(localized: "Der Zugang ist laut Anbieter abgelaufen.")
        // B-994 (Nutzerentscheid 2026-12-19): Der Server ist erreichbar, nimmt die Anmeldung aber
        // nicht an. Ob Zugangsdaten oder Adresse
        // falsch sind oder der Zugang abgelaufen ist, verrät er nicht.
        case .loginNotAccepted:
            return String(localized: """
                Der Anbieter hat die Anmeldung nicht angenommen. Prüfe Benutzername, Passwort und Adresse \
                oder frage beim Anbieter nach, ob dein Zugang aktiv ist.
                """)
        case .parse:
            return String(localized: "Die Antwort der Quelle konnte nicht gelesen werden.")
        // B-744 (Nutzerentscheid 2026-08-27): Die Playlist kam vollständig an, ließ sich aber
        // nicht ablegen — praktisch immer ein voller Speicher. Ein eigener Satz, weil die Ursache
        // AM GERÄT liegt: Als Netzfehler gemeldet beschuldigte die App den Anbieter für etwas,
        // wogegen dieser nichts tun kann, und der Nutzer suchte an der falschen Stelle. Dieselbe
        // Überlegung wie beim Satz darüber, nur eine Ebene tiefer.
        case .storageUnavailable:
            return String(localized: "Auf dem Gerät ist kein Platz für die Playlist.")
        case .sourceRemoved:
            // B-616: Erscheint dem Nutzer nie — der Import-Ablauf fängt diesen Fall vorher ab und
            // endet still (die Quelle ist gelöscht, es gibt nichts zu melden). Der Text steht hier
            // nur, damit ein künftiger Aufrufer nicht ohne Meldung dasteht.
            return String(localized: "Die Quelle wurde inzwischen gelöscht.")
        }
    }
}

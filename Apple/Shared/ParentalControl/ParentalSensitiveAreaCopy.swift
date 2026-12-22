import SwiftUI
import IPTVSync

/// Texte der Sperrseiten je sensiblem Bereich (B-906 PR A, Plan 3.3). Beide Plattformen nutzen
/// dieselben Schlüssel; sie laufen als `LocalizedStringKey`-Werte durch Variablen und stehen deshalb
/// von Hand in `Localizable.xcstrings` (die Extraktion findet sie nicht).
extension ParentalSensitiveArea {
    var gateTitle: LocalizedStringKey {
        switch self {
        case .parentalControlPage: "Jugendschutz gesperrt"
        case .contentLocks: "Sperren geschützt"
        case .sourceManagement: "Quellen gesperrt"
        case .appReset: "Zurücksetzen gesperrt"
        }
    }

    var gateLockedText: LocalizedStringKey {
        switch self {
        case .parentalControlPage: "Gib deine Jugendschutz-PIN ein, um den Jugendschutz zu öffnen."
        case .contentLocks: "Gib deine Jugendschutz-PIN ein, um Sperren anzuzeigen und zu bearbeiten."
        case .sourceManagement: "Gib deine Jugendschutz-PIN ein, um Quellen zu verwalten."
        case .appReset: "Gib deine Jugendschutz-PIN ein, um die App zurückzusetzen."
        }
    }

    var gateUnavailableText: LocalizedStringKey {
        "Der Schlüsselbund antwortet gerade nicht. Deshalb bleibt dieser Bereich zur Sicherheit gesperrt."
    }

    var gateLoadingLabel: LocalizedStringKey { "Bereich wird geladen" }
}

extension ParentalSensitiveArea {
    /// Sanitierte Meldung, wenn ein Schreiben an der Speicherstelle verweigert wurde, weil das Tor
    /// inzwischen wieder zu ist. Als `String`, weil sie durch `PairingApplyFailure` läuft.
    static var lockedWriteMessage: String {
        String(localized: "Der Bereich ist gesperrt. Gib zuerst die PIN ein.")
    }
}

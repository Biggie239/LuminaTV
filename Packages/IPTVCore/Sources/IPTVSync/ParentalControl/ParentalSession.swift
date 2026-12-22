import Foundation

/// Zustand der Jugendschutz-Sitzung (B-876) als Wertautomat. Er lebt nur im Speicher; ein
/// Prozessstart ist immer gesperrt (`atProcessStart`).
///
/// **Nur der Hintergrund sperrt.** `.inactive` (Kontrollzentrum, Anruf-Banner) ist kein Ereignis
/// dieses Automaten — es gibt dafür bewusst keinen Fall.
public enum ParentalSession: Sendable, Equatable {
    /// Es gibt keine PIN; nichts ist gesperrt.
    case noPIN
    /// Eine PIN existiert, die Sitzung ist nicht entsperrt.
    case locked
    /// Die PIN wurde in dieser Sitzung eingegeben.
    case unlocked
    /// Der Speicher war nicht lesbar: Es ist unbekannt, ob eine PIN existiert (fail-closed,
    /// das Ergebnis heißt „alles gesperrt").
    case unavailable

    public enum Event: Sendable, Equatable, CaseIterable {
        /// Die richtige PIN wurde eingegeben oder gerade neu festgelegt.
        case pinVerified
        case appEnteredBackground
        /// Die PIN ist weg (entfernt oder durch den lokalen Reset gelöscht).
        case pinRemoved
        case storeUnreadable
    }

    /// Startzustand nach dem Lesen des Speichers: mit PIN gesperrt, ohne PIN ohne Sperre.
    public static func atProcessStart(hasPIN: Bool) -> ParentalSession {
        hasPIN ? .locked : .noPIN
    }

    public func applying(_ event: Event) -> ParentalSession {
        switch event {
        case .storeUnreadable:
            return .unavailable
        case .pinRemoved:
            return .noPIN
        case .pinVerified:
            // Aus `unavailable` gibt es keinen Weg über eine Eingabe: Ohne lesbaren Datensatz
            // wurde nichts geprüft. Erst ein neuer Startzustand (`atProcessStart`) löst das.
            return self == .unavailable ? .unavailable : .unlocked
        case .appEnteredBackground:
            switch self {
            case .noPIN: return .noPIN
            case .locked, .unlocked: return .locked
            case .unavailable: return .unavailable
            }
        }
    }
}

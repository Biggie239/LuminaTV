import Foundation
import IPTVModels

/// Kurzform eines Wiedergabezustands für Protokollzeilen (B-555-Diagnose).
///
/// Bewusst ohne die Fehlermeldung: ADR 0002 verbietet Adressen, Titel und Anbietertexte im
/// Protokoll, und `PlaybackError.loadFailed` trägt genau solchen fremden Text. Für die Diagnose
/// zählt ohnehin nur, DASS ein Fehlerzustand vorlag — das Warum steht bereits in der
/// Fehleransicht.
extension PlaybackState {
    public var logToken: String {
        switch self {
        case .idle: "idle"
        case .loading: "loading"
        case .playing: "playing"
        case .paused: "paused"
        case .buffering: "buffering"
        case .failed: "failed"
        case .ended: "ended"
        }
    }
}

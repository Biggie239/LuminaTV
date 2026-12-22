import Foundation
import IPTVModels

/// Was die Player-Steuerung anzeigen soll (B-603).
///
/// Die App unterschied intern längst zwischen Laden, Puffern, Pause und Ruhe — dargestellt wurde
/// aber für alles außer `playing` derselbe statische Play-Knopf. Damit sah „lädt noch" exakt aus
/// wie „hängt fest": Bei einem toten Sender wirkte es, als hätte man selbst pausiert.
///
/// Diese Abbildung liegt bewusst als reine Funktion im Package statt als `if`-Kette in den beiden
/// Overlays — iOS und tvOS zeigen unterschiedliche Symbole (iOS die nächste Aktion, tvOS den
/// aktuellen Zustand), sollen die Entscheidung aber nicht getrennt treffen.
public enum PlaybackControlDisplayState: Equatable, Sendable {
    /// Es wird gearbeitet, es gibt nichts zu bedienen — Ladeanzeige statt Knopf.
    case loading
    /// Läuft.
    case playing
    /// Steht — pausiert, am Ende oder noch nicht gestartet. Der Play-Weg muss sichtbar bleiben.
    case stopped

    /// `idle` und `ended` gehören bewusst zu `stopped`, nicht zu `loading`: Nach dem Ende eines
    /// Titels (seit B-604 explizit `.ended` statt des überladenen `.idle`) ist der Play-Knopf der
    /// einzige Weg, noch einmal zu starten. `failed` ist praktisch unerreichbar, weil der Screen
    /// dann sofort in die Fehleransicht wechselt; der Fall wird trotzdem abgedeckt, statt ihn
    /// offen zu lassen.
    public init(_ state: PlaybackState) {
        switch state {
        case .loading, .buffering: self = .loading
        case .playing: self = .playing
        case .paused, .idle, .failed, .ended: self = .stopped
        }
    }
}

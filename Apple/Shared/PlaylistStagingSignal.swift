import Foundation
import Observation

/// **Der beobachtbare Spiegel des Ablage-Zustands** (B-744 PR 3).
///
/// Die Ablage wechselt ihren Zustand auf der Delegate-Reihe der Hintergrund-Sitzung — zu einem
/// Zeitpunkt, den keine Ansicht kennt. Ohne dieses Signal verpasst die Wiederaufnahme genau die
/// Reihenfolge, die nach einem Prozess-Tod die wahrscheinlichste ist: **Die Quellen sind längst
/// geladen, und die Datei kommt erst danach.** Die Quellenliste ändert sich dabei nicht, ein
/// Auslöser, der nur an ihr hängt, feuert also nie wieder.
///
/// **Ein Eigentümer, ein Zähler.** Die Wahrheit ist `PlaylistStagingCoordinator.stageGeneration`;
/// dieser Typ trägt sie nur auf den MainActor, weil SwiftUI ausschließlich dort beobachten kann.
/// Ein eigenes Hochzählen wäre ein zweiter Zustand neben dem echten — beide stiegen nach
/// demselben Erfolg, und wer sie später auseinanderlaufen sähe, wüsste nicht, welcher gilt.
///
/// Der Wert ist die ganze Nachricht: Ein Beobachter muss nur erkennen, **dass** sich die Ablage
/// geändert hat, nicht was.
///
/// Auf tvOS existiert der Übertragungsdienst nicht — dieser Typ wird dort nie erhöht und bleibt
/// wirkungslos.
@MainActor @Observable
final class PlaylistStagingSignal {
    static let shared = PlaylistStagingSignal()

    private(set) var generation = 0

    private init() {}

    /// Übernimmt den Stand des Koordinators. **Nur aufwärts:** Zwei Rückrufe können sich
    /// überholen, und ein zurückspringender Zähler sähe für einen Beobachter aus wie eine
    /// Änderung, die es nie gab.
    func update(to wert: Int) {
        guard wert > generation else { return }
        generation = wert
    }
}

import Foundation
import Observation

/// **Der Wecker für ruhende Serienseiten** (B-908 P5d, Plan §29.29.2 A, Nutzerentscheid E17, Befund F5).
///
/// `SeriesEpisodeListEpoch` ist die Wahrheit über „Eine Folgenliste wurde gespeichert“ — aber ein prozessweiter Zähler
/// ohne Beobachtung: Eine zweite iPad-Szene oder eine Verdrängung ändert ihn, ohne dass eine ruhende Seite es merkt.
/// Dieses Signal ist nur der Wecker dazu: Die Seite liest `generation` beim Zeichnen mit und wird neu gezeichnet, sobald
/// sie steigt. Verglichen wird **nie** gegen das Signal, sondern gegen den Zähler (`SeriesEpisodeListEpoch.current`) im
/// Stempel der Lesung — das Signal trägt nur eine Zahl, keinen Inhalt, keine Kennung.
///
/// Es steigt genau dann, wenn eine Folgenliste tatsächlich geschrieben wurde: in `SeriesEpisodeListCache.store`,
/// **nach** `SeriesEpisodeListEpoch.bump()` (ein Neuzeichnen sieht damit schon den neuen Zähler). Ein abgelehntes
/// Speichern (jüngerer Auftrag steht) lässt beides unberührt; eine Verdrängung läuft im selben Schreibvorgang und
/// zählt als ein Anstieg.
@MainActor @Observable
public final class SeriesEpisodeListSignal {
    public static let shared = SeriesEpisodeListSignal()

    /// Steigt mit jedem erfolgreich gespeicherten Folgenlisten-Schreibvorgang um eins.
    public private(set) var generation = 0

    init() {}

    func noteStored() {
        generation += 1
    }
}

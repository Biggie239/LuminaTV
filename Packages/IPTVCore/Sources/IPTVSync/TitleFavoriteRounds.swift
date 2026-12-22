import Foundation
import Synchronization

/// **Die Runden der Stern-Geste einer Hülle** (B-908 P5b-2a, Plan §29.17.3, Korrektur B3): Jeder Tipp beginnt synchron
/// eine neue Runde; ein neuerer Tipp und ein Fassungswechsel (`retire`, synchron) entwerten ältere Runden. Das
/// Verlassen der Seite entwertet nicht (Entscheid E2).
///
/// **Verbindlicher Annahmepunkt (B3).** `isCurrent` ist nur ein früher, **nicht verbindlicher** Ausstieg. Verbindlich
/// ist `accept`: Es prüft „jüngste **und** nicht zurückgezogen“ und **merkt die Annahme**, alles unter demselben
/// Mutex wie `begin` und `retire`. Ein Wechsel **vor** der Annahme lehnt ab; ein Wechsel **danach** lässt den bereits
/// angenommenen Schreibvorgang abschließen. Der Aufrufer ruft `accept` als erste Anweisung seines angemeldeten
/// Abschnitts (innerhalb von `performOrderedMutation`).
///
/// Der Mutex wird nie über etwas anderes als diese vier Zeilen gehalten; es gibt keine Uhr.
public final class TitleFavoriteRounds: Sendable {
    /// Eine Runde: nur über `begin` zu bekommen. Sie trägt die Identität ihrer erzeugenden Zelle:
    /// Die erste Runde zweier Hüllen ist nie austauschbar; `isCurrent` und `accept` lehnen jede fremde Runde ab.
    public struct Round: Sendable, Hashable {
        fileprivate let cell: UUID
        fileprivate let number: UInt64
    }

    private struct State {
        /// Die Nummer der jüngsten begonnenen Runde.
        var latest: UInt64 = 0
        /// Alle Runden bis einschließlich dieser Nummer sind zurückgezogen.
        var retiredThrough: UInt64 = 0
        /// Die angenommenen Runden (je Runde höchstens einmal).
        var accepted: Set<UInt64> = []
    }

    private let state = Mutex(State())
    /// Die Identität dieser Zelle; jede von ihr ausgegebene Runde trägt sie.
    private let cell = UUID()

    public init() {}

    /// Beginnt eine Runde: Die bisherigen sind damit nicht mehr die jüngsten.
    public func begin() -> Round {
        state.withLock { state in
            state.latest &+= 1
            return Round(cell: cell, number: state.latest)
        }
    }

    /// Zieht alle bisherigen Runden zurück (Fassungswechsel). Eine danach begonnene Runde gilt wieder.
    public func retire() {
        state.withLock { $0.retiredThrough = $0.latest }
    }

    /// Früher, nicht verbindlicher Test: ob `round` jetzt die jüngste und nicht zurückgezogen ist.
    func isCurrent(_ round: Round) -> Bool {
        state.withLock { isCurrent(round, in: $0) }
    }

    /// **Der verbindliche Annahmepunkt.** Liefert `true` genau einmal je Runde und nur, wenn sie jetzt die jüngste und
    /// nicht zurückgezogen ist; die Annahme wird gemerkt. `false`: nichts annehmen, nichts schreiben.
    func accept(_ round: Round) -> Bool {
        state.withLock { state in
            guard isCurrent(round, in: state), !state.accepted.contains(round.number) else { return false }
            state.accepted.insert(round.number)
            return true
        }
    }

    /// Ob `round` angenommen wurde (Prüfnaht für Tests).
    func wasAccepted(_ round: Round) -> Bool {
        state.withLock { round.cell == cell && $0.accepted.contains(round.number) }
    }

    private func isCurrent(_ round: Round, in state: State) -> Bool {
        round.cell == cell && round.number == state.latest && round.number > state.retiredThrough
    }
}

import Foundation

/// **Die Stelle des Gegenmittels nach einem frühen Halt — eine reine Funktion** (B-930 D2-4b, Plan 4.3, K2, K6).
///
/// Nach dem Anhalten wird die Stelle nie aus VLC gelesen (B7): Die Uhr läuft im Halt weiter (M12: 36/36), jede Probe danach ist
/// um die Haltedauer zu groß. Eingang ist deshalb nur, was **vor** dem Anhalten eingefroren wurde, plus das Ziel eines Sprungs
/// **dieses** Halts.
///
/// Rangfolge:
/// 1. Das Ziel eines Sprungs dieses Halts (F6). Es hat immer Vorrang: Das Gegenmittel nähme sonst den Sprung des Nutzers zurück.
///    Sekunden ohne eigene Länge werden über die Soll-Laufzeit in einen Anteil umgerechnet; geht auch das nicht, gibt es keine Stelle
///    (nie die veraltete eingefrorene Stelle statt des Sprungs).
/// 2. Das eingefrorene Abbild über `RestartPoint.plan` (Sekunden bei eigener Länge, sonst Anteil).
/// 3. Der Laufanfang (`position = 0`) — nur im ersten Lauf (nicht im Neuansatz an einer Stelle ≠ 0) und nur, wenn nichts gespielt
///    wurde oder der Lauf erst kurz lief (K2, U6).
/// 4. Sonst keine Stelle: die Restklasse (U6), das Fortsetzen geht ohne Gegenmittel aus.
public enum HeldLocation {
    /// Bis zu dieser Laufzeit (Sekunden seit Laufbeginn beim Einfrieren) gilt ein Lauf ohne bestätigte Stelle als „kurz“ (K2).
    public static let earlyRunLimit: TimeInterval = 3.0

    public struct Input: Sendable, Equatable {
        /// Ziel eines Sprungs, der in **diesem** Halt ausgelöst wurde (offen, gelandet oder unbestätigt).
        public var seekTarget: RunLocation?
        /// Das beim Anhalten eingefrorene Abbild.
        public var frozen: RestartPoint.Snapshot
        /// Bild- und Tonzuwachs waren beim Einfrieren 0.
        public var nothingPlayed: Bool
        /// Der Lauf ist der erste Lauf des Mediums (kein Neuansatz an einer Stelle).
        public var isFirstRun: Bool
        /// Laufzeit des Laufs beim Einfrieren (Sekunden); `nil`, wenn unbekannt.
        public var runAge: TimeInterval?

        public init(
            seekTarget: RunLocation? = nil, frozen: RestartPoint.Snapshot = .init(), nothingPlayed: Bool = false,
            isFirstRun: Bool = true, runAge: TimeInterval? = nil
        ) {
            self.seekTarget = seekTarget
            self.frozen = frozen
            self.nothingPlayed = nothingPlayed
            self.isFirstRun = isFirstRun
            self.runAge = runAge
        }
    }

    public enum Result: Sendable, Equatable {
        case seconds(TimeInterval)
        case fraction(Double)
        /// `position = 0` mit sofortiger Landung.
        case runStart
        /// Keine Stelle: Restklasse, kein Sprung.
        case none
    }

    public static func resolve(_ input: Input) -> Result {
        if let target = input.seekTarget { return resolve(seekTarget: target, frozen: input.frozen) }
        let plan = RestartPoint.plan(from: input.frozen)
        switch plan.jump {
        case .seconds(let seconds): return .seconds(seconds)
        case .fraction(let fraction): return .fraction(fraction)
        case .none: break
        }
        guard input.isFirstRun else { return .none }
        if input.nothingPlayed { return .runStart }
        if let age = input.runAge, age.isFinite, age >= 0, age < earlyRunLimit { return .runStart }
        return .none
    }

    private static func resolve(seekTarget: RunLocation, frozen: RestartPoint.Snapshot) -> Result {
        guard seekTarget.isValid else { return .none }
        switch seekTarget {
        case .fraction(let value): return .fraction(min(max(value, 0), 1))
        case .seconds(let seconds):
            if let length = frozen.ownLength, length.isFinite, length > 0 { return .seconds(seconds) }
            if let expected = frozen.expectedDuration, expected.isFinite, expected > 0 {
                return .fraction(min(max(seconds / expected, 0), 1))
            }
            return .none
        }
    }
}

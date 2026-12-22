import Foundation

/// Der Countdown vor dem automatischen Folgenwechsel (B-604) — als purer Zustandsautomat,
/// damit die Logik ohne Uhr testbar ist (Muster `PlaybackScrubState`).
///
/// Die View treibt ihn mit Sekundenschritten einer echten Uhr (`ContinuousClock`); geprüft wird
/// hier die Politik: Reihenfolge der Restwerte, genau EIN Feuern, Abbruch ist endgültig. Ein
/// Test, der stattdessen echte 10 Sekunden abwartete, wäre die bekannte Flackerquelle (B-610).
public struct AutoplayCountdownState: Sendable, Equatable {
    /// ~10 s (Produktentscheid 2026-07-30): genug Zeit zum Abbrechen — das Onboarding zeigt genau
    /// dieses Bild —, ohne zäh zu wirken.
    public static let defaultDuration = 10

    public enum Tick: Sendable, Equatable {
        /// Countdown läuft weiter; `remaining` ist der neue Restwert für Ring und Beschriftung.
        case counting(remaining: Int)
        /// Der Countdown ist abgelaufen — jetzt die nächste Folge starten. Feuert genau einmal.
        case fire
        /// Bereits abgebrochen oder gefeuert — der Treiber soll aufhören zu ticken.
        case finished
    }

    public private(set) var remaining: Int
    public private(set) var isCancelled = false
    private var hasFired = false

    public init(duration: Int = Self.defaultDuration) {
        self.remaining = max(1, duration)
    }

    /// Eine Sekunde ist vergangen. Liefert genau einmal `.fire`, danach nur noch `.finished` —
    /// ein doppelter Folgenstart durch einen nachlaufenden Tick ist damit strukturell unmöglich.
    public mutating func tick() -> Tick {
        guard !isCancelled, !hasFired else { return .finished }
        remaining -= 1
        guard remaining <= 0 else { return .counting(remaining: remaining) }
        hasFired = true
        return .fire
    }

    /// Abbruch ist endgültig und idempotent — auch ein Tick, der zeitgleich mit dem Abbruch
    /// unterwegs war, kann danach nicht mehr feuern.
    public mutating func cancel() {
        isCancelled = true
    }
}

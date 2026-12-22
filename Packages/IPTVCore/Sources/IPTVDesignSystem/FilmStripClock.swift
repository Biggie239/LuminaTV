import Foundation

/// Uhr der Filmstreifen im Import- und Quellenwechsel-Vollbild (B-970).
///
/// Die Streifen bewegen sich nicht über eine endlose Animation, sondern über eine Strecke, die diese
/// Uhr aus der Zeit berechnet. So lässt sich die Bewegung anhalten (App im Hintergrund), stetig
/// fortsetzen (keine Sprünge) und weich ausbremsen („Fertig“). Die Strecke ist in Sekunden bei vollem
/// Tempo gemessen; die Ansicht rechnet sie in Punkte um. Reiner Wert ohne Seiteneffekte.
public struct FilmStripClock: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case stopped
        case running(since: TimeInterval)
        /// Tempo fällt linear von 1 auf 0 innerhalb von `duration`.
        case braking(since: TimeInterval, duration: TimeInterval)
    }

    public private(set) var phase: Phase = .stopped
    /// Zurückgelegte Strecke beim letzten Phasenwechsel.
    public private(set) var anchorDistance: TimeInterval = 0
    /// Unterhalb dieses Tempos steht der Streifen (Gleitkomma-Rest).
    private static let restTolerance = 1e-9

    public init() {}

    /// Zurückgelegte Strecke zum Zeitpunkt `time`.
    public func distance(at time: TimeInterval) -> TimeInterval {
        switch phase {
        case .stopped:
            return anchorDistance
        case .running(let since):
            return anchorDistance + max(0, time - since)
        case .braking(let since, let duration):
            let elapsed = min(max(0, time - since), duration)
            // Integral des linear fallenden Tempos: t − t² / (2 · Dauer).
            return anchorDistance + elapsed - elapsed * elapsed / (2 * duration)
        }
    }

    /// Tempo zum Zeitpunkt `time` (1 = volles Tempo).
    public func speed(at time: TimeInterval) -> Double {
        switch phase {
        case .stopped:
            return 0
        case .running:
            return 1
        case .braking(let since, let duration):
            let elapsed = max(0, time - since)
            // Am Ende exakt 0: Gleitkomma-Reste aus Subtraktion und Division zählen nicht als Fahrt.
            let remaining = 1 - elapsed / duration
            return remaining <= Self.restTolerance ? 0 : remaining
        }
    }

    /// Bewegt sich der Streifen zum Zeitpunkt `time` noch?
    public func isMoving(at time: TimeInterval) -> Bool {
        speed(at: time) > 0
    }

    /// Volles Tempo ab `time`, stetig von der aktuellen Strecke aus.
    public mutating func run(at time: TimeInterval) {
        if case .running = phase { return }
        anchorDistance = distance(at: time)
        phase = .running(since: time)
    }

    /// Weich ausbremsen ab `time`. Nur aus voller Fahrt; eine Dauer von 0 hält sofort an.
    public mutating func brake(at time: TimeInterval, duration: TimeInterval) {
        guard case .running = phase else { return }
        anchorDistance = distance(at: time)
        phase = duration > 0 ? .braking(since: time, duration: duration) : .stopped
    }

    /// Sofort anhalten, die Strecke bleibt erhalten.
    public mutating func stop(at time: TimeInterval) {
        anchorDistance = distance(at: time)
        phase = .stopped
    }
}

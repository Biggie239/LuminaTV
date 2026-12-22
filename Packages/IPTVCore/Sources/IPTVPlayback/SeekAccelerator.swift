import Foundation

/// B-582: Spul-Anforderung von der Player-Wurzel an die Controls.
///
/// Bei ausgeblendeten Controls ist der Scrubber nicht fokussiert — die Links/Rechts-Kommandos
/// landen dann an der Screen-Wurzel (Muster B-529, wo dasselbe für die Play/Pause-Taste gilt, weil
/// eine Ansicht mit `opacity 0` aus der Fokus- und Kommandokette fällt). Von dort erreicht die
/// Anforderung die Controls über diesen Wert; die `revision` macht zwei gleiche Eingaben
/// hintereinander unterscheidbar, sonst würde die zweite als „keine Änderung" verschluckt.
public struct PlayerSeekRequest: Sendable, Equatable {
    public let direction: SeekAccelerator.Direction
    public let revision: Int

    public init(direction: SeekAccelerator.Direction, revision: Int) {
        self.direction = direction
        self.revision = revision
    }
}

/// B-582: Gestuftes Spulen. Ein einzelner Spulbefehl springt wie bisher 10 Sekunden; folgen
/// weitere Befehle in dieselbe Richtung schnell genug aufeinander, wächst der Sprung auf 30 und
/// dann 60 Sekunden. Eine Pause oberhalb von `resetDelay` oder ein Richtungswechsel fällt auf die
/// erste Stufe zurück.
///
/// **Warum Kadenz statt „gehalten":** tvOS liefert für die Siri Remote keine Press-Phasen —
/// `.onMoveCommand` meldet nur diskrete Ereignisse ohne Anfang und Ende. Beim Halten der
/// Klickfeld-Kante erzeugt das System Wiederholungen, also mehrere Move-Commands. Diese
/// Zählweise funktioniert deshalb identisch für Halten, wiederholtes Drücken und wiederholtes
/// Wischen — und kommt ohne Eingriff in den fragilen Fokus- und Kommandopfad aus (B-529).
///
/// Der Typ ist bewusst rein und ohne eigene Zeitquelle: Der Aufrufer reicht einen monotonen
/// Zeitstempel herein, damit die Stufenlogik ohne Player und ohne Warten testbar bleibt.
public struct SeekAccelerator: Sendable, Equatable {
    public enum Direction: Sendable, Equatable {
        case backward
        case forward

        /// Vorzeichen für die Sprungweite — `.backward` spult zurück.
        var sign: TimeInterval { self == .forward ? 1 : -1 }
    }

    /// Vom User freigegebene Stufen (B-582): 10, 30, 60 Sekunden.
    public static let defaultSteps: [TimeInterval] = [10, 30, 60]
    /// Ruhepause, nach der die nächste Eingabe wieder auf der ersten Stufe beginnt.
    public static let defaultResetDelay: TimeInterval = 1

    private let steps: [TimeInterval]
    private let resetDelay: TimeInterval
    private var direction: Direction?
    private var stepIndex = 0
    private var lastEventTime: TimeInterval?

    /// Eine leere Stufenliste wäre ein stiller Totalausfall des Spulens — deshalb fällt der
    /// Initializer in diesem Fall auf die Standardstufen zurück, statt später zu rechnen.
    public init(
        steps: [TimeInterval] = SeekAccelerator.defaultSteps,
        resetDelay: TimeInterval = SeekAccelerator.defaultResetDelay
    ) {
        self.steps = steps.isEmpty ? SeekAccelerator.defaultSteps : steps
        self.resetDelay = max(resetDelay, 0)
    }

    /// Aktuelle Sprungweite ohne Vorzeichen — für die Anzeige der aktiven Stufe.
    public var currentStep: TimeInterval {
        steps[min(stepIndex, steps.count - 1)]
    }

    /// Registriert einen Spulbefehl und liefert die vorzeichenbehaftete Sprungweite in Sekunden.
    ///
    /// - Parameter time: Monotoner Zeitstempel in Sekunden (z. B. `ProcessInfo.systemUptime`).
    public mutating func step(direction: Direction, at time: TimeInterval) -> TimeInterval {
        if continuesSeries(direction: direction, at: time) {
            stepIndex = min(stepIndex + 1, steps.count - 1)
        } else {
            stepIndex = 0
        }
        self.direction = direction
        lastEventTime = time
        return currentStep * direction.sign
    }

    /// Setzt die Stufe zurück, ohne zu spulen — etwa wenn die Controls ausblenden oder die
    /// Wiedergabe endet, damit die nächste Eingabe wieder klein anfängt.
    public mutating func reset() {
        direction = nil
        stepIndex = 0
        lastEventTime = nil
    }

    private func continuesSeries(direction: Direction, at time: TimeInterval) -> Bool {
        guard let lastEventTime, self.direction == direction else { return false }
        // Ein rückwärts laufender Zeitstempel darf die Serie nicht künstlich verlängern.
        guard time >= lastEventTime else { return false }
        return time - lastEventTime <= resetDelay
    }
}

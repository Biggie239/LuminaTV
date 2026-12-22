import Foundation

/// **Das Neuansatz-Budget** (B-930 D2-3b, Plan Abschnitt 5, G8, Nutzerentscheid 3). Es liegt im Gate,
/// nicht in der Stillstandswache, und folgt drei Regeln:
/// - **Verbraucht** wird es nur, wenn ein Neuansatz wirklich beginnt (`consume`) — nie durch ein
///   bloßes Beobachten. Ein Öffnungsfehler des Neuansatzes zählt als verbrauchter Versuch.
/// - **Zurückgesetzt** wird es nur bei Fortschritt am Ort **und** einem Ausgabebeleg (Bild oder Ton) —
///   nie allein durch die Uhr (`noteProgress`).
/// - Ein **Nutzersprung** setzt es **nicht** zurück (`noteUserSeek`): Er verschiebt nur die weiteste
///   bestätigte Stelle. Erst bestätigter Fortschritt danach setzt zurück.
///
/// Der Deckel ist `PlaybackStallWatch.maxRecoveriesWithoutProgress`; dieselbe Zahl gilt für
/// Neuansätze nach einem Lauf-Ende (Nutzerentscheid U1).
public struct RetryBudget: Sendable, Equatable {
    public static let maxAttempts = PlaybackStallWatch.maxRecoveriesWithoutProgress

    public private(set) var used = 0
    public private(set) var furthest: RunLocation?

    public init() {}

    public var isExhausted: Bool { used >= Self.maxAttempts }

    /// Beginnt ein Neuansatz? `false`, wenn der Deckel erreicht ist (dann beginnt keiner).
    public mutating func consume() -> Bool {
        guard !isExhausted else { return false }
        used += 1
        return true
    }

    /// Bestätigter Stand mit Ausgabebeleg seit der letzten Ablesung.
    /// - Returns: `true`, wenn das Budget zurückgesetzt wurde.
    @discardableResult
    public mutating func noteProgress(location: RunLocation, outputGrew: Bool) -> Bool {
        guard location.isValid else { return false }
        // Erste Stelle oder Wechsel der Art (Sekunden ↔ Anteil): nur merken, nichts vergleichbar.
        guard let reference = furthest, sameKind(location, reference) else {
            furthest = location
            return false
        }
        guard location.isBeyond(reference) else { return false }
        furthest = location
        guard outputGrew else { return false }
        used = 0
        return true
    }

    /// Ein Nutzersprung: die weiteste Stelle gilt ab dem Ziel neu; das Budget bleibt.
    public mutating func noteUserSeek(to target: RunLocation) {
        guard target.isValid else { return }
        furthest = target
    }

    /// Neuer Titel oder Replay: alles vergessen.
    public mutating func reset() {
        self = RetryBudget()
    }

    private func sameKind(_ lhs: RunLocation, _ rhs: RunLocation) -> Bool {
        switch (lhs, rhs) {
        case (.seconds, .seconds), (.fraction, .fraction): true
        default: false
        }
    }
}

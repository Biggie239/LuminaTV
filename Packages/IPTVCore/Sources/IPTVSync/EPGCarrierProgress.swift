import Foundation

/// Ein Ereignis eines getragenen Laufs, vom Koordinator an den Träger gemeldet (Plan §26.14 Punkt 6): Der Lauf mit
/// dieser Kennung hat `count` Sendungen geschrieben; `isFinished` heißt: Er ist zu Ende (gleich wie).
public struct EPGCarriedRunEvent: Sendable, Equatable {
    public let runID: UUID
    public let count: Int
    public let isFinished: Bool

    public init(runID: UUID, count: Int, isFinished: Bool) {
        self.runID = runID
        self.count = count
        self.isFinished = isFinished
    }
}

/// **Fortschritt des Systemauftrags** (Plan §26.4 „Anzeige“, §26.14 Punkt 6): reine Rechnung ohne Zeitbezug.
///
/// Je getragenem Lauf zählen 100 Einheiten: 5 beim Start, bei einer externen Quelle eine mit der Sendungszahl wachsende
/// Abbildung bis höchstens 90, 100 am Ende. Die Gesamtzahl der Ziele ist nicht bekannt (der Durchlauf plant vor jedem
/// Ziel neu). **Restabstand-Rechnung**: Jeder Lauf schließt höchstens den Anteil `weight` des *noch
/// offenen Rests*; der Anteil ist `1 − Π(1 − weight · Einheiten/100)` über alle Läufe. Er steigt mit **jedem** Schritt jedes
/// Laufs streng, ein hinzukommender Lauf senkt ihn nie (kein Plateau nach dem ersten fertigen Lauf), er hängt nicht von der
/// Reihenfolge ab und erreicht vor dem Abschluss nie 100 %. Der Höchststand ist nur das Sicherheitsnetz gegen verspätete
/// Stände. Angezeigt wird nur die Sendungszahl, nie ein Quellenname.
public struct EPGCarrierProgress: Sendable, Equatable {
    /// Die feste Skala, die das System sieht (`totalUnitCount`); sie wächst nie.
    public static let totalUnits: Int64 = 1_000
    /// Solange kein Abschluss vorliegt, bleibt die Anzeige knapp unter voll.
    private static let ceilingUnits: Int64 = 990
    /// Der Anteil des offenen Rests, den ein fertiger Lauf schließt. 0,3: Auch dreizehn fertige Quellen bleiben unter der Decke.
    private static let weight = 0.3

    private struct Run: Sendable, Equatable {
        var count = 0
        var isFinished = false

        /// Einheiten dieses Laufs von 100.
        var units: Double {
            if isFinished { return 100 }
            // 5 beim Start; die Abbildung ist streng wachsend und bleibt unter 90.
            return 5 + 85 * Double(count) / (Double(count) + 20_000)
        }
    }

    private var runs: [UUID: Run] = [:]
    /// Der Höchststand; fällt nie.
    public private(set) var completedUnits: Int64 = 0

    public init() {}

    /// Alle bisher gemeldeten Sendungen der getragenen Läufe.
    public var programmesLoaded: Int { runs.values.reduce(0) { $0 + $1.count } }

    public var totalUnits: Int64 { Self.totalUnits }

    /// Nimmt ein Ereignis auf. Ein Lauf behält seinen höchsten Stand; weder ein hinzukommender Lauf noch ein verspäteter Stand senkt den Anteil.
    /// - Returns: `true`, wenn sich Anteil oder Sendungszahl geändert haben.
    @discardableResult
    public mutating func apply(_ event: EPGCarriedRunEvent) -> Bool {
        let before = self
        var run = runs[event.runID] ?? Run()
        run.count = max(run.count, event.count)
        run.isFinished = run.isFinished || event.isFinished
        runs[event.runID] = run
        let remaining = runs.values.reduce(1.0) { $0 * (1 - Self.weight * $1.units / 100) }
        let units = min(Self.ceilingUnits, Int64((1 - remaining) * Double(Self.totalUnits)))
        completedUnits = max(completedUnits, units)
        return self != before
    }
}

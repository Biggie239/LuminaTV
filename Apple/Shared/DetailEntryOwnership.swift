import Synchronization

/// **Wem der Einstieg gerade gehört** (B-908 P5b-3b, Plan §29.24 D2): Die äußere Hülle einer Detailseite (`MovieDetailEntry`,
/// `SeriesDetailEntry`, `M3USeriesDetailEntry`) überlebt den Wechsel auf einen anderen Einstieg; ihre innere Ansicht wird
/// über `.id` ersetzt. Eine Stern-Aktion der **ersetzten** inneren Hülle hat ihre eigene Zelle von Runden und ihre eigene
/// Besuchsnummer und könnte sonst eine neue, gültige Runde eröffnen. Darum meldet die äußere Hülle bei jeder Auswertung
/// den Einstieg von jetzt (`claim`) und gibt der inneren dessen Generation mit; die innere fragt vor `begin()` (`holds`),
/// ob ihre Generation noch die von jetzt ist.
///
/// Das entwertet **nur neue** Aktionen. Ein bereits erteilter Tipp schließt ab (Entscheid E2): Der Einstiegswechsel
/// zieht keine Runde zurück.
final class DetailEntryOwnership: Sendable {
    /// Der Einstieg von jetzt samt seiner **Generation**. Die Generation steigt bei jedem Wechsel des Einstiegs, auch bei der
    /// Rückkehr zu einem früheren (A→B→A): Eine Aktion der ersten A-Hülle trägt eine alte Generation und lebt nicht wieder auf.
    private let current = Mutex<(entryID: String, generation: UInt64)?>(nil)

    init() {}

    /// Die äußere Hülle meldet den Einstieg von jetzt und bekommt seine Generation (idempotent für denselben Einstieg).
    @discardableResult
    func claim(_ entryID: String) -> UInt64 {
        current.withLock { state in
            if let state, state.entryID == entryID { return state.generation }
            let next = (state?.generation ?? 0) &+ 1
            state = (entryID, next)
            return next
        }
    }

    /// Ob `generation` noch die Generation des Einstiegs von jetzt ist.
    func holds(_ generation: UInt64) -> Bool {
        current.withLock { $0?.generation == generation }
    }
}

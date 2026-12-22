import Foundation
import OSLog

/// **Messpunkte des Titelstands** (B-908 P4b, Plan §25.4/E3): Intervalle für Instruments, nur in Debug-Builds und ohne
/// Titel, Kennungen oder Positionen. Im Release ist jeder Aufruf leer.
///
/// - `TitleStandRead`: der Leser (Fassungsklammer, Fortschrittsabruf, Auswertung).
/// - `TitleStandPage`: Seite offen → Standlauf erledigt (Knopf bereit; dazu kommt der eigene Fortschrittsabruf).
/// - `TitleStartDecision`: erstes `.playing` → Startentscheidung abgeschlossen (Sprung, Rückfall, kein Stand oder
///   verworfen); die Sprunglandung selbst ist der Beleg der Engine und wird getrennt gemessen.
public enum TitleStandSignpost {
    public struct Interval {
        #if DEBUG
        fileprivate let name: StaticString
        fileprivate let state: OSSignpostIntervalState
        #endif
    }

    #if DEBUG
    private static let signposter = OSSignposter(subsystem: "de.lokalwerk.iptv", category: "TitleStand")
    #endif

    public static func begin(_ name: StaticString) -> Interval {
        #if DEBUG
        return Interval(name: name, state: signposter.beginInterval(name, id: signposter.makeSignpostID()))
        #else
        return Interval()
        #endif
    }

    public static func end(_ interval: Interval) {
        #if DEBUG
        signposter.endInterval(interval.name, interval.state)
        #endif
    }
}

import Foundation
import os
import IPTVModels

/// Was das System über den Netzpfad meldet — **roh, vor jeder Ableitung** (B-683).
///
/// Die Spur kannte bisher nur das Ergebnis: `net=unrestricted`. Am 2026-08-08 stand genau das im
/// Protokoll, während das iPhone nachweislich über 5G lief und kein WLAN aktiv war. Aus einer
/// abgeleiteten Klasse lässt sich aber nicht ablesen, **warum** sie so ausfiel — ob das System
/// etwas anderes meldet, als die Statusleiste zeigt, oder ob die Ableitung falsch ist.
///
/// **B-683 ist entschieden:** Die Ableitung bewertet bewusst den Kostencharakter (`isExpensive`)
/// statt des Anschlusstyps. Apples Pfad kann mehrere mögliche Schnittstellen nennen; daraus folgt
/// nicht, über welche die Bytes tatsächlich fließen. Ein persönlicher Hotspot ist teuer und
/// trotzdem WLAN, Ethernet über einen Adapter dagegen unbeschränkt. Die Rohwerte bleiben in der
/// Spur, damit künftige Netzbefunde diese Begriffe nicht wieder vermischen.
public struct DownloadPathFacts: Sendable, Equatable {
    public let satisfied: Bool
    public let expensive: Bool
    public let constrained: Bool
    public let cellular: Bool
    public let wifi: Bool
    public let wired: Bool
    public let other: Bool

    public init(
        satisfied: Bool, expensive: Bool, constrained: Bool,
        cellular: Bool, wifi: Bool, wired: Bool, other: Bool
    ) {
        self.satisfied = satisfied
        self.expensive = expensive
        self.constrained = constrained
        self.cellular = cellular
        self.wifi = wifi
        self.wired = wired
        self.other = other
    }
}

/// Protokolliert Pfadmeldungen — aber **nur, wenn sich etwas geändert hat**.
///
/// Der Grund ist gemessen, nicht befürchtet: Im Leerlauf trafen Pfadmeldungen alle paar Sekunden
/// ein (B-681). Ungefiltert wäre das eine Dauerzeile über die gesamte Laufzeit der App — und
/// Diagnosecode erbt das Produktivbudget.
///
/// Die Unterdrückung sitzt **hier**, im Paket, und nicht an der Aufrufstelle im App-Target: Dort
/// gibt es kein Test-Target, und eine Regel, die niemand prüfen kann, ist nach der nächsten
/// Änderung stillschweigend keine mehr.
public final class DownloadPathDiagnostics: Sendable {
    private struct Observation: Equatable {
        let facts: DownloadPathFacts
        let derived: DownloadNetworkClass
    }

    private let last = OSAllocatedUnfairLock<Observation?>(initialState: nil)

    public init() {}

    /// Nimmt eine Pfadmeldung entgegen und schreibt sie, falls sie neu ist.
    ///
    /// **Der Rückgabewert ist die Nachbedingung, nicht ein Nebenprodukt:** Ob eine Meldung neu
    /// war, ist das Einzige an dieser Funktion, was sich prüfen lässt — die Protokollausgabe
    /// selbst ist es nicht (Lehre aus B-679).
    @discardableResult
    public func observe(_ facts: DownloadPathFacts, derived: DownloadNetworkClass) -> Bool {
        let observation = Observation(facts: facts, derived: derived)
        let isNew = last.withLock { stored -> Bool in
            guard stored != observation else { return false }
            stored = observation
            return true
        }
        guard isNew else { return false }
        downloadDiagnosticsLogger.info(
            """
            dl-path derived=\(derived.rawValue, privacy: .public) \
            satisfied=\(facts.satisfied, privacy: .public) \
            expensive=\(facts.expensive, privacy: .public) \
            constrained=\(facts.constrained, privacy: .public) \
            cellular=\(facts.cellular, privacy: .public) \
            wifi=\(facts.wifi, privacy: .public) \
            wired=\(facts.wired, privacy: .public) \
            other=\(facts.other, privacy: .public)
            """
        )
        return true
    }
}

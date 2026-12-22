import Foundation
import IPTVModels
import IPTVSync

// Die Fristen der Zugangs-Wache (B-859) — eigener Dateischnitt nach dem Muster von
// `DownloadPolicy+ProgressStall.swift`, weil `DownloadPolicy.swift` mit ihnen über die
// Zeilengrenze liefe.

extension DownloadPolicy {

    /// Wie lange ein Transfer **nach seinem ersten Byte** stillstehen darf, bevor die Zeile wegen
    /// „Zugang anderswo genutzt" zurückgestellt wird (B-859).
    ///
    /// **Eine Abwägung, keine Messung** (Nutzerentscheid 2026-11-02): Auf einem unbeschränkten Netz
    /// ist Stillstand selten ein Netzproblem, und 20 Sekunden sind lang genug für einen kurzen
    /// Aussetzer und kurz genug, dass der Teilstand noch bei uns liegt, bevor der Anbieter ihn
    /// kappt. Auf dem teuren Pfad gilt dieselbe Minute wie bei `progressStallTimeout` (B-735) —
    /// dort ist ein zäher, aber lebender Transfer der Normalfall, und ein Fehlurteil kostet einen
    /// Fortsetzungsblock samt Nutzereingriff.
    ///
    /// `nil` offline: Ohne Netz ist Stillstand kein Hinweis auf einen fremd belegten Zugang.
    static func contentionStallTimeout(on networkClass: DownloadNetworkClass) -> TimeInterval? {
        switch networkClass {
        case .unrestricted: 20
        case .expensive: 60
        case .offline: nil
        }
    }

    /// **Wache und Abbruch-Erkennung gelten nur bei Verbindungsgrenze 1** (B-859, Nutzerentscheid
    /// 2026-11-03). Bei mehreren Verbindungen oder unbekannter Grenze wäre „Stillstand nach dem
    /// ersten Byte" ein gewöhnliches Netzproblem, das iOS früher selbst wiederholt hat — die
    /// Wache machte daraus eine Regression. Beide Stellen fragen deshalb dieselbe Regel.
    static func contentionApplies(to limit: ConnectionLimit) -> Bool {
        limit.singleAccount != nil
    }
}

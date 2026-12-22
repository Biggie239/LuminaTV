import Foundation
import IPTVModels

/// **Die eine Schalterstelle der Verbraucher** (B-905 PR 5d, Plan §23.6, §23.11).
///
/// Liste, Player, Raster, Beschreibung, Quellensignal und Logos prüfen bei offenem Freigabeschalter
/// zusätzlich Veröffentlichungsepoche und Lesefassung (B7 bis B11). Bei geschlossenem Schalter liest
/// und schreibt jeder Verbraucher wie auf `release/2.0`: Dieser Baustein liefert dann immer
/// `epoch == 0` und `token(_:) == nil`, ein Vergleich ist also in jedem Fall gleich — ohne dass ein
/// Verbraucher den Schalter selbst kennen muss.
///
/// - `epoch`: die beim Fragen zu erfassende Veröffentlichungsepoche (`ProgrammeGenerationEvents.epoch`).
/// - `token(_:)`: die Lesefassung, an die eine Antwort gebunden wird; `nil` bei geschlossenem Schalter.
/// - `isEnforced`: ob der offene Weg gilt (nur dafür, einen eigenen Weg zu wählen, etwa den Seitenleser).
///
/// Tests bauen sich einen offenen Wächter mit eigener Epochenquelle; in der App gilt immer `current`.
public struct EPGConsumerGuard: Sendable {
    public let isEnforced: Bool
    private let epochSource: @Sendable () -> UInt64

    /// Der Wächter der App: folgt dem Freigabeschalter (`EPGSourcesReleaseGate`, die einzige Stelle).
    public static let current = EPGConsumerGuard(isEnforced: EPGSourcesReleaseGate.isOfferedInThisBuild)

    public init(
        isEnforced: Bool,
        epochSource: @escaping @Sendable () -> UInt64 = { ProgrammeGenerationEvents.epoch }
    ) {
        self.isEnforced = isEnforced
        self.epochSource = epochSource
    }

    /// Die aktuelle Veröffentlichungsepoche; geschlossen immer 0.
    public var epoch: UInt64 { isEnforced ? epochSource() : 0 }

    /// Die Lesefassung als Vergleichswert; geschlossen immer `nil` (kein Verbraucher vergleicht dann etwas).
    public func token(_ version: EPGReadVersion?) -> EPGReadVersion? { isEnforced ? version : nil }
}

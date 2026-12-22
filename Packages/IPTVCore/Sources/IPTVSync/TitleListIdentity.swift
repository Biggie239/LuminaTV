import Foundation
import IPTVModels

/// **Die Identität eines Titels in einer Liste** (B-908 P6-1, Plan §30.b A): (Quelle, Art, Titel-Kennung).
/// Zwei Karten mit gleicher Identität sind dieselbe Sache in verschiedenen Fassungen; die Liste zeigt nur eine.
///
/// **Die Kennung ist nie leer.** Eine leere Kennung heißt „keine Kennung“ und gehört in keine Menge als
/// Schlüssel; der Initialisierer lehnt sie deshalb ab (`nil`). Die Identität entsteht nie aus der rohen
/// `titleKey` einer Katalogzeile, sondern über `TitleListAnchors` (Plan Grundsatz 4).
public struct TitleListIdentity: Hashable, Sendable {
    public let sourceID: UUID
    public let kind: ChannelKind
    public let titleKey: String

    /// `nil` bei leerer Kennung.
    public init?(sourceID: UUID, kind: ChannelKind, titleKey: String) {
        guard !titleKey.isEmpty else { return nil }
        self.sourceID = sourceID
        self.kind = kind
        self.titleKey = titleKey
    }
}

/// **Die Betriebsart einer Liste** (B-908 P6-1): Wird gebündelt oder gilt der heutige Weg? Sie wird **einmal je
/// Lauf** beim Auslöser gelesen und reist mit (Plan Grundsatz 3); eine Fläche liest Tor und Schalter nie ein
/// zweites Mal.
public struct TitleListMode: Sendable, Equatable {
    /// Lese-Tor offen **und** Nutzerschalter an — beide aus derselben Lesung.
    public let isGrouping: Bool
    /// Der Torzustand dieser Lesung samt Generation (Debug-Öffner), für Aufgabenschlüssel der Flächen.
    public let gate: TitleGroupingReadGate.Snapshot

    public init(isGrouping: Bool, gate: TitleGroupingReadGate.Snapshot) {
        self.isGrouping = isGrouping
        self.gate = gate
    }

    /// Tor und Nutzerschalter, jeweils genau einmal gelesen.
    public static var current: TitleListMode { current(defaults: .standard) }

    /// Mit einspritzbaren `UserDefaults` (Tests).
    static func current(defaults: UserDefaults) -> TitleListMode {
        let gate = TitleGroupingReadGate.snapshot
        let userEnabled = TitleGroupingUserSetting.isEnabled(in: defaults)
        return TitleListMode(isGrouping: gate.isOpen && userEnabled, gate: gate)
    }
}

/// **Die Bündelungsregel der Listen**, rein: je Identität bleibt die erste Karte, eine Karte ohne Identität
/// (`nil`) bleibt immer — sie ist eine eigene Karte auf dem Basisweg und verbraucht keine Identität.
public enum TitleListBundling {
    /// Die Indizes der Karten, die bleiben, in der Reihenfolge der Eingabe.
    public static func keptIndices(of identities: [TitleListIdentity?]) -> [Int] {
        var seen = Set<TitleListIdentity>()
        var kept: [Int] = []
        for (index, identity) in identities.enumerated() {
            if let identity, !seen.insert(identity).inserted { continue }
            kept.append(index)
        }
        return kept
    }
}

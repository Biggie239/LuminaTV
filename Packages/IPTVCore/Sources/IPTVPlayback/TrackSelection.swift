import Foundation

/// Welche Spur gerade gewählt ist — mit drei verschiedenen Antworten statt eines Sonderwerts
/// (B-930 D1).
///
/// **Der Fehler, den das verhindert:** VLCKit 3 meldet „keine Spur" als Index −1, und derselbe
/// Wert hieß „Untertitel aus", „keine Tonspur bekannt" und „Spur noch nicht erschienen". Wer −1
/// weiterreichte oder auf `>= 0` prüfte, behandelte die Spur mit dem Index 0 und die Abschaltung
/// ungleich — und eine Zeichenketten-Kennung hat keinen Sonderwert −1 mehr.
public enum TrackSelection: Sendable, Equatable, Hashable {
    /// Der Player kennt (noch) keine gewählte Spur — bei Ton heißt das: keine Tonspur bekannt oder
    /// noch nicht erschienen. Nie eine Aufforderung, etwas abzuschalten.
    case unknown
    /// Ausdrücklich abgeschaltet (Untertitel „Aus").
    case off
    /// Eine bestimmte Spur.
    case track(String)

    /// Die Kennung der gewählten Spur, sonst `nil`.
    public var trackID: String? {
        if case .track(let id) = self { return id }
        return nil
    }

    // MARK: - Grenze zu Playern mit Index (VLCKit 3)

    /// Der Index-Wert, der bei VLCKit 3 für „keine Spur gewählt" steht.
    public static let noPlayerIndex: Int32 = -1

    /// **Die eine Übersetzungsstelle** Index → Kennung (zusammen mit `playerIndex` für den Rückweg).
    /// Nur der Sonderwert −1 heißt „keine Spur" (wie bisher); jeder andere Index, auch ein
    /// negativer wie −5, ist eine wählbare Spur und läuft unverändert hin und zurück. Was −1
    /// bedeutet, sagt der Aufrufer: bei Untertiteln `.off`, bei Ton `.unknown`. Index 0 ist eine
    /// echte Spur.
    public init(playerIndex: Int32, noneMeans none: TrackSelection) {
        self = playerIndex == Self.noPlayerIndex ? none : .track(Self.trackID(forPlayerIndex: playerIndex))
    }

    /// Kennung einer Spur mit diesem Index — auch die Spurliste des Adapters nimmt diesen Weg.
    public static func trackID(forPlayerIndex index: Int32) -> String {
        String(index)
    }

    /// Der Index, den ein Player mit Zahlen-Index dafür bekommt. `nil` bei `.unknown` (nichts zu
    /// setzen) und bei einer Kennung, die keine Zahl ist.
    public var playerIndex: Int32? {
        switch self {
        case .unknown: nil
        case .off: Self.noPlayerIndex
        case .track(let id): Int32(id)
        }
    }
}

import Foundation

/// Konstanten des Präsenz-Protokolls (B-860).
public enum PresenceProtocol {
    /// Älteste Version, die wir noch deuten. Version 1 trug eine Sammel-Startzeit je Beanspruchung;
    /// sie wird verworfen (nichts war veröffentlicht, Kompatibilität nicht nötig).
    public static let minimumVersion = 2

    /// Aktuelle Protokollversion. Sie steht in der Nutzlast, im Umschlag der Nachrichten und in den
    /// zusätzlichen authentifizierten Daten der Versiegelung. Ein Gerät mit älterer App verwirft
    /// höhere Versionen, statt sie falsch zu deuten.
    public static let currentVersion = 2

    /// Gültigkeit einer Meldung in Sekunden. Erneuert wird alle 2 Minuten, nach 5 gilt sie als erloschen.
    public static let validity: TimeInterval = 300
}

/// Zufällige, gerätelokale Kennung einer Installation. Hängt nicht an Hardware oder Apple-ID.
public struct PresenceDeviceID: Hashable, Sendable, Codable, Comparable, CustomStringConvertible {
    public let rawValue: UUID

    public init(_ rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }

    public var description: String { rawValue.uuidString }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(UUID.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    /// Feste, vom Gerät unabhängige Ordnung (Textform), damit beide Seiten bei Gleichstand
    /// dieselbe Entscheidung treffen.
    public static func < (lhs: PresenceDeviceID, rhs: PresenceDeviceID) -> Bool {
        lhs.rawValue.uuidString < rhs.rawValue.uuidString
    }
}

/// Eine Beanspruchung von Anbieterzugängen: welche Konten (als undurchsichtiger Abdruck, nie
/// Klartext) seit wann.
///
/// **Die Startzeit gehört zum Konto** (Protokollversion 2, Nutzerentscheid 3. Nov. 2026): Die Vorfahrt
/// (`PresencePrecedence`) wird je Konto entschieden. Hielte die Meldung nur eine Sammelzeit, rechnete
/// der Absender lokal mit anderen Werten als der Empfänger — zwei Geräte könnten auf demselben Konto
/// beide weiterspielen.
public struct PresenceClaim: Hashable, Sendable, Codable {
    public var startedAtByAccount: [String: Date]

    public var accounts: Set<String> { Set(startedAtByAccount.keys) }

    public init(startedAtByAccount: [String: Date]) {
        self.startedAtByAccount = startedAtByAccount
    }

    /// Alle Konten mit derselben Startzeit (ein Download-Claim hat genau ein Konto).
    public init(accounts: Set<String>, startedAt: Date) {
        startedAtByAccount = Dictionary(uniqueKeysWithValues: accounts.map { ($0, startedAt) })
    }

    public func startedAt(for account: String) -> Date? {
        startedAtByAccount[account]
    }
}

/// Was ein Gerät gerade tut.
///
/// **Gestalt:** zwei unabhängige, optionale Beanspruchungen statt einer Aufzählung mit einem Fall je
/// Tätigkeit. Ein iPad kann auf Konto A einen Film spielen und gleichzeitig auf Konto B laden; eine
/// Aufzählung `.playing | .downloading` könnte das nur über einen dritten Mischfall ausdrücken und
/// würde bei jeder Erweiterung kombinatorisch wachsen. Jede Beanspruchung trägt ihre eigene
/// Startzeit, weil die Vorfahrt (siehe `PresencePrecedence`) an der Startzeit der Wiedergabe hängt.
public struct PresenceActivity: Hashable, Sendable, Codable {
    public var playback: PresenceClaim?
    public var download: PresenceClaim?

    public init(playback: PresenceClaim? = nil, download: PresenceClaim? = nil) {
        self.playback = playback
        self.download = download
    }

    public static let idle = PresenceActivity()

    public static func playing(accounts: Set<String>, startedAt: Date) -> PresenceActivity {
        PresenceActivity(playback: PresenceClaim(accounts: accounts, startedAt: startedAt))
    }

    public static func downloading(accounts: Set<String>, startedAt: Date) -> PresenceActivity {
        PresenceActivity(download: PresenceClaim(accounts: accounts, startedAt: startedAt))
    }

    public var isIdle: Bool { playback == nil && download == nil }
}

/// Inhalt einer Präsenzmeldung. Wird nur versiegelt verlassen.
public struct PresencePayload: Hashable, Sendable, Codable {
    public var deviceID: PresenceDeviceID
    /// Anzeigename, heute der Modellname („iPhone“, „iPad“, „Apple TV“).
    public var deviceName: String
    public var activity: PresenceActivity
    /// Fortlaufende Ausgabenummer des **Absenders**, bei jedem Zustandswechsel und jeder Erneuerung
    /// neu (siehe `PresenceRevisionClock`). Nur innerhalb desselben Absenders vergleichbar. Sie
    /// bestimmt die Reihenfolge der Meldungen eines Geräts, nicht deren Verfall.
    public var revision: UInt64
    public var protocolVersion: Int

    public init(
        deviceID: PresenceDeviceID,
        deviceName: String,
        activity: PresenceActivity,
        revision: UInt64,
        protocolVersion: Int = PresenceProtocol.currentVersion
    ) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.activity = activity
        self.revision = revision
        self.protocolVersion = protocolVersion
    }
}

/// Ergebnis der Versionsprüfung einer Nutzlast gegen die Version ihres Umschlags. Zentral, damit
/// Cloud-Pfad (`openPresence`) und LAN-Codec dieselbe Regel anwenden.
enum PresenceVersionCheck: Equatable {
    case ok
    /// Nutzlast stammt aus einer neueren Protokollversion, als wir verstehen.
    case unsupported(Int)
    /// Version kleiner als 1.
    case invalid(Int)
    /// Version in der Nutzlast weicht von der des Umschlags ab.
    case mismatch(outer: Int, inner: Int)

    static func validate(inner: Int, outer: Int) -> PresenceVersionCheck {
        if inner < 1 { return .invalid(inner) }
        if inner > PresenceProtocol.currentVersion { return .unsupported(inner) }
        if inner != outer { return .mismatch(outer: outer, inner: inner) }
        return .ok
    }
}

import Foundation

/// Die gerätelokale Sperrliste (B-876, ADR 0010). Sie liegt später im selben Schlüsselbund-Dienst
/// wie die PIN; dieser Typ kennt nur das Format.
///
/// Gesperrte Kategorien tragen dieselbe Schlüsselform wie die Ausblendung (`HiddenGroupKey`),
/// damit Suche und Listen beides in einer Mengenprüfung abdecken.
public struct ContentLockList: Codable, Sendable, Equatable {
    public static let currentVersion = 1
    /// Obergrenze über alle drei Mengen zusammen — hält den Schlüsselbund-Eintrag klein.
    public static let maxEntries = 1_000

    public let version: Int
    /// Vom Klassifizierer erkannte Erwachsenen-Kategorien sperren (ab Werk an).
    public let locksRecognizedAdult: Bool
    /// Die Einstellungen sperren (ab Werk an).
    public let locksSettings: Bool
    public let lockedGroups: Set<HiddenGroupKey>
    /// Erkannte Kategorien, die der Erwachsene ausdrücklich freigegeben hat. Gilt nur gegen die
    /// Erkennung, nie gegen `lockedGroups`.
    public let exemptGroups: Set<HiddenGroupKey>
    public let lockedChannels: Set<LockedChannelKey>

    /// `nil`, wenn die Mengen zusammen mehr als `maxEntries` Einträge hätten.
    public init?(
        locksRecognizedAdult: Bool = true,
        locksSettings: Bool = true,
        lockedGroups: Set<HiddenGroupKey> = [],
        exemptGroups: Set<HiddenGroupKey> = [],
        lockedChannels: Set<LockedChannelKey> = []
    ) {
        guard lockedGroups.count + exemptGroups.count + lockedChannels.count <= Self.maxEntries else {
            return nil
        }
        self.version = Self.currentVersion
        self.locksRecognizedAdult = locksRecognizedAdult
        self.locksSettings = locksSettings
        self.lockedGroups = lockedGroups
        self.exemptGroups = exemptGroups
        self.lockedChannels = lockedChannels
    }

    public var entryCount: Int { lockedGroups.count + exemptGroups.count + lockedChannels.count }

    // MARK: - Codable

    private enum CodingKeys: String, CodingKey {
        case version, locksRecognizedAdult, locksSettings, lockedGroups, exemptGroups, lockedChannels
    }

    /// Dekodiert nur die aktuelle Fassung und den Deckel; alles andere wirft. Den Umgang mit
    /// fremden Fassungen regelt `decode(_:)`, damit sie nie als „leere Liste" durchrutschen.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .version)
        guard version == Self.currentVersion else {
            throw DecodingError.dataCorruptedError(
                forKey: .version, in: container, debugDescription: "Unbekannte Fassung"
            )
        }
        let groups = try container.decode(Set<HiddenGroupKey>.self, forKey: .lockedGroups)
        let exempt = try container.decode(Set<HiddenGroupKey>.self, forKey: .exemptGroups)
        let channels = try container.decode(Set<LockedChannelKey>.self, forKey: .lockedChannels)
        guard groups.count + exempt.count + channels.count <= Self.maxEntries else {
            throw DecodingError.dataCorruptedError(
                forKey: .lockedGroups, in: container, debugDescription: "Mehr als \(Self.maxEntries) Einträge"
            )
        }
        self.version = version
        self.locksRecognizedAdult = try container.decode(Bool.self, forKey: .locksRecognizedAdult)
        self.locksSettings = try container.decode(Bool.self, forKey: .locksSettings)
        self.lockedGroups = groups
        self.exemptGroups = exempt
        self.lockedChannels = channels
    }

    // MARK: - Lesen aus dem Speicher

    public enum DecodeResult: Sendable, Equatable {
        case list(ContentLockList)
        /// Von einem neueren Build geschrieben. Darf **nie überschrieben** werden; bis ein
        /// Erwachsener entsperrt, gilt „alles gesperrt".
        case unknownVersion(Int)
        /// Kein gültiges JSON, Deckel überschritten oder Felder fehlen. Gilt wie
        /// `unknownVersion` als „alles gesperrt", darf aber neu aufgebaut werden.
        case unreadable

        /// Ob ein Schreibvorgang den gelesenen Stand ersetzen darf.
        public var isSafeToOverwrite: Bool {
            if case .unknownVersion = self { return false }
            return true
        }
    }

    private struct VersionProbe: Decodable { let version: Int }

    public static func decode(_ data: Data) -> DecodeResult {
        let decoder = JSONDecoder()
        guard let probe = try? decoder.decode(VersionProbe.self, from: data) else { return .unreadable }
        guard probe.version == currentVersion else { return .unknownVersion(probe.version) }
        guard let list = try? decoder.decode(ContentLockList.self, from: data) else { return .unreadable }
        return .list(list)
    }

    public func encoded() throws -> Data {
        try JSONEncoder().encode(self)
    }
}

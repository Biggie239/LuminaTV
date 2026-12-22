import CryptoKit
import Foundation
import IPTVPresence

// MARK: - Der CloudKit-Port der Präsenz (B-860, ADR 0008)
//
// Acht Operationen auf der Zone `Presence` der privaten Datenbank — ohne einen einzigen
// CloudKit-Typ. Der Änderungstoken ist opakes `Data` (archivierter `CKServerChangeToken`), damit
// der Präsenz-Dienst und seine Tests CloudKit-frei bleiben. Die Live-Implementierung steht allein in
// `CloudKitPresenceZoneClient.swift`.

/// Der gemeinsame Zufallsschlüssel, wie er auf dem Server liegt.
public struct PresenceKeyRecord: Sendable, Equatable {
    /// Genau 32 Byte (ChaChaPoly).
    public let keyData: Data

    public init(keyData: Data) {
        self.keyData = keyData
    }

    /// Aus den Schlüsselbytes abgeleitet, nie aus einem Feld des Servers: Eine abweichende
    /// Behauptung des Servers kann so keinen falschen Schlüssel als „denselben“ ausgeben.
    public var keyID: String { PresenceKeyID.make(for: SymmetricKey(data: keyData)) }

    public var isWellFormed: Bool { keyData.count == 32 }
}

public enum PresenceKeySaveOutcome: Sendable, Equatable {
    case saved
    /// Der Server hat inzwischen einen Schlüssel (`serverRecordChanged`) — der gilt.
    case serverHas(PresenceKeyRecord)
}

/// Ein fremder (oder eigener) `DevicePresence`-Record.
public struct PresenceCloudRecord: Sendable, Equatable {
    /// Record-Name = Textform der Gerätekennung.
    public let name: String
    public let sealed: SealedPresence
    /// Serverzeit der letzten Änderung (`modificationDate`) — Grundlage des Verfalls.
    public let serverModified: Date

    public init(name: String, sealed: SealedPresence, serverModified: Date) {
        self.name = name
        self.sealed = sealed
        self.serverModified = serverModified
    }
}

/// Eine Charge des Änderungsabrufs.
public struct PresenceChangeBatch: Sendable, Equatable {
    public let records: [PresenceCloudRecord]
    public let deletedNames: [String]
    /// Opaker Token für den nächsten Abruf.
    public let token: Data?
    public let moreComing: Bool

    public init(records: [PresenceCloudRecord], deletedNames: [String] = [], token: Data?, moreComing: Bool = false) {
        self.records = records
        self.deletedNames = deletedNames
        self.token = token
        self.moreComing = moreComing
    }
}

/// Fehlerklassen, auf die der Dienst unterschiedlich reagiert. Nie mit Text von CloudKit: Der
/// Zahlencode genügt (und kann strukturell keine Adresse oder Kennung tragen, ADR 0002).
public enum PresenceCloudError: Error, Equatable, Sendable {
    /// Die Zone gibt es nicht (Cloud-Reset eines anderen Geräts, erster Start).
    case zoneNotFound
    /// Der Änderungstoken ist verfallen: Vollabruf ab `nil`.
    case changeTokenExpired
    /// Kein (nutzbares) iCloud-Konto.
    case notAuthenticated
    /// Vorübergehend (Netz, Drosselung): der nächste Anlass versucht es erneut.
    case transient(retryAfter: TimeInterval?)
    case permanent(code: Int)
}

public protocol PresenceZoneClient: Sendable {
    /// Legt die Zone an (idempotent).
    func ensureZone() async throws
    /// Legt das Datenbank-Abo an (idempotent).
    func ensureSubscription() async throws
    /// `nil`: Es gibt keinen Schlüssel auf dem Server. Eine fehlende Zone ist `zoneNotFound`.
    func fetchKey() async throws -> PresenceKeyRecord?
    /// Speichert den Schlüssel nur, wenn der Server keinen hat (`ifServerRecordUnchanged`).
    func saveKeyIfAbsent(_ key: PresenceKeyRecord) async throws -> PresenceKeySaveOutcome
    func fetchChanges(since token: Data?) async throws -> PresenceChangeBatch
    /// Schreibt den eigenen Record (letzter Schreiber gewinnt).
    func saveDevicePresence(name: String, sealed: SealedPresence) async throws
    func deleteRecords(names: [String]) async throws
    /// Löscht die ganze Zone — nur der Cloud-Reset.
    func deleteZone() async throws
}

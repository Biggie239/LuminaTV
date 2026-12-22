import CloudKit
import Foundation
import IPTVPresence
import IPTVSync

/// Die Live-Implementierung des Präsenz-Ports (B-860, ADR 0008): **die einzige Datei dieses Moduls
/// mit CloudKit-Typen.** Direkter `CKDatabase`-Zugriff ist ausschließlich in der Zone `Presence` der
/// privaten Datenbank erlaubt; jede weitere Zone oder jeder weitere Record-Typ braucht einen neuen ADR.
///
/// Record-Typen (vor jedem TestFlight-/App-Store-Upload per „Deploy Schema Changes“ nach
/// Production):
/// - `PresenceKey`: ein Record, fester Name; Felder `keyID` (String) und `keyData` (Bytes, 32).
/// - `DevicePresence`: ein Record je Gerät (Name = Gerätekennung); Felder `keyID`, `version`,
///   `payload` (ChaChaPoly „combined“). Inhalt nur versiegelt; Klartext sind `keyID`, `version` und
///   die vom Server geführte Änderungszeit.
///
/// **Nicht paket-testbar** (kein CloudKit im Testlauf) — die Verdrahtung prüft allein die Geräteabnahme.
/// Alle Fehler verlassen die Datei als `PresenceCloudError` mit Zahlencode, nie mit CloudKit-Text.
public final class CloudKitPresenceZoneClient: PresenceZoneClient, @unchecked Sendable {
    static let zoneName = "Presence"
    static let subscriptionID = "presence-changes"
    static let keyRecordType = "PresenceKey"
    static let presenceRecordType = "DevicePresence"
    static let keyRecordName = "presence-key"

    // `CKDatabase` ist nicht als `Sendable` ausgewiesen; es sind `let`-Referenzen auf threadsichere
    // Systemobjekte, daher `@unchecked Sendable` an genau dieser Klasse.
    private let database: CKDatabase
    private let zoneID: CKRecordZone.ID

    public init(containerID: String = ModelContainerFactory.cloudKitContainerID) {
        database = CKContainer(identifier: containerID).privateCloudDatabase
        zoneID = CKRecordZone.ID(zoneName: Self.zoneName, ownerName: CKCurrentUserDefaultName)
    }

    // MARK: - Zone und Abo

    public func ensureZone() async throws {
        do {
            let result = try await database.modifyRecordZones(saving: [CKRecordZone(zoneID: zoneID)], deleting: [])
            if case .failure(let error)? = result.saveResults[zoneID] { throw error }
        } catch {
            throw Self.map(error)
        }
    }

    public func ensureSubscription() async throws {
        let subscription = CKDatabaseSubscription(subscriptionID: Self.subscriptionID)
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true
        subscription.notificationInfo = info
        do {
            let result = try await database.modifySubscriptions(saving: [subscription], deleting: [])
            if case .failure(let error)? = result.saveResults[Self.subscriptionID] { throw error }
        } catch {
            throw Self.map(error)
        }
    }

    public func deleteZone() async throws {
        do {
            let result = try await database.modifyRecordZones(saving: [], deleting: [zoneID])
            if case .failure(let error)? = result.deleteResults[zoneID] { throw error }
        } catch {
            throw Self.map(error)
        }
    }

    // MARK: - Schlüssel

    private var keyRecordID: CKRecord.ID {
        CKRecord.ID(recordName: Self.keyRecordName, zoneID: zoneID)
    }

    public func fetchKey() async throws -> PresenceKeyRecord? {
        do {
            let record = try await database.record(for: keyRecordID)
            return Self.keyRecord(from: record)
        } catch let error as CKError where error.code == .unknownItem {
            return nil
        } catch {
            throw Self.map(error)
        }
    }

    public func saveKeyIfAbsent(_ key: PresenceKeyRecord) async throws -> PresenceKeySaveOutcome {
        // Ein frischer Record ohne Änderungs-Tag: Existiert serverseitig schon einer, lehnt
        // `.ifServerRecordUnchanged` ab (`serverRecordChanged`) und liefert den Serverstand.
        let record = CKRecord(recordType: Self.keyRecordType, recordID: keyRecordID)
        record["keyID"] = key.keyID as CKRecordValue
        record["keyData"] = key.keyData as CKRecordValue
        do {
            let result = try await database.modifyRecords(
                saving: [record], deleting: [], savePolicy: .ifServerRecordUnchanged
            )
            switch result.saveResults[keyRecordID] {
            case .failure(let error)?: throw error
            default: return .saved
            }
        } catch let error as CKError where error.code == .serverRecordChanged {
            guard let server = error.serverRecord, let existing = Self.keyRecord(from: server) else {
                throw PresenceCloudError.permanent(code: error.code.rawValue)
            }
            return .serverHas(existing)
        } catch {
            throw Self.map(error)
        }
    }

    private static func keyRecord(from record: CKRecord) -> PresenceKeyRecord? {
        guard let data = record["keyData"] as? Data else { return nil }
        return PresenceKeyRecord(keyData: data)
    }

    // MARK: - Präsenz

    public func saveDevicePresence(name: String, sealed: SealedPresence) async throws {
        let record = CKRecord(
            recordType: Self.presenceRecordType, recordID: CKRecord.ID(recordName: name, zoneID: zoneID)
        )
        record["keyID"] = sealed.keyID as CKRecordValue
        record["version"] = sealed.version as CKRecordValue
        record["payload"] = sealed.combined as CKRecordValue
        do {
            // Der eigene Record, letzter Schreiber gewinnt (kein Konflikt mit anderen Geräten möglich).
            let result = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys)
            if case .failure(let error)? = result.saveResults[record.recordID] { throw error }
        } catch {
            throw Self.map(error)
        }
    }

    public func deleteRecords(names: [String]) async throws {
        guard !names.isEmpty else { return }
        do {
            let ids = names.map { CKRecord.ID(recordName: $0, zoneID: zoneID) }
            let result = try await database.modifyRecords(saving: [], deleting: ids)
            for case .failure(let error) in result.deleteResults.values {
                // Ein schon gelöschter Record ist kein Fehler.
                if (error as? CKError)?.code == .unknownItem { continue }
                throw error
            }
        } catch {
            throw Self.map(error)
        }
    }

    public func fetchChanges(since token: Data?) async throws -> PresenceChangeBatch {
        do {
            let result = try await database.recordZoneChanges(inZoneWith: zoneID, since: Self.unarchive(token))
            var records: [PresenceCloudRecord] = []
            for case .success(let modification) in result.modificationResultsByID.values {
                let record = modification.record
                guard record.recordType == Self.presenceRecordType,
                      let keyID = record["keyID"] as? String,
                      let version = record["version"] as? Int,
                      let payload = record["payload"] as? Data else { continue }
                records.append(PresenceCloudRecord(
                    name: record.recordID.recordName,
                    sealed: SealedPresence(version: version, keyID: keyID, combined: payload),
                    serverModified: record.modificationDate ?? .distantPast
                ))
            }
            return PresenceChangeBatch(
                records: records,
                deletedNames: result.deletions.map(\.recordID.recordName),
                token: Self.archive(result.changeToken),
                moreComing: result.moreComing
            )
        } catch {
            throw Self.map(error)
        }
    }

    // MARK: - Push

    /// Ob eine Fernbenachrichtigung eine Datenbank-Nachricht der privaten Datenbank ist (Spike-Befund
    /// 2026-11-03: Änderungen in `Presence` kommen unter dem Abo des SwiftData-Spiegels an, also zählt
    /// **jede** solche Nachricht als Anlass zum Nachlesen). Hier und nicht im App-Delegate, damit
    /// CloudKit nur in dieser Datei vorkommt. Liest nichts aus der Nachricht heraus, was geloggt würde.
    public static func isDatabaseNotification(_ userInfo: [AnyHashable: Any]) -> Bool {
        CKNotification(fromRemoteNotificationDictionary: userInfo) is CKDatabaseNotification
    }

    // MARK: - Token und Fehler

    private static func archive(_ token: CKServerChangeToken) -> Data? {
        try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true)
    }

    private static func unarchive(_ data: Data?) -> CKServerChangeToken? {
        guard let data else { return nil }
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: data)
    }

    static func map(_ error: any Error) -> PresenceCloudError {
        if let known = error as? PresenceCloudError { return known }
        guard let ckError = error as? CKError else { return .transient(retryAfter: nil) }
        switch ckError.code {
        case .zoneNotFound, .userDeletedZone:
            return .zoneNotFound
        case .changeTokenExpired:
            return .changeTokenExpired
        case .notAuthenticated:
            return .notAuthenticated
        case .accountTemporarilyUnavailable, .networkUnavailable, .networkFailure, .serviceUnavailable,
             .requestRateLimited, .zoneBusy, .serverResponseLost, .operationCancelled:
            return .transient(retryAfter: ckError.retryAfterSeconds)
        case .partialFailure:
            if let first = ckError.partialErrorsByItemID?.values.first { return map(first) }
            return .permanent(code: ckError.code.rawValue)
        default:
            return .permanent(code: ckError.code.rawValue)
        }
    }
}

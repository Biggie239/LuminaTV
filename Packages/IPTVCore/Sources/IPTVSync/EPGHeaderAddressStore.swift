import Foundation
import IPTVModels

/// Kontoname der gemerkten Kopf-Adresse einer Playlist im Schlüsselbund (B-905 PR 5a, E8 b).
///
/// `epg-header.<playlistID>` — Inhalt ist ein `EPGHeaderAddressRecord`. Das Präfix beginnt bewusst
/// weder mit `epg.` noch mit `epg-pending.`: Kopf-Adressen sind keine Quellen und gehören nicht ins
/// Fassungsschema (`EPGAddressAccount`); die Präfix-Löschung einer Quelle und die Aufzählung der
/// Fassungen treffen sie nie, und sie werden nie für eine Fassung gehalten.
enum EPGHeaderAddressAccount {
    static let prefix = "epg-header."

    static func account(sourceID: UUID) -> String { "\(prefix)\(sourceID.uuidString)" }
}

/// Was im Konto steht: der rohe `url-tvg`-Wert **und der Abdruck der Playlist**, zu der er gehört.
///
/// Der Abdruck (SHA-256 der Playlist-Adresse, `ImportMapping.stableDigest`) ist nicht umkehrbar; die
/// Adresse selbst steht nie hier. Die Erneuerung liest den Kopf nur, wenn der Abdruck zur **aktuellen**
/// Playlist-Adresse passt — ein Adresswechsel ohne neuen Vollimport macht den Kopf unbrauchbar.
/// Ein leerer `rawValue` ist der Grabstein: „kein Kopf bestätigt“.
struct EPGHeaderAddressRecord: Codable, Equatable, Sendable {
    var version = 1
    var playlistDigest: String
    var rawValue: String
}

/// Die gemerkte Kopf-Adresse je Playlist — **nur auf diesem Gerät** (Plan §7.1, E8 b).
///
/// Die Adresse ist ein Geheimnis wie die Playlist-Adresse (Plan §8 Nr. 2, 5): nie in SwiftData, nie
/// im Protokoll, nie synchronisiert, nie in einem Backup auf einem anderen Gerät (`…ThisDeviceOnly`).
public protocol EPGHeaderAddressStoring: Sendable {
    /// Merkt den rohen Kopfwert einer Playlist samt Playlist-Abdruck; ein vorhandener wird überschrieben.
    /// Ein leerer Kopfwert schreibt den Grabstein.
    func remember(sourceID: UUID, playlistDigest: String, rawValue: String) throws
    /// Der gemerkte Kopfwert — nur, wenn er zu diesem Playlist-Abdruck gehört und kein Grabstein ist.
    func recall(sourceID: UUID, playlistDigest: String) throws -> String?
    /// Entfernt den gemerkten Kopfwert; ein fehlender gilt als Erfolg.
    func forget(sourceID: UUID) throws
}

/// Reset-sicherer Speicher der Kopf-Adressen über einer `EPGAddressAccountStoring`-Ablage.
public struct EPGHeaderAddressStore: EPGHeaderAddressStoring {
    private let backend: any EPGAddressAccountStoring

    public init(backend: any EPGAddressAccountStoring) {
        self.backend = backend
    }

    /// Auf **allen** Plattformen gerätelokal (`kSecAttrSynchronizable = false`): Eine Playlist eines
    /// anderen Geräts hat hier keine Kopf-Adresse, bis dieses Gerät selbst importiert.
    public static func live() -> EPGHeaderAddressStore {
        EPGHeaderAddressStore(backend: KeychainEPGAddressAccounts(synchronizable: false))
    }

    public func remember(sourceID: UUID, playlistDigest: String, rawValue: String) throws {
        try ResetGate.allowOrThrow()
        let account = EPGHeaderAddressAccount.account(sourceID: sourceID)
        let record = EPGHeaderAddressRecord(playlistDigest: playlistDigest, rawValue: rawValue)
        try backend.write(account: account, data: try JSONEncoder().encode(record), local: true)
        // Nachprüfung (Plan §8 Nr. 13): Hat ein Reset inzwischen gesperrt, entfernt der Schreiber seine
        // eigene Zeile wieder.
        do {
            try ResetGate.allowOrThrow()
        } catch {
            do { try backend.remove(account: account) } catch { logQuietFailure(error, "epg-header-recheck-remove") }
            throw error
        }
    }

    public func recall(sourceID: UUID, playlistDigest: String) throws -> String? {
        let data: Data
        do {
            data = try backend.read(account: EPGHeaderAddressAccount.account(sourceID: sourceID))
        } catch KeychainCredentialStoreError.notFound {
            return nil
        }
        guard let record = try? JSONDecoder().decode(EPGHeaderAddressRecord.self, from: data) else {
            throw EPGAddressStoreError.unreadable
        }
        guard record.playlistDigest == playlistDigest, !record.rawValue.isEmpty else { return nil }
        return record.rawValue
    }

    public func forget(sourceID: UUID) throws {
        try backend.remove(account: EPGHeaderAddressAccount.account(sourceID: sourceID))
    }
}

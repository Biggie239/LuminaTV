import Foundation
import Security

/// Reset-Marker im Schlüsselbund — der tvOS-Weg (B-738).
///
/// Application Support existiert auf der Apple TV in diesem Container nicht
/// (`NSCocoaErrorDomain 513`). Schlüsselbund und Preferences sind dort die
/// sanktionierten beständigen Orte; Preferences können einen Fehlschlag nicht
/// melden, der Schlüsselbund schon (`OSStatus`).
///
/// **Restlücke, nicht in der Oberfläche:** Räumt tvOS bei Speicherdruck den ganzen
/// App-Container ab, sind Bestand und Marker gemeinsam weg. Das ist konsistent
/// „kein Bestand, kein Reset". Schlüsselbund-Items können eine Neuinstallation
/// überleben; ein liegengebliebener laufender Marker löst dann einen Resume auf
/// leerem Bestand aus — der läuft idempotent durch.
public struct KeychainAppResetStateStore: AppResetStateStoring, Sendable {
    /// Ein Literal, eine Stelle — derselbe Name wie der iOS-Ordner, anderer Speicher.
    /// Muss disjunkt bleiben zu `KeychainServiceWideDeletion.productionService`
    /// (den der Reset leert) und zum Installations-Service.
    public static let productionService = FileAppResetStateStore.directoryName
    public static let productionAccount = "state"

    private let installID: String
    private let service: String
    private let account: String

    public init(
        installID: String,
        service: String = productionService,
        account: String = productionAccount
    ) {
        self.installID = installID
        self.service = service
        self.account = account
    }

    /// Schlüsselbund-Fehler als `NSError` mit `NSOSStatusErrorDomain`, damit
    /// `AppResetError.sanitizedIdentity` den Zahlencode weiterreicht.
    public struct StoreError: Error, Equatable, CustomNSError {
        public let status: OSStatus

        public init(status: OSStatus) {
            self.status = status
        }

        public static var errorDomain: String { NSOSStatusErrorDomain }
        public var errorCode: Int { Int(status) }
    }

    public func load() throws -> AppResetPersistedState {
        var query = Self.baseQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return .idle }
        guard status == errSecSuccess, let data = item as? Data else {
            throw StoreError(status: status)
        }
        let decoded = try JSONDecoder().decode(AppResetPersistedState.self, from: data)
        guard decoded.installID == installID else { return .idle }
        return decoded
    }

    public func save(_ state: AppResetPersistedState) throws {
        var stamped = state
        stamped.installID = installID
        let data = try JSONEncoder().encode(stamped)
        let query = Self.baseQuery(service: service, account: account)
        let update = SecItemUpdate(
            query as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw StoreError(status: update) }

        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let added = SecItemAdd(add as CFDictionary, nil)
        guard added == errSecSuccess else { throw StoreError(status: added) }
    }

    public func clear() throws {
        let status = SecItemDelete(Self.baseQuery(service: service, account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw StoreError(status: status)
        }
    }

    /// Blick ohne Installations-Kennung — dieselbe Semantik wie
    /// `FileAppResetStateStore.peekFile(at:)`.
    public static func peek(
        service: String = productionService,
        account: String = productionAccount
    ) -> FileAppResetStateStore.MarkerFilePeek {
        var query = baseQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return .missing }
        guard status == errSecSuccess, let data = item as? Data else { return .unreadable }
        do {
            let decoded = try JSONDecoder().decode(AppResetPersistedState.self, from: data)
            return decoded.isRunning ? .running : .notRunning
        } catch {
            return .unreadable
        }
    }

    public static func peekProduction() -> FileAppResetStateStore.MarkerFilePeek {
        peek()
    }

    private static func baseQuery(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false
        ]
    }
}

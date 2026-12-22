import Foundation
import Security
import Synchronization

/// Schlüsselbund-Speicher für Jugendschutz-PIN, Fehlversuchszähler und Sperrliste (B-876).
///
/// - **Eigener Dienst** `de.lokalwerk.iptv.parentalcontrol`, getrennt vom Zugangsdaten-Dienst
///   (den der Reset service-weit leert) und vom Installations-Dienst. Seine Löschung hängt allein
///   am Reset-Schritt `.deleteParentalControl`.
/// - **Gerätelokal:** `kSecAttrSynchronizable = false` in **jeder** Abfrage. Die Lesbarkeit
///   (`AfterFirstUnlockThisDeviceOnly`) steht nur beim Anlegen, nie in einer Abfrage — sonst
///   fände die Abfrage Einträge anderer Lesbarkeit nicht (Hausstil `InstallIdentity`).
/// - **Ersetzen per `SecItemUpdate`**, damit ein Eintrag nie kurz fehlt. Angelegt wird nur, wenn
///   er nicht gefunden wurde.
/// - **Fail-closed:** Ein Fehlerstatus oder beschädigter Inhalt ist `.unreadable`, nie `.notFound`.
/// - Protokolliert nichts: PIN und Prüfwerte tauchen in keiner Ausgabe auf.
///
/// **Nebenläufigkeit, ehrlich benannt.** Prüfen (unbekannte Fassung?) und Schreiben der Sperrliste
/// sind im Schlüsselbund zwei Aufrufe, keine Transaktion. In diesem Prozess serialisiert eine
/// **prozessweite Sperre** (`writeLock`, ein statisches `Mutex`) beide Schritte über alle
/// Instanzen und Dienste hinweg; ein Akteur oder eine Einzelinstanz reichte nicht, weil
/// Aufrufer auch eigene Instanzen bauen (Tests, Reset-Port) und die Methoden synchron bleiben
/// sollen. Prozessübergreifend gilt das **nicht**: Geschrieben wird dieser Dienst nur vom
/// App-Prozess (belegt per Suche: weder Top-Shelf-Erweiterung noch ein anderes Ziel referenziert
/// ihn). Für einen hypothetischen zweiten Schreiber wird die Fassung unmittelbar vor dem
/// Ersetzen und beim `errSecDuplicateItem` erneut gelesen — das verengt das Fenster, schließt es
/// aber nicht.
public struct KeychainParentalControlStore: ParentalControlStoring {
    public static let productionService = "de.lokalwerk.iptv.parentalcontrol"
    static let pinAccount = "pin"
    static let attemptsAccount = "attempts"
    static let lockListAccount = "locklist"

    /// Ein Mutex für alle Dienste: Schreibzugriffe sind selten und kurz, eine Sperre je Dienst
    /// brächte nur ein Wörterbuch ohne Nutzen.
    private static let writeLock = Mutex(())

    /// Nur für Tests: Haken zwischen den Schritten eines Schreibvorgangs, an denen ein zweiter
    /// Schreiber dazwischenfahren könnte. Ab Werk leer.
    struct TestHooks: Sendable {
        /// Nach der ersten Fassungsprüfung, vor der zweiten und dem Ersetzen.
        var afterVersionCheck: @Sendable () -> Void = {}
        /// Nach „nicht gefunden" beim Ersetzen, vor dem Anlegen.
        var beforeAdd: @Sendable () -> Void = {}
    }

    private let service: String
    private let hooks: TestHooks

    public init(service: String = productionService) {
        self.init(service: service, hooks: TestHooks())
    }

    init(service: String, hooks: TestHooks) {
        self.service = service
        self.hooks = hooks
    }

    // MARK: - PIN-Datensatz

    public func loadPINRecord() -> ParentalStoreRead<PINRecord> {
        decodedRead(account: Self.pinAccount, as: PINRecord.self)
    }

    public func savePINRecord(_ record: PINRecord) throws {
        try write(try encode(record), account: Self.pinAccount)
    }

    public func deletePINRecord() throws {
        let status = SecItemDelete(Self.query(service: service, account: Self.pinAccount) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ParentalControlStoreError.keychain(status: status)
        }
    }

    // MARK: - Fehlversuche

    public func loadAttemptState() -> ParentalStoreRead<PINAttemptState> {
        decodedRead(account: Self.attemptsAccount, as: PINAttemptState.self)
    }

    public func saveAttemptState(_ state: PINAttemptState) throws {
        try write(try encode(state), account: Self.attemptsAccount)
    }

    public func clearAttemptState() throws {
        let status = SecItemDelete(Self.query(service: service, account: Self.attemptsAccount) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ParentalControlStoreError.keychain(status: status)
        }
    }

    // MARK: - Sperrliste

    public func loadLockList() -> ParentalLockListRead {
        switch readRaw(account: Self.lockListAccount) {
        case .notFound: return .notFound
        case .failure: return .unreadable
        case .data(let data):
            switch ContentLockList.decode(data) {
            case .list(let list): return .found(list)
            case .unknownVersion(let version): return .unknownVersion(version)
            case .unreadable: return .unreadable
            }
        }
    }

    public func saveLockList(_ list: ContentLockList) throws {
        let data: Data
        do { data = try list.encoded() } catch { throw ParentalControlStoreError.encodingFailed }
        try Self.writeLock.withLock { _ in
            // Erst lesen: Eine unbekannte Fassung oder ein nicht eindeutiger Schlüsselbund-Stand
            // darf nie überschrieben werden.
            try ensureLockListOverwritable()
            hooks.afterVersionCheck()
            try write(data, account: Self.lockListAccount, beforeReplace: ensureLockListOverwritable)
        }
    }

    private func ensureLockListOverwritable() throws {
        switch readRaw(account: Self.lockListAccount) {
        case .failure(let status):
            throw ParentalControlStoreError.keychain(status: status)
        case .notFound:
            return
        case .data(let existing):
            guard ContentLockList.decode(existing).isSafeToOverwrite else {
                throw ParentalControlStoreError.refusedToOverwrite
            }
        }
    }

    // MARK: - Schlüsselbund

    private enum RawRead {
        case data(Data)
        case notFound
        case failure(OSStatus)
    }

    private func readRaw(account: String) -> RawRead {
        var query = Self.query(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return .notFound }
        guard status == errSecSuccess, let data = item as? Data else { return .failure(status) }
        return .data(data)
    }

    private func decodedRead<Value: Decodable & Sendable & Equatable>(
        account: String, as type: Value.Type
    ) -> ParentalStoreRead<Value> {
        switch readRaw(account: account) {
        case .notFound: return .notFound
        case .failure: return .unreadable
        case .data(let data):
            guard let value = try? JSONDecoder().decode(type, from: data) else { return .unreadable }
            return .found(value)
        }
    }

    private func encode<Value: Encodable>(_ value: Value) throws -> Data {
        do { return try JSONEncoder().encode(value) } catch { throw ParentalControlStoreError.encodingFailed }
    }

    /// Ersetzt per `SecItemUpdate`; angelegt wird nur bei `errSecItemNotFound`. `beforeReplace`
    /// läuft unmittelbar vor jedem Ersetzen — auch im `errSecDuplicateItem`-Zweig, wo zwischen
    /// „nicht gefunden" und Anlegen ein anderer Schreiber einen Eintrag angelegt hat: Der wird
    /// erneut geprüft statt blind ersetzt.
    private func write(
        _ data: Data, account: String, beforeReplace: () throws -> Void = {}
    ) throws {
        let query = Self.query(service: service, account: account)
        let attributes = [kSecValueData as String: data] as CFDictionary
        try beforeReplace()
        let update = SecItemUpdate(query as CFDictionary, attributes)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw ParentalControlStoreError.keychain(status: update) }

        hooks.beforeAdd()
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let added = SecItemAdd(add as CFDictionary, nil)
        if added == errSecSuccess { return }
        guard added == errSecDuplicateItem else { throw ParentalControlStoreError.keychain(status: added) }
        try beforeReplace()
        let retry = SecItemUpdate(query as CFDictionary, attributes)
        guard retry == errSecSuccess else { throw ParentalControlStoreError.keychain(status: retry) }
    }

    /// Dienstweite Abfrage ohne Konto für Löschen und Zählen beim Reset. **Gerätelokal wie jede
    /// andere Abfrage** (`kSecAttrSynchronizable = false`, ADR 0010), ohne Zugriffsstufen-Filter.
    /// Bewusst nicht `KeychainServiceWideDeletion` (dessen Abfrage trägt `…Any`).
    static func serviceQuery(service: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: false
        ]
    }

    /// Leert den Dienst. Ein leerer Dienst ist Erfolg.
    static func deleteAllItems(service: String) throws {
        let status = SecItemDelete(serviceQuery(service: service) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ParentalControlStoreError.keychain(status: status)
        }
    }

    /// Ob noch ein Eintrag im Dienst steht (0 oder 1 genügt für die Nachbedingung).
    static func remainingItemCount(service: String) throws -> Int {
        var query = serviceQuery(service: service)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnAttributes as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return 0 }
        guard status == errSecSuccess else { throw ParentalControlStoreError.keychain(status: status) }
        return 1
    }

    /// Jede Abfrage — Lesen, Ersetzen, Löschen — trägt `kSecAttrSynchronizable = false`.
    static func query(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false
        ]
    }
}

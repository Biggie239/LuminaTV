import Foundation
import Security
import IPTVModels

public enum EPGAddressStoreError: Error, Equatable, Sendable {
    /// In eine bestehende Fassung wird nie geschrieben (Plan §3.3).
    case versionExists
    /// Überschreiben einer Fassung ist nur dem Apple TV erlaubt (gerätelokal).
    case localOverwriteNotAllowed
    case unreadable
}

/// Die Ablage unter den Konten: Schlüsselbund in Produktion, Speicher in den Paket-Tests.
public protocol EPGAddressAccountStoring: Sendable {
    /// **Legt ein Konto nur neu an** (atomar, ein Aufruf): Gibt es das Konto schon, wirft die Operation
    /// `EPGAddressStoreError.versionExists` und lässt den Inhalt unverändert. Der Weg jeder neuen Fassung.
    func create(account: String, data: Data) throws
    /// Schreibt oder **ersetzt** ein Konto. Nur für den gerätelokalen Überschreibweg des Apple TV und
    /// für die Vermerke. `local`: nie synchronisieren.
    func write(account: String, data: Data, local: Bool) throws
    func read(account: String) throws -> Data
    /// Entfernt ein Konto; ein fehlendes gilt als Erfolg.
    func remove(account: String) throws
    /// Alle Konten des Dienstes, lokal und synchronisiert.
    func accounts() throws -> [String]
}

/// Ob eine Fassung im Schlüsselbund steht — dreiwertig, weil „nicht lesbar“ etwas anderes ist als
/// „nicht da“: Nur ein bestätigtes Fehlen erlaubt, einen Aufräumvermerk zu löschen.
public enum EPGAddressVersionState: Sendable, Equatable {
    case present
    case absent
    case unreadable
}

/// Die Adressfassungen der EPG-Quellen (B-905, Plan §3.3, E15).
public protocol EPGAddressStoring: Sendable {
    /// Legt eine **neue** Fassung an. Eine bestehende wird nie überschrieben.
    @discardableResult
    func save(entryID: UUID, address: String, version: UUID) throws -> UUID
    func load(entryID: UUID, version: UUID) throws -> String
    /// Bestätigter Zustand einer Fassung; ein Lesefehler heißt `.unreadable`, nie `.absent`.
    func versionState(entryID: UUID, version: UUID) -> EPGAddressVersionState
    func versions(entryID: UUID) throws -> [UUID]
    func delete(entryID: UUID, version: UUID) throws
    /// Löscht alle Fassungen einer Quelle über das Präfix `epg.<entryID>.`.
    func deleteAll(entryID: UUID) throws
    /// Löscht in **einer** Aufzählung die Fassungen aller genannten Quellen; andere bleiben.
    @discardableResult
    func purgeVersions(ofEntries entryIDs: Set<UUID>) throws -> Int
    /// Wie `purgeVersions(ofEntries:)`, aber **jede einzelne Löschung läuft in `guarded`** (B-905 PR 5c): Der
    /// Aufrufer führt sie dort als angemeldeten Schreibblock aus (`ActivityQuiesce.performGuardedWrite`) — Prüfung
    /// und Löschung im selben synchronen Abschnitt, und ein Reset wartet auf die gerade laufende Löschung. Wirft
    /// `guarded`, endet das Löschen dort; der Rest bleibt für den nächsten Durchlauf. Weiterhin höchstens **eine**
    /// Aufzählung.
    @discardableResult
    func purgeVersions(ofEntries entryIDs: Set<UUID>, guarded: (() throws -> Void) throws -> Void) throws -> Int
    func markPending(entryID: UUID, version: UUID) throws
    func clearPending(entryID: UUID, version: UUID) throws
    func pendingWrites() throws -> [(entryID: UUID, version: UUID)]
}

/// **Überschreiben einer bestehenden Fassung** (nur Apple TV, gerätelokal). Bewusst **nicht** Teil
/// des öffentlichen `EPGAddressStoring`: Es ändert die geltende Adresse einer Quelle,
/// ohne dass eine Zeile entsteht, und darf deshalb nur über `EPGAddressChange` laufen, der vorher den
/// laufenden Auftrag ungültig macht. Eine **neue** Fassung (`save`) ist dagegen unschädlich: Sie gilt
/// erst mit ihrer `address`-Zeile, und die entsteht nur über denselben Eingang.
protocol EPGLocalAddressOverwriting: EPGAddressStoring {
    func saveLocal(entryID: UUID, version: UUID, address: String) throws
}

public extension EPGAddressStoring {
    /// Vorgabe für Ablagen ohne eigene Umsetzung (Attrappen): einmal prüfen, dann wie `purgeVersions(ofEntries:)`.
    @discardableResult
    func purgeVersions(ofEntries entryIDs: Set<UUID>, guarded: (() throws -> Void) throws -> Void) throws -> Int {
        try guarded {}
        return try purgeVersions(ofEntries: entryIDs)
    }

    @discardableResult
    func save(entryID: UUID, address: String) throws -> UUID {
        try save(entryID: entryID, address: address, version: UUID())
    }
}

/// Reset-sicherer Speicher der Fassungen über einer `EPGAddressAccountStoring`-Ablage.
public struct EPGAddressStore: EPGAddressStoring, EPGLocalAddressOverwriting {
    private let backend: any EPGAddressAccountStoring
    /// Nur das Apple TV darf lokal überschreiben (gerätelokaler Schlüsselbund). Lesbar, damit der
    /// Nachzug der Übernahme weiß, ob er überhaupt laufen darf.
    let allowsLocalOverwrite: Bool

    public init(backend: any EPGAddressAccountStoring, allowsLocalOverwrite: Bool = false) {
        self.backend = backend
        self.allowsLocalOverwrite = allowsLocalOverwrite
    }

    /// **Die Konfiguration je Plattform** (B-905 PR 7a, §25 P-13, AT-6): iOS/iPadOS synchronisierbar (iCloud-Schlüsselbund), Apple TV
    /// rein gerätelokal (B-517) und als einziges mit dem Recht, unter eine geltende Fassung zu überschreiben. Der Parameter statt
    /// `#if` macht beide Zweige am echten Schlüsselbund prüfbar; `live()` wählt ihn genau einmal.
    public static func make(
        appleTV: Bool, service: String = KeychainServiceWideDeletion.productionService
    ) -> EPGAddressStore {
        EPGAddressStore(
            backend: KeychainEPGAddressAccounts(service: service, synchronizable: !appleTV),
            allowsLocalOverwrite: appleTV
        )
    }

    /// Der Produktionsweg. Die Plattformwahl steht **hier** und nur hier (Strukturbeleg: `git grep "os(tvOS)"` in dieser Datei).
    public static func live() -> EPGAddressStore {
#if os(tvOS)
        make(appleTV: true)
#else
        make(appleTV: false)
#endif
    }

    @discardableResult
    public func save(entryID: UUID, address: String, version: UUID) throws -> UUID {
        try ResetGate.allowOrThrow()
        let account = EPGAddressAccount.version(entryID: entryID, version: version)
        // Ein einziger atomarer Anlege-Aufruf, keine vorgelagerte Existenzabfrage: Eine bestehende
        // Fassung wird weder überschrieben noch bei einem Lesefehler übersehen.
        try backend.create(account: account, data: Data(address.utf8))
        try recheckAfterWrite(account: account)
        return version
    }

    func saveLocal(entryID: UUID, version: UUID, address: String) throws {
        guard allowsLocalOverwrite else { throw EPGAddressStoreError.localOverwriteNotAllowed }
        try ResetGate.allowOrThrow()
        let account = EPGAddressAccount.version(entryID: entryID, version: version)
        try backend.write(account: account, data: Data(address.utf8), local: true)
        try recheckAfterWrite(account: account)
    }

    /// Nachprüfung nach dem Schreiben: Hat ein Reset inzwischen gesperrt, entfernt der Schreiber seine
    /// eigene Fassung wieder (Plan §8 Nr. 13).
    private func recheckAfterWrite(account: String) throws {
        do {
            try ResetGate.allowOrThrow()
        } catch {
            do { try backend.remove(account: account) } catch { logQuietFailure(error, "epg-address-recheck-remove") }
            throw error
        }
    }

    public func load(entryID: UUID, version: UUID) throws -> String {
        let data = try backend.read(account: EPGAddressAccount.version(entryID: entryID, version: version))
        guard let text = String(data: data, encoding: .utf8) else { throw EPGAddressStoreError.unreadable }
        return text
    }

    public func versionState(entryID: UUID, version: UUID) -> EPGAddressVersionState {
        do {
            _ = try backend.read(account: EPGAddressAccount.version(entryID: entryID, version: version))
            return .present
        } catch KeychainCredentialStoreError.notFound {
            return .absent
        } catch {
            return .unreadable
        }
    }

    public func versions(entryID: UUID) throws -> [UUID] {
        try backend.accounts()
            .compactMap(EPGAddressAccount.parseVersion)
            .filter { $0.entryID == entryID }
            .map(\.version)
            .sorted(by: epgUUIDPrecedes)
    }

    public func delete(entryID: UUID, version: UUID) throws {
        try backend.remove(account: EPGAddressAccount.version(entryID: entryID, version: version))
    }

    public func deleteAll(entryID: UUID) throws {
        let prefix = EPGAddressAccount.versionPrefix(entryID: entryID)
        for account in try backend.accounts() where account.hasPrefix(prefix) {
            try backend.remove(account: account)
        }
    }

    public func purgeVersions(ofEntries entryIDs: Set<UUID>) throws -> Int {
        try purgeVersions(ofEntries: entryIDs, guarded: { try $0() })
    }

    public func purgeVersions(ofEntries entryIDs: Set<UUID>, guarded: (() throws -> Void) throws -> Void) throws -> Int {
        guard !entryIDs.isEmpty else { return 0 }
        var removed = 0
        for account in try backend.accounts() {
            guard let entry = EPGAddressAccount.entryID(ofVersionAccount: account),
                  entryIDs.contains(entry) else { continue }
            try guarded { try backend.remove(account: account) }
            removed += 1
        }
        return removed
    }

    public func markPending(entryID: UUID, version: UUID) throws {
        try ResetGate.allowOrThrow()
        try backend.write(
            account: EPGAddressAccount.pending(entryID: entryID, version: version),
            data: Data("1".utf8), local: true
        )
    }

    public func clearPending(entryID: UUID, version: UUID) throws {
        try backend.remove(account: EPGAddressAccount.pending(entryID: entryID, version: version))
    }

    public func pendingWrites() throws -> [(entryID: UUID, version: UUID)] {
        try backend.accounts().compactMap(EPGAddressAccount.parsePending)
            .sorted { epgUUIDPrecedes($0.version, $1.version) }
    }
}

/// Der echte Schlüsselbund unter demselben Dienst wie die Quellen-Zugänge.
public struct KeychainEPGAddressAccounts: EPGAddressAccountStoring {
    private let service: String
    private let synchronizable: Bool

    public init(
        service: String = KeychainServiceWideDeletion.productionService,
        synchronizable: Bool
    ) {
        self.service = service
        self.synchronizable = synchronizable
    }

    private func query(account: String, synchronizable: CFTypeRef) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: synchronizable
        ]
    }

    public func create(account: String, data: Data) throws {
        var add = query(account: account, synchronizable: synchronizable ? kCFBooleanTrue : kCFBooleanFalse)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = KeychainAccessibilityMigration.target(synchronizable: synchronizable)
        let status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecDuplicateItem { throw EPGAddressStoreError.versionExists }
        guard status == errSecSuccess else { throw KeychainCredentialStoreError.saveFailed(status) }
    }

    public func write(account: String, data: Data, local: Bool) throws {
        let sync = synchronizable && !local
        let base = query(account: account, synchronizable: sync ? kCFBooleanTrue : kCFBooleanFalse)
        // Die Stufe folgt dem Flag (B-950) und wird bei jedem Schreiben mitgesetzt, nie nur beim Anlegen:
        // gerätelokale Konten (Kopf-Adressen, Vermerke, Apple-TV-Fassungen) tragen `…ThisDeviceOnly`.
        let changes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: KeychainAccessibilityMigration.target(synchronizable: sync)
        ]
        let update = SecItemUpdate(base as CFDictionary, changes as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw KeychainCredentialStoreError.saveFailed(update) }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = KeychainAccessibilityMigration.target(synchronizable: sync)
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainCredentialStoreError.saveFailed(status) }
    }

    public func read(account: String) throws -> Data {
        var q = query(account: account, synchronizable: kSecAttrSynchronizableAny)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        guard status == errSecSuccess else { throw KeychainReadClassification.failure(for: status) }
        guard let data = item as? Data else { throw KeychainCredentialStoreError.decodeFailed }
        return data
    }

    public func remove(account: String) throws {
        let status = SecItemDelete(query(account: account, synchronizable: kSecAttrSynchronizableAny) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainServiceWideDeletionError.failed(status)
        }
    }

    public func accounts() throws -> [String] {
        try KeychainScopedDeletion.accounts(service: service)
    }
}

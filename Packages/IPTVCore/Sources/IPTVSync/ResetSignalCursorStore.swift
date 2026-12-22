import Foundation
import Security
import Synchronization

/// Der „zuletzt ausgeführt"-Stand dieses Geräts (B-743).
///
/// **Das ist die gefährlichste Stelle des Entwurfs.** Verliert ein Gerät diesen Stand, hält es
/// jede alte Nachricht für neu und setzt sich beim nächsten Start erneut zurück; bei zwei Geräten
/// mit demselben Fehler entstünde ein Endlos-Zyklus. Der Stand muss deshalb **jeden** Reset
/// überleben — den eigenen wie den ferngesteuerten.
///
/// Der Entwurf kippt den Fehlermodus konstruktiv um: **Kein Stand heißt „frisches Gerät", und
/// frische Geräte führen nichts aus** (Entscheid 9). Damit wird aus dem gefährlichen „Stand weg,
/// Endlos-Reset" das harmlose „Stand weg, gilt als frisch, tut nichts".
public struct ResetSignalCursor: Sendable, Equatable, Codable {
    /// Die zuletzt ausgeführte (oder adoptierte) Reset-Nummer. Signale mit kleinerer oder
    /// gleicher Nummer sind erledigt.
    public var executedNumber: Int
    /// Zeitpunkt, ab dem dieses Gerät Signale überhaupt für sich gelten lässt.
    ///
    /// Gesetzt beim Abschluss des Onboardings. Ein Signal, das älter ist, wird adoptiert statt
    /// ausgeführt — sonst holte eine frische Installation den Reset eines fremden Geräts nach,
    /// der sie nie betroffen hat. Der Wettlauf, den das abfängt: Das Signal ist älter als die
    /// Installation, wird aber erst nach dem Onboarding importiert.
    public var baselineDate: Date
    /// Installations-Kennung, mit der dieser Stand geschrieben wurde.
    ///
    /// Ein aus einem fremden Backup wiederhergestellter Stand gehört nicht diesem Gerät und
    /// wird wie „nicht vorhanden" gelesen — also als frisches Gerät. Dieselbe Mechanik wie beim
    /// Marker (`AppResetPersistedState.installID`).
    public var installID: String?

    public init(executedNumber: Int, baselineDate: Date, installID: String? = nil) {
        self.executedNumber = executedNumber
        self.baselineDate = baselineDate
        self.installID = installID
    }
}

/// Lesen und Schreiben des Cursors.
///
/// **`load()` unterscheidet drei Ausgänge, nicht zwei** — dieselbe Lehre wie beim Marker
/// (B-738): `nil` heißt „dieses Gerät hat keinen Stand", ein Wurf heißt „ich komme gerade nicht
/// an ihn heran". Beides zu vermengen wäre der Weg in genau den Endlos-Zyklus, den §4 des Plans
/// ausschließen soll: Ein unlesbarer Stand sähe aus wie „frisch", und ein frisches Gerät schreibt
/// beim nächsten Onboarding eine neue Basislinie — der echte Stand wäre still überschrieben.
public protocol ResetSignalCursorStoring: Sendable {
    func load() throws -> ResetSignalCursor?
    func save(_ cursor: ResetSignalCursor) throws
}

/// iOS-Weg: zweite JSON-Datei neben dem Marker.
///
/// Sie liegt im bestehenden Verzeichnis `Application Support/de.lokalwerk.iptv.reset/`, das vom
/// Backup ausgeschlossen ist. **Warum der Backup-Ausschluss hier richtig herum wirkt:** Ein auf
/// ein neues Gerät migriertes Backup bringt den Cursor nicht mit — und selbst ein
/// wiederhergestellter Rest trüge eine fremde `installID` und würde als „nicht vorhanden"
/// gelesen. Das Gerät gilt dann als frisch und holt nichts nach.
///
/// Der Datei-Löschschritt des Resets fasst nur die Downloads-Wurzel und den Poster-Cache an;
/// dieses Verzeichnis liegt außerhalb beider Wurzeln, und `DirectoryTreeReset` lehnt eine Wurzel
/// ab, die eine der beiden geschützten Dateien enthält. `FileAppResetStateStore.clear()` entfernt
/// ausschließlich `state.json` — der Cursor bleibt bewusst liegen, denn er ist gerade das, was
/// den Reset überleben muss.
public struct FileResetSignalCursorStore: ResetSignalCursorStoring, Sendable {
    /// Dasselbe Verzeichnis wie der Marker, andere Datei.
    public static let fileName = "sync-cursor.json"

    private let fileURL: URL
    private let installID: String
    private var fileManager: FileManager { .default }

    public init(fileURL: URL, installID: String) {
        self.fileURL = fileURL
        self.installID = installID
    }

    public static func productionFileURL(
        fileManager: FileManager = .default
    ) throws -> URL {
        guard let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else {
            throw FileAppResetStateStore.MarkerLocationError.applicationSupportUnavailable
        }
        return support
            .appending(path: FileAppResetStateStore.directoryName, directoryHint: .isDirectory)
            .appending(path: fileName)
    }

    public func load() throws -> ResetSignalCursor? {
        let path = fileURL.path(percentEncoded: false)
        guard fileManager.fileExists(atPath: path) else { return nil }
        let data = try Data(contentsOf: fileURL)
        let decoded = try JSONDecoder().decode(ResetSignalCursor.self, from: data)
        guard decoded.installID == installID else { return nil }
        return decoded
    }

    public func save(_ cursor: ResetSignalCursor) throws {
        let directory = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try excludeFromBackup(directory)
        var stamped = cursor
        stamped.installID = installID
        let data = try JSONEncoder().encode(stamped)
        try data.write(to: fileURL, options: .atomic)
    }

    private func excludeFromBackup(_ directory: URL) throws {
        let current = try? directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        guard current?.isExcludedFromBackup != true else { return }
        var mutable = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try mutable.setResourceValues(values)
    }
}

/// tvOS-Weg: eigenes Item im Reset-Schlüsselbund-Service.
///
/// Derselbe Service wie der Marker (`de.lokalwerk.iptv.reset`), aber ein **eigener Account**.
/// Der Löschlauf des Resets räumt service-weit nur den Credentials-Service; der Reset-Service
/// bleibt stehen (B-738 §7, per Test belegte Disjunktheit). Ein Stringvergleichs-Test belegt
/// zusätzlich, dass Cursor-Account und Marker-Account nicht dasselbe sind — sonst überschriebe
/// eines das andere.
///
/// `ThisDeviceOnly` und ausdrücklich **nicht** synchronisierend: Der Stand ist je Gerät. Ein
/// kontenweit geteilter Cursor wäre semantisch falsch — dann hielte ein Gerät den Reset für
/// erledigt, weil ein anderes ihn ausgeführt hat.
public struct KeychainResetSignalCursorStore: ResetSignalCursorStoring, Sendable {
    public static let productionService = KeychainAppResetStateStore.productionService
    public static let productionAccount = "sync-cursor"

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

    public struct StoreError: Error, Equatable, CustomNSError {
        public let status: OSStatus

        public init(status: OSStatus) {
            self.status = status
        }

        public static var errorDomain: String { NSOSStatusErrorDomain }
        public var errorCode: Int { Int(status) }
    }

    public func load() throws -> ResetSignalCursor? {
        var query = Self.baseQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw StoreError(status: status)
        }
        let decoded = try JSONDecoder().decode(ResetSignalCursor.self, from: data)
        guard decoded.installID == installID else { return nil }
        return decoded
    }

    public func save(_ cursor: ResetSignalCursor) throws {
        var stamped = cursor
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

    private static func baseQuery(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            // Gerätelokal. Der Stand gehört diesem Gerät; ein synchronisierter Cursor hieße,
            // dass ein Gerät den Reset eines anderen für seinen eigenen hält.
            kSecAttrSynchronizable as String: false
        ]
    }
}

/// Für Tests und die Absturz-Nachstellung. Kein Dateisystem, kein Schlüsselbund.
public final class MemoryResetSignalCursorStore: ResetSignalCursorStoring, Sendable {
    private let box = Mutex(ResetSignalCursor?.none)

    public init(initial: ResetSignalCursor? = nil) {
        box.withLock { $0 = initial }
    }

    public func load() -> ResetSignalCursor? {
        box.withLock { $0 }
    }

    public func save(_ cursor: ResetSignalCursor) {
        box.withLock { $0 = cursor }
    }
}

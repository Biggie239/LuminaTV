import Foundation
import Security
import SwiftData

/// Bricht laufende Arbeit ab. Ob auf das Ende gewartet wird, steht beim Teilnehmer.
public protocol AppResetQuiesceParticipating: Sendable {
    func cancelInFlightWork() async
}

/// Löscht die CloudKit-Zone der Gerätepräsenz (B-860, ADR 0008).
///
/// Die Engine kennt weder CloudKit noch das Präsenz-Modul; die Implementierung liegt in
/// `IPTVPresenceCloud`. **Vertrag:** Eine nicht vorhandene Zone ist Erfolg (idempotent, der Schritt
/// übersteht eine Wiederaufnahme); jeder andere Fehler wird geworfen und macht den Schritt zum
/// gewöhnlichen Fehlschlag mit Fehlerkarte (fail-closed: ein stilles Überspringen ließe Schlüssel
/// und Präsenzen in iCloud stehen).
public protocol AppResetPresenceZoneCleaning: Sendable {
    func deletePresenceZone() async throws
}

/// Klärt vor dem Löschen der lokalen Konten die gerätelokalen EPG-Anlegevermerke (B-905 PR 5c, R3-2a).
///
/// **Vertrag:** Ein geklärter oder leerer Bestand ist Erfolg (idempotent, übersteht eine Wiederaufnahme). Ein
/// ungeklärter Vermerk — Löschfehler, nicht lesbarer Schlüsselbund, ein Schreiber, der nicht ausläuft — wird
/// **geworfen** und macht den Schritt `.deleteLocalKeychain` zum wiederholbaren Fehlschlag mit der gewöhnlichen
/// Fehlerkarte: Die lokale Löschung nähme sonst den Vermerk mit, und die synchronisierte Fassung bliebe verwaist.
/// Nie wird ein Vermerk gelöscht, dessen Fassung noch existiert. Unabhängig vom Freigabeschalter.
public protocol AppResetEPGRecovering: Sendable {
    func recoverPendingEPGWrites() async throws
}

/// Löscht Jugendschutz-PIN, Fehlversuchszähler und Sperrliste dieses Geräts (B-876, ADR 0010).
///
/// **Vertrag:** Ein leerer Dienst ist Erfolg (idempotent, übersteht eine Wiederaufnahme); jeder
/// andere Fehler wird geworfen und macht den Schritt zum gewöhnlichen Fehlschlag mit Fehlerkarte
/// (fail-closed: eine stehengebliebene PIN ist besser als eine halb gelöschte Liste). Ohne
/// verdrahteten Port ist der Schritt ein No-op.
public protocol AppResetParentalControlCleaning: Sendable {
    func deleteParentalControl() throws
}

public enum ParentalControlResetError: Error, Equatable {
    /// Nach der Löschung stand noch ein Eintrag im Dienst.
    case itemsRemain
}

/// Leert den **ganzen** Dienst `de.lokalwerk.iptv.parentalcontrol` und prüft die Nachbedingung —
/// mit gerätelokaler Abfrage (`kSecAttrSynchronizable = false`), nicht mit der `…Any`-Abfrage
/// des Zugangsdaten-Helfers.
public struct LiveParentalControlReset: AppResetParentalControlCleaning {
    public var service: String

    public init(service: String = KeychainParentalControlStore.productionService) {
        self.service = service
    }

    public func deleteParentalControl() throws {
        try KeychainParentalControlStore.deleteAllItems(service: service)
        guard try KeychainParentalControlStore.remainingItemCount(service: service) == 0 else {
            throw ParentalControlResetError.itemsRemain
        }
    }
}

/// Dateien, die der Reset entfernt. Die Engine kennt nur Verzeichnisse, nicht
/// `PosterDiskStore` — das Design-Modul hängt nicht an `IPTVSync`.
///
/// PR 3 übergibt die Downloads-Wurzel und `Caches/PosterImages`. Ein in-memory
/// `PosterDiskStore` muss die Oberfläche danach neu aufbauen (Plan 3.2 Schritt 7).
public protocol AppResetFileCleaning: Sendable {
    func removeResetFiles() throws
    /// Vorhandene Wurzeln nach dem Wischen — 0 heißt die Nachbedingung hält.
    func remainingCount() -> Int
    /// Nur die Katalog-Wurzeln — der Poster-Cache, **nicht** die Downloads-Wurzel (B-743).
    func removeCatalogFiles() throws
    func remainingCatalogCount() -> Int
}

public extension AppResetFileCleaning {
    func removeCatalogFiles() throws { try removeResetFiles() }
    func remainingCatalogCount() -> Int { remainingCount() }
}

public enum DirectoryTreeResetError: Error, Equatable {
    /// Eine Wurzel enthält den Reset-Marker oder liegt in ihm — der Reset würde
    /// seinen eigenen Fortschritt mitlöschen.
    case rootContainsResetMarker
}

public struct DirectoryTreeReset: AppResetFileCleaning {
    public let roots: [URL]
    /// Teilmenge von `roots`: die Wurzeln, die der Aufräum-Weg anfassen darf (B-743).
    /// Leer heißt „keine eigene Katalog-Teilmenge bekannt" — dann räumt der Aufräum-Weg nichts,
    /// statt still alles zu räumen.
    public let catalogRoots: [URL]

    /// **Mehrere geschützte Dateien** (B-743): neben dem Marker jetzt auch der Cursor. Beide
    /// müssen jeden Reset überleben; eine Wurzel, die eine von beiden enthält oder in ihr liegt,
    /// wird abgelehnt.
    public init(roots: [URL], catalogRoots: [URL] = [], protectedURLs: [URL]) throws {
        for protectedURL in protectedURLs {
            let protected = Self.standardizedPath(protectedURL)
            for root in roots {
                let candidate = Self.standardizedPath(root)
                if protected == candidate
                    || protected.hasPrefix(candidate + "/")
                    || candidate.hasPrefix(protected + "/") {
                    throw DirectoryTreeResetError.rootContainsResetMarker
                }
            }
        }
        self.init(uncheckedRoots: roots, catalogRoots: catalogRoots)
    }

    /// Bestandsaufrufer mit genau einer geschützten Datei.
    public init(roots: [URL], protectedURL: URL) throws {
        try self.init(roots: roots, catalogRoots: [], protectedURLs: [protectedURL])
    }

    /// tvOS: Der Marker lebt im Schlüsselbund, nicht im Dateibaum. Nur erlaubt, wenn der
    /// Fortschritt **nicht** als Datei unter einer der Wurzeln liegen kann. Der iOS-Pfad
    /// bleibt beim werfenden Init mit `protectedURLs` — dieser Weg weicht ihn nicht auf.
    public static func withoutProtectedFileMarker(
        roots: [URL], catalogRoots: [URL] = []
    ) -> DirectoryTreeReset {
        DirectoryTreeReset(uncheckedRoots: roots, catalogRoots: catalogRoots)
    }

    private init(uncheckedRoots: [URL], catalogRoots: [URL] = []) {
        self.roots = uncheckedRoots
        self.catalogRoots = catalogRoots
    }

    public func removeCatalogFiles() throws {
        let fileManager = FileManager.default
        for root in catalogRoots {
            let path = root.path(percentEncoded: false)
            guard fileManager.fileExists(atPath: path) else { continue }
            try fileManager.removeItem(at: root)
        }
    }

    public func remainingCatalogCount() -> Int {
        let fileManager = FileManager.default
        return catalogRoots.filter {
            fileManager.fileExists(atPath: $0.path(percentEncoded: false))
        }.count
    }

    /// Symlinks werden mit aufgelöst. `standardizedFileURL` allein tut das **nicht** — auf
    /// iOS führen `/tmp` und `/var` als Symlinks nach `/private/...`, und eine Wurzel, die über
    /// die eine Schreibweise hereinkommt, während der Marker die andere trägt, sähe für den
    /// Vergleich aus wie ein fremder Pfad. Der Schutz griffe dann nicht, und der Reset löschte
    /// seinen eigenen Fortschritt.
    private static func standardizedPath(_ url: URL) -> String {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        guard path.count > 1, path.hasSuffix("/") else { return path }
        return String(path.dropLast())
    }

    public func removeResetFiles() throws {
        let fileManager = FileManager.default
        for root in roots {
            let path = root.path(percentEncoded: false)
            guard fileManager.fileExists(atPath: path) else { continue }
            try fileManager.removeItem(at: root)
        }
    }

    public func remainingCount() -> Int {
        roots.filter {
            FileManager.default.fileExists(atPath: $0.path(percentEncoded: false))
        }.count
    }
}

public protocol AppResetKeychainCleaning: Sendable {
    func deleteAllCredentials() throws
    func remainingCount() throws -> Int
    /// Löscht die **verwaisten** Zugänge — alles außer dem, was dieser Port bewahren soll (B-743).
    ///
    /// Der Aufräum-Weg eines ferngesteuerten Resets: Nach `deleteSynced` sind alle Quellen weg,
    /// also ist jede Quell-Referenz verwaist. Der TMDB-Schlüssel ist quellenunabhängig und zählt
    /// zu den allgemeinen Einstellungen, die diese Variante erhält (Entscheid 4).
    ///
    /// **Welche Accounts bewahrt werden, weiß der Port, nicht die Engine.** Die Kennung des
    /// TMDB-Eintrags steht in `LegacyTMDBKeychain` (Modul `IPTVMetadata`), und das importiert
    /// selbst `IPTVSync` — die Engine kann sie also gar nicht sehen. Sie an dieser Grenze zu
    /// wiederholen wäre ein zweites Literal derselben Kennung; die beiden liefen unweigerlich
    /// auseinander. Deshalb wird die Ausnahme dort gesetzt, wo der Port gebaut wird.
    func deleteOrphanedCredentials() throws
    func remainingOrphanedCount() throws -> Int
    /// B-803: Nur gerätelokale Items; synchronisierbare iOS-Zugänge bleiben in iCloud.
    ///
    /// **Kein Vorgabe-Alias auf die Vollwischung.** Ein vergessenes Double oder ein neuer
    /// Port darf die synchronisierbare iCloud-Keychain auf dem iPhone nicht still leeren.
    func deleteLocalCredentials() throws
    func remainingLocalCount() throws -> Int
}

public extension AppResetKeychainCleaning {
    /// Ein Port ohne eigene Vorstellung von Ausnahmen räumt alles — das ist das Verhalten des
    /// vollen Laufs und für Test-Doubles das erwartete.
    func deleteOrphanedCredentials() throws { try deleteAllCredentials() }
    func remainingOrphanedCount() throws -> Int { try remainingCount() }
}

public struct LiveKeychainReset: AppResetKeychainCleaning {
    public var service: String
    /// Accounts, die `deleteOrphanedCredentials()` stehen lässt (B-743).
    ///
    /// **Leer heißt: keine Ausnahmen** — dann ist der Aufräum-Weg identisch zum vollen. Das ist
    /// die richtige Vorgabe für alles, was nur voll zurücksetzt; wer den Aufräum-Weg benutzt,
    /// muss die Ausnahme ausdrücklich setzen.
    public var preservedAccounts: Set<String>

    public init(
        service: String = KeychainServiceWideDeletion.productionService,
        preservedAccounts: Set<String> = []
    ) {
        self.service = service
        self.preservedAccounts = preservedAccounts
    }

    public func deleteAllCredentials() throws {
        try KeychainServiceWideDeletion.deleteAll(service: service)
    }

    public func remainingCount() throws -> Int {
        try KeychainServiceWideDeletion.remainingCount(service: service)
    }

    public func deleteOrphanedCredentials() throws {
        try KeychainScopedDeletion.deleteAll(
            service: service, keepingAccounts: preservedAccounts
        )
    }

    public func remainingOrphanedCount() throws -> Int {
        try KeychainScopedDeletion.remainingCount(
            service: service, keepingAccounts: preservedAccounts
        )
    }

    public func deleteLocalCredentials() throws {
        try KeychainLocalDeletion.deleteAll(service: service)
    }

    public func remainingLocalCount() throws -> Int {
        try KeychainLocalDeletion.remainingCount(service: service)
    }
}

public protocol AppResetUserDefaultsCleaning: Sendable {
    func removePersistentDomain()
    func remainingCount() -> Int
    /// Entfernt nur die **quellenbezogenen** Schlüssel (B-743).
    ///
    /// Hier ist eine Schlüsselliste unvermeidlich: Eine Domain-Löschung risse die allgemeinen
    /// Einstellungen mit, die die Aufräum-Variante ausdrücklich erhält. Die Liste veraltet
    /// naturgemäß — das ist ein dokumentierter Wartungspunkt an `SourceScopedDefaultsReset`,
    /// kein lösbares Problem. Die Voll-Variante bleibt davon frei, sie löscht die Domain.
    func removeSourceScopedKeys()
    /// Wie viele der quellenbezogenen Schlüssel noch stehen.
    func remainingSourceScopedCount() -> Int
    /// B-803: Schreibt die Barriere trotz gehaltener Reset-Sperre.
    func disableCloudSync()
    /// Leert die Domain, stellt die Barriere aber unmittelbar wieder her.
    func removePersistentDomainKeepingSyncDisabled()
    /// Rest außer der absichtlich erhaltenen Barriere.
    func remainingLocalResetCount() -> Int
}

public extension AppResetUserDefaultsCleaning {
    func removeSourceScopedKeys() { removePersistentDomain() }
    func remainingSourceScopedCount() -> Int { remainingCount() }
    func disableCloudSync() {}
    func removePersistentDomainKeepingSyncDisabled() { removePersistentDomain() }
    func remainingLocalResetCount() -> Int { remainingCount() }
}

/// `UserDefaults` ist nicht `Sendable`. Der Wrapper hält genau eine Domain und
/// eine Instanz — Tests und Produktion übergeben sie bewusst, es gibt keinen
/// geteilten Schreibweg über Akteure hinweg.
public struct PersistentDomainReset: AppResetUserDefaultsCleaning, @unchecked Sendable {
    public let defaults: UserDefaults
    public let domainName: String

    public init(defaults: UserDefaults, domainName: String) {
        self.defaults = defaults
        self.domainName = domainName
    }

    public func removePersistentDomain() {
        defaults.removePersistentDomain(forName: domainName)
    }

    public func remainingCount() -> Int {
        defaults.persistentDomain(forName: domainName)?.count ?? 0
    }

    public func removeSourceScopedKeys() {
        for key in SourceScopedDefaultsReset.keys {
            defaults.removeObject(forKey: key)
        }
    }

    public func remainingSourceScopedCount() -> Int {
        let domain = defaults.persistentDomain(forName: domainName) ?? [:]
        return SourceScopedDefaultsReset.keys.filter { domain[$0] != nil }.count
    }

    public func disableCloudSync() {
        defaults.set(true, forKey: CloudKitSyncPreference.syncDisabledKey)
    }

    public func removePersistentDomainKeepingSyncDisabled() {
        removePersistentDomain()
        disableCloudSync()
    }

    public func remainingLocalResetCount() -> Int {
        let domain = defaults.persistentDomain(forName: domainName) ?? [:]
        return domain.keys.filter { $0 != CloudKitSyncPreference.syncDisabledKey }.count
    }
}

/// Der lokale Reset verwirft den Store als lokale Replik statt Cloud-Tombstones zu erzeugen.
public protocol AppResetStoreErasing: Sendable {
    func erase() throws
}

public struct ModelContainerReset: AppResetStoreErasing, @unchecked Sendable {
    public let container: ModelContainer

    public init(container: ModelContainer) {
        self.container = container
    }

    public func erase() throws {
        try container.erase()
    }
}

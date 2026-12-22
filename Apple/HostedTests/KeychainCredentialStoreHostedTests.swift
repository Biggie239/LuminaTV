import Foundation
import Security
import Testing
import IPTVModels
@testable import IPTVSync

/// **Die Tests, die eine echte Keychain brauchen — app-gehostet statt im Paket (B-705).**
///
/// **Warum sie hier liegen und nicht bei den übrigen `IPTVSync`-Tests.** Ein Paket-Testbündel läuft
/// ohne App und damit ohne Berechtigungen; jeder Keychain-Zugriff scheitert dort mit **-34018**
/// („eine erforderliche Berechtigung fehlt"), am 2026-08-10 gemessen. Die Folge war nicht „läuft
/// selten", sondern: Sie standen hinter `.enabled(if: KeychainCredentialStore.supportsUnitTesting)`
/// und wurden **in jedem Lauf übersprungen** — sie sahen im Ergebnisbericht wie vorhandene
/// Absicherung aus und waren keine. Ein app-gehostetes Bündel läuft im Prozess der App und erbt
/// deren `keychain-access-groups`; derselbe Zugriff liefert dort 0.
///
/// **Warum ein eigenes Schema (`IPTVCore-Hosted`) und nicht im normalen Lauf.** Der Host zieht die
/// ganze App samt VLCKit in den Build — der normale Paket-Testlauf bräuchte dann den App-Bau und
/// hinge am App-Start im Simulator. Der klemmte in fünf Messversuchen dreimal mit „Busy / failed
/// preflight checks" und erholte sich erst nach `simctl erase`. Diese Zerbrechlichkeit gehört nicht
/// in den Weg der 2100 Tests, die gar keine App brauchen.
///
/// **Der Preis, offen benannt:** Diese Tests laufen nur, wenn jemand sie anfordert. Anders als beim
/// früheren Umgebungsschalter (B-704) ist das aber ein Weg, der nachweislich funktioniert —
/// belegt statt behauptet. Der Aufruf steht in `project.yml` beim Schema `IPTVCore-Hosted`:
///
/// ```
/// xcodebuild test -project IPTVPlayer.xcodeproj -scheme IPTVCore-Hosted -destination '…'
/// ```
///
/// Die Gates sind bewusst **entfernt**: Hier laufen die Tests, oder sie fallen laut. Ein Gate, das
/// still überspringt, war die ganze Krankheit.
@Suite struct KeychainCredentialStoreHostedTests {

    @Test func keychainRoundTrip() throws {
        let store = KeychainCredentialStore(synchronizable: false)
        let ref = UUID()
        let secret = Data("xtream-password".utf8)
        try store.save(credentialRef: ref, secret: secret)
        defer { store.delete(credentialRef: ref) }
        #expect(try store.load(credentialRef: ref) == secret)
    }

    /// Regressionstest zum Lösch-Fenster: `save` unter einer BESTEHENDEN Ref
    /// muss das alte Secret in-place ersetzen (SecItemUpdate), nicht per Delete+Add — nach dem Save
    /// darf zu keinem Zeitpunkt kein Secret unter der Ref stehen. Hier nur end-to-end prüfbar
    /// (kein Fehler-Hook in der echten Keychain injizierbar): Overwrite liefert das neue Secret.
    @Test func keychainOverwriteReplacesSecretUnterBestehenderRef() throws {
        let store = KeychainCredentialStore(synchronizable: false)
        let ref = UUID()
        let original = Data("altes-passwort".utf8)
        let updated = Data("neues-passwort".utf8)

        try store.save(credentialRef: ref, secret: original)
        defer { store.delete(credentialRef: ref) }
        try store.save(credentialRef: ref, secret: updated)
        #expect(try store.load(credentialRef: ref) == updated)
    }

    /// Neuanlage-Pfad bleibt intakt: `save` unter einer unbekannten Ref legt weiterhin still ein
    /// neues Secret an (kein `.notFound`-Fehler beim ersten Save).
    @Test func keychainSaveUnterUnbekannterRefLegtNeuAn() throws {
        let store = KeychainCredentialStore(synchronizable: false)
        let ref = UUID()
        let secret = Data("frisches-passwort".utf8)

        try store.save(credentialRef: ref, secret: secret)
        defer { store.delete(credentialRef: ref) }

        #expect(try store.load(credentialRef: ref) == secret)
    }

    /// Regressionstest (B-525): `baseQuery` filtert
    /// `kSecAttrSynchronizable` in BEIDE Richtungen — ein mit `true` geschriebenes Secret ist über
    /// eine `false`-Query unsichtbar und umgekehrt. Belegt hier direkt an der echten Keychain: ein
    /// gerätelokal (`false`) geschriebenes Secret bleibt über die synchronisierbare (`true`) Query
    /// unauffindbar.
    ///
    /// **Warum das nicht über `SourceCredentialStore.live()` geprüft werden kann:** Die
    /// tvOS-Auswahl dort steckt hinter `#if os(tvOS)` und wird in einem iOS-Bündel gar nicht erst
    /// kompiliert. Und eine Prüfung der Abfrage-Konstruktion belegte nur, dass **wir** das Attribut
    /// setzen — nicht, dass das Betriebssystem danach filtert. Genau deshalb braucht dieser Test
    /// eine echte Keychain und damit den App-Host.
    @Test func keychainLocalSecretIstUeberSynchronisierbareQueryNichtSichtbar() throws {
        let local = KeychainCredentialStore(synchronizable: false)
        let synced = KeychainCredentialStore(synchronizable: true)
        let ref = UUID()
        let secret = Data("geraetelokales-passwort".utf8)

        try local.save(credentialRef: ref, secret: secret)
        defer { local.delete(credentialRef: ref) }

        #expect(throws: KeychainCredentialStoreError.self) {
            try synced.load(credentialRef: ref)
        }
    }

    /// Aus `AddSourceServiceTests` mitgezogen: Der Test braucht die echte Keychain und wurde dort
    /// ebenso nie ausgeführt. Die übrigen Tests jener Datei laufen weiterhin im Paket.
    /// B-728: Der Reset leert den ganzen Service, beide Synchronizable-Varianten.
    /// Eigener Service-Name, damit dieser Test die echten Zugänge der Entwicklungs-App
    /// nicht mitlöscht — geprüft wird das Betriebssystem-Verhalten der Query, nicht der
    /// Produktions-Service-Name (der steht im Paket-Wertetest).
    @Test func serviceWideDeleteRemovesLocalAndSynchronizableVariants() throws {
        let service = "de.lokalwerk.iptv.credentials.reset-hosted-\(UUID().uuidString)"
        let localRef = UUID()
        let syncedRef = UUID()
        try saveKeychainItem(service: service, account: localRef.uuidString, secret: Data("lokal".utf8), synchronizable: false)
        try saveKeychainItem(service: service, account: syncedRef.uuidString, secret: Data("sync".utf8), synchronizable: true)
        defer { try? KeychainServiceWideDeletion.deleteAll(service: service) }

        try KeychainServiceWideDeletion.deleteAll(service: service)

        #expect(throws: KeychainCredentialStoreError.self) {
            try loadKeychainItem(service: service, account: localRef.uuidString, synchronizable: false)
        }
        #expect(throws: KeychainCredentialStoreError.self) {
            try loadKeychainItem(service: service, account: syncedRef.uuidString, synchronizable: true)
        }
    }

    /// B-803: Der lokale Reset darf auf iOS nur die gerätelokale Variante entfernen. Das
    /// synchronisierbare Secret gehört zur Cloud-Grenze und bleibt für andere Geräte erhalten.
    @Test func localResetDeletePreservesSynchronizableVariant() throws {
        let service = "de.lokalwerk.iptv.credentials.local-reset-hosted-\(UUID().uuidString)"
        let localRef = UUID()
        let syncedRef = UUID()
        try saveKeychainItem(
            service: service,
            account: localRef.uuidString,
            secret: Data("lokal".utf8),
            synchronizable: false
        )
        try saveKeychainItem(
            service: service,
            account: syncedRef.uuidString,
            secret: Data("sync".utf8),
            synchronizable: true
        )
        defer { try? KeychainServiceWideDeletion.deleteAll(service: service) }

        try KeychainLocalDeletion.deleteAll(service: service)

        #expect(throws: KeychainCredentialStoreError.self) {
            try loadKeychainItem(
                service: service,
                account: localRef.uuidString,
                synchronizable: false
            )
        }
        #expect(
            try loadKeychainItem(
                service: service,
                account: syncedRef.uuidString,
                synchronizable: true
            ) == Data("sync".utf8)
        )
    }

    @Test func updateSecretOverwritesExistingRefAndLoadSecretReturnsNewValue() throws {
        let store = KeychainCredentialStore(synchronizable: false)
        let service = AddSourceService(repository: FailingSourceCreator(), store: store)
        let ref = UUID()
        try store.save(credentialRef: ref, secret: Data("old-secret".utf8))
        defer { store.delete(credentialRef: ref) }

        // Overwrite unter der BESTEHENDEN Ref — kein neues credentialRef.
        try service.updateSecret(credentialRef: ref, secret: Data("new-secret".utf8))

        #expect(try service.loadSecret(credentialRef: ref) == Data("new-secret".utf8))
    }
}

/// Eigene Kopie statt Wiederverwendung: Das Original liegt im Paket-Testziel und ist von hier aus
/// nicht sichtbar — Testziele teilen keinen Code. Sechs Zeilen Doppelung sind der ehrlichere Preis
/// als ein geteiltes Hilfsziel für einen einzigen Stub.
private func saveKeychainItem(
    service: String, account: String, secret: Data, synchronizable: Bool
) throws {
    var query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
        kSecValueData as String: secret
    ]
    if synchronizable {
        query[kSecAttrSynchronizable as String] = kCFBooleanTrue as Any
    }
    let status = SecItemAdd(query as CFDictionary, nil)
    guard status == errSecSuccess else {
        throw KeychainCredentialStoreError.saveFailed(status)
    }
}

private func loadKeychainItem(
    service: String, account: String, synchronizable: Bool
) throws -> Data {
    var query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
        kSecReturnData as String: true,
        kSecMatchLimit as String: kSecMatchLimitOne
    ]
    if synchronizable {
        query[kSecAttrSynchronizable as String] = kCFBooleanTrue as Any
    }
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    guard status == errSecSuccess, let data = item as? Data else {
        throw status == errSecItemNotFound
            ? KeychainCredentialStoreError.notFound
            : KeychainCredentialStoreError.decodeFailed
    }
    return data
}

private struct FailingSourceCreator: SourceCreating {
    struct Boom: Error {}
    func add(kind: SourceKind, displayName: String, credentialRef: UUID?) async throws -> UUID {
        throw Boom()
    }
}

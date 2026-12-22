import Foundation
import Security
import Synchronization
import Testing
import SwiftData
import SwiftUI
import UIKit
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

/// B-905 PR 1: Was nur am echten Schlüsselbund prüfbar ist — Namensschema, Aufzählung,
/// Präfix-Löschung, gerätelokaler Vermerk und Verhalten beim Reset (Plan §3.3, §8 Nr. 15).
@Suite(.serialized) struct EPGAddressKeychainHostedTests {
    /// Eigener Dienst je Test — nie der Produktions-Dienst.
    private func service() -> String { "de.lokalwerk.iptv.tests.b905.\(UUID().uuidString)" }

    private func cleanUp(_ service: String) {
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
        ] as CFDictionary)
    }

    private func rawAccounts(_ service: String) throws -> [String] {
        try KeychainScopedDeletion.accounts(service: service)
    }

    @Test(arguments: [true, false]) func versionsFollowTheNamingSchemeAndPrefixDeletion(synchronizable: Bool) throws {
        let service = service()
        defer { cleanUp(service) }
        let store = EPGAddressStore(backend: KeychainEPGAddressAccounts(service: service, synchronizable: synchronizable))
        let gone = UUID(), kept = UUID()
        let first = try store.save(entryID: gone, address: "https://a.test/x.xml?k=1")
        let second = try store.save(entryID: gone, address: "https://a.test/x.xml?k=2")
        let keptVersion = try store.save(entryID: kept, address: "https://b.test/y.xml")

        let accounts = try rawAccounts(service)
        #expect(accounts.contains("epg.\(gone.uuidString).\(first.uuidString)"))
        #expect(accounts.contains("epg.\(gone.uuidString).\(second.uuidString)"))
        #expect(try store.load(entryID: gone, version: second) == "https://a.test/x.xml?k=2")
        #expect(Set(try store.versions(entryID: gone)) == [first, second])
        #expect(throws: EPGAddressStoreError.versionExists) {
            try store.save(entryID: gone, address: "x", version: first)
        }

        try store.deleteAll(entryID: gone)
        #expect(try store.versions(entryID: gone).isEmpty)
        #expect(try store.versions(entryID: kept) == [keptVersion])
        #expect(try rawAccounts(service).count == 1)
    }

    /// Anlegen ist atomar: Eine vorhandene Fassung wird im echten Schlüsselbund weder überschrieben noch
    /// verändert (`errSecDuplicateItem` → `versionExists`).
    @Test(arguments: [true, false]) func creatingOnAnExistingVersionConflictsAndKeepsTheContent(synchronizable: Bool) throws {
        let service = service()
        defer { cleanUp(service) }
        let store = EPGAddressStore(backend: KeychainEPGAddressAccounts(service: service, synchronizable: synchronizable))
        let entry = UUID(), version = UUID()
        try store.save(entryID: entry, address: "https://a.test/original.xml", version: version)
        #expect(throws: EPGAddressStoreError.versionExists) {
            try store.save(entryID: entry, address: "https://a.test/anders.xml", version: version)
        }
        #expect(try store.load(entryID: entry, version: version) == "https://a.test/original.xml")
        #expect(store.versionState(entryID: entry, version: version) == .present)
        #expect(store.versionState(entryID: entry, version: UUID()) == .absent)
        #expect(try rawAccounts(service).count == 1)
    }

    /// B-905 PR 7a, P-13 (§25.15 AT-6): Die Apple-TV-Konfiguration (`EPGAddressStore.make(appleTV: true)`, die `live()` im tvOS-Build
    /// wählt) legt am echten Schlüsselbund nie ein synchronisierbares Konto an — weder beim Anlegen noch beim lokalen
    /// Überschreiben —, und die iPhone-Konfiguration darf nicht lokal überschreiben.
    @Test func anAppleTVStoreNeverWritesASynchronisableAccount() throws {
        let tvService = service(), phoneService = service()
        defer { cleanUp(tvService); cleanUp(phoneService) }
        let tv = EPGAddressStore.make(appleTV: true, service: tvService)
        let entry = UUID()
        let version = try tv.save(entryID: entry, address: "https://a.test/x.xml?k=1")
        try tv.saveLocal(entryID: entry, version: version, address: "https://a.test/x.xml?k=2")

        let account = "epg.\(entry.uuidString).\(version.uuidString)"
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: tvService,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanTrue as Any
        ]
        #expect(SecItemCopyMatching(query as CFDictionary, nil) == errSecItemNotFound, "nie ein synchronisierbares Konto")
        query[kSecAttrSynchronizable as String] = kCFBooleanFalse as Any
        #expect(SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess)
        #expect(accessibility(of: account, service: tvService) == KeychainAccessibilityMigration.target(synchronizable: false))
        #expect(try tv.load(entryID: entry, version: version) == "https://a.test/x.xml?k=2")
        #expect(try rawAccounts(tvService) == [account], "genau ein Konto, kein zweites durch das Überschreiben")

        let phone = EPGAddressStore.make(appleTV: false, service: phoneService)
        let phoneVersion = try phone.save(entryID: entry, address: "https://a.test/y.xml")
        #expect(throws: EPGAddressStoreError.localOverwriteNotAllowed) {
            try phone.saveLocal(entryID: entry, version: phoneVersion, address: "https://a.test/z.xml")
        }
        #expect(try phone.load(entryID: entry, version: phoneVersion) == "https://a.test/y.xml", "unverändert")
    }

    @Test func theNoteIsLocalAndDoesNotCountAsAVersion() throws {
        let service = service()
        defer { cleanUp(service) }
        let store = EPGAddressStore(backend: KeychainEPGAddressAccounts(service: service, synchronizable: true))
        let entry = UUID(), version = UUID()
        try store.markPending(entryID: entry, version: version)
        #expect(try store.versions(entryID: entry).isEmpty)
        #expect(try store.pendingWrites().map(\.version) == [version])

        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "epg-pending.\(entry.uuidString).\(version.uuidString)",
            kSecAttrSynchronizable as String: kCFBooleanTrue as Any
        ]
        // Als synchronisierbares Item darf der Vermerk nicht existieren.
        #expect(SecItemCopyMatching(query as CFDictionary, nil) == errSecItemNotFound)
        query[kSecAttrSynchronizable as String] = kCFBooleanFalse as Any
        #expect(SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess)

        try store.clearPending(entryID: entry, version: version)
        #expect(try store.pendingWrites().isEmpty)
    }

    /// B-950: Die Stufe folgt dem Synchronizable-Flag. Eine synchronisierte Fassung (iPhone/iPad) bleibt
    /// auf der Stufe der iCloud-Keychain; die Fassung des Apple TV (gerätelokal) und der Vermerk
    /// `epg-pending.*` tragen `…ThisDeviceOnly` und wandern nie über ein verschlüsseltes Backup.
    @Test(arguments: [true, false]) func eachAccountCarriesTheLevelOfItsSyncFlag(synchronizable: Bool) throws {
        let service = service()
        defer { cleanUp(service) }
        let store = EPGAddressStore(backend: KeychainEPGAddressAccounts(service: service, synchronizable: synchronizable))
        let entry = UUID()
        let version = try store.save(entryID: entry, address: "https://a.test/x.xml")
        let pendingVersion = UUID()
        try store.markPending(entryID: entry, version: pendingVersion)

        let versionAccount = "epg.\(entry.uuidString).\(version.uuidString)"
        let pendingAccount = "epg-pending.\(entry.uuidString).\(pendingVersion.uuidString)"
        #expect(accessibility(of: versionAccount, service: service)
            == KeychainAccessibilityMigration.target(synchronizable: synchronizable))
        #expect(accessibility(of: pendingAccount, service: service) == KeychainAccessibilityMigration.target(synchronizable: false))

        // Die Wanderung des App-Starts hat danach nichts zu tun und hebt nichts an.
        let outcome = KeychainAccessibilityMigration.run(service: service)
        #expect(outcome.migrated == 0)
        #expect(accessibility(of: pendingAccount, service: service) == KeychainAccessibilityMigration.target(synchronizable: false))
    }

    /// Der **Update-Zweig** von `write` zieht die Stufe mit. Ein gerätelokales Bestandskonto auf
    /// der backup-fähigen Stufe (so lag es vor B-950) wird beim Überschreiben gerätegebunden.
    @Test func overwritingALocalAccountMovesItToThisDeviceOnly() throws {
        let service = service()
        defer { cleanUp(service) }
        let account = "epg-pending.\(UUID().uuidString).\(UUID().uuidString)"
        let backupLevel = KeychainAccessibilityMigration.target(synchronizable: true)
        try #require(SecItemAdd([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data("alt".utf8),
            kSecAttrSynchronizable as String: false,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ] as CFDictionary, nil) == errSecSuccess)
        try #require(accessibility(of: account, service: service) == backupLevel)

        let backend = KeychainEPGAddressAccounts(service: service, synchronizable: true)
        try backend.write(account: account, data: Data("neu".utf8), local: true)

        #expect(accessibility(of: account, service: service) == KeychainAccessibilityMigration.target(synchronizable: false))
        #expect(try backend.read(account: account) == Data("neu".utf8))
    }

    @MainActor @Test func aScopedResetDeletesEpgAccountsBecauseTheyAreNotPreserved() throws {
        let service = service()
        defer { cleanUp(service) }
        let preserved = AppResetController.makeKeychainReset().preservedAccounts
        #expect(!preserved.contains { $0.hasPrefix("epg.") || $0.hasPrefix("epg-pending.") })

        let store = EPGAddressStore(backend: KeychainEPGAddressAccounts(service: service, synchronizable: true))
        let entry = UUID()
        try store.save(entryID: entry, address: "https://a.test/x.xml")
        try store.markPending(entryID: entry, version: UUID())
        try KeychainScopedDeletion.deleteAll(service: service, keepingAccounts: preserved.isEmpty ? ["bewahrt"] : preserved)
        #expect(try store.versions(entryID: entry).isEmpty)
        #expect(try store.pendingWrites().isEmpty)
        #expect(try rawAccounts(service).isEmpty)
    }

    @Test func aWriteDuringAResetLeavesNothingInTheRealKeychain() throws {
        let service = service()
        defer { cleanUp(service) }
        let store = EPGAddressStore(backend: KeychainEPGAddressAccounts(service: service, synchronizable: true))
        let gate = ActivityQuiesce()
        gate.engage()
        ActivityQuiesce.$current.withValue(gate) {
            #expect(throws: ActivityQuiesced.self) { try store.save(entryID: UUID(), address: "https://a.test/x.xml") }
        }
        #expect(try rawAccounts(service).isEmpty)
    }

    // MARK: - Kopf-Adressen (B-905 PR 5a, E8 b)

    private func headerStore(_ service: String) -> EPGHeaderAddressStore {
        // Wie `EPGHeaderAddressStore.live()`, nur mit eigenem Dienst: auf allen Plattformen nicht synchronisierbar.
        EPGHeaderAddressStore(backend: KeychainEPGAddressAccounts(service: service, synchronizable: false))
    }

    @Test func aRememberedHeaderIsLocalOverwrittenAndForgotten() throws {
        let service = service()
        defer { cleanUp(service) }
        let store = headerStore(service)
        let playlist = UUID()
        try store.remember(sourceID: playlist, playlistDigest: "d1", rawValue: "https://epg.test/a.xml?k=1")
        try store.remember(sourceID: playlist, playlistDigest: "d1", rawValue: "https://epg.test/b.xml?k=2")
        #expect(try store.recall(sourceID: playlist, playlistDigest: "d1") == "https://epg.test/b.xml?k=2")
        // Ein fremder Playlist-Abdruck liest nichts.
        #expect(try store.recall(sourceID: playlist, playlistDigest: "d2") == nil)
        #expect(try rawAccounts(service) == ["epg-header.\(playlist.uuidString)"])

        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "epg-header.\(playlist.uuidString)",
            kSecAttrSynchronizable as String: kCFBooleanTrue as Any
        ]
        // Als synchronisierbares Item darf die Kopf-Adresse nicht existieren.
        #expect(SecItemCopyMatching(query as CFDictionary, nil) == errSecItemNotFound)
        query[kSecAttrSynchronizable as String] = kCFBooleanFalse as Any
        #expect(SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess)

        try store.forget(sourceID: playlist)
        #expect(try store.recall(sourceID: playlist, playlistDigest: "d1") == nil)
        try store.forget(sourceID: playlist)
        #expect(try rawAccounts(service).isEmpty)
    }

    @MainActor @Test func aScopedResetDeletesHeaderAddressesBecauseTheyAreNotPreserved() throws {
        let service = service()
        defer { cleanUp(service) }
        let preserved = AppResetController.makeKeychainReset().preservedAccounts
        #expect(!preserved.contains { $0.hasPrefix("epg-header.") })

        let store = headerStore(service)
        let playlist = UUID()
        try store.remember(sourceID: playlist, playlistDigest: "d1", rawValue: "https://epg.test/a.xml")
        try KeychainScopedDeletion.deleteAll(service: service, keepingAccounts: preserved.isEmpty ? ["bewahrt"] : preserved)
        #expect(try store.recall(sourceID: playlist, playlistDigest: "d1") == nil)
        #expect(try rawAccounts(service).isEmpty)
    }

    @Test func aHeaderWriteDuringAResetLeavesNothingInTheRealKeychain() throws {
        let service = service()
        defer { cleanUp(service) }
        let store = headerStore(service)
        let gate = ActivityQuiesce()
        gate.engage()
        ActivityQuiesce.$current.withValue(gate) {
            #expect(throws: ActivityQuiesced.self) { try store.remember(sourceID: UUID(), playlistDigest: "d1", rawValue: "https://a.test/x.xml") }
        }
        #expect(try rawAccounts(service).isEmpty)
    }

    private func accessibility(of account: String, service: String) -> String? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        query[kSecReturnData as String] = false
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let attributes = item as? [String: Any] else { return nil }
        return attributes[kSecAttrAccessible as String] as? String
    }

    /// Die Kopf-Adresse ist `…ThisDeviceOnly` und bleibt es — auch nach der Stufen-
    /// Wanderung des App-Starts. Ein gewöhnliches Konto desselben Dienstes wandert dagegen weiter.
    @Test func aHeaderAddressStaysThisDeviceOnlyThroughTheStartMigration() throws {
        let service = service()
        defer { cleanUp(service) }
        let store = headerStore(service)
        let playlist = UUID()
        let account = "epg-header.\(playlist.uuidString)"
        let thisDeviceOnly = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        try store.remember(sourceID: playlist, playlistDigest: "d1", rawValue: "https://epg.test/a.xml")
        #expect(accessibility(of: account, service: service) == thisDeviceOnly)
        // Überschreiben setzt die Stufe erneut.
        try store.remember(sourceID: playlist, playlistDigest: "d1", rawValue: "https://epg.test/b.xml")
        #expect(accessibility(of: account, service: service) == thisDeviceOnly)

        // Ein gewöhnliches Konto auf einer anderen Stufe, damit die Wanderung etwas zu tun hat.
        let ordinary = UUID().uuidString
        SecItemAdd([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: ordinary,
            kSecValueData as String: Data("x".utf8),
            kSecAttrSynchronizable as String: false,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked
        ] as CFDictionary, nil)

        let outcome = KeychainAccessibilityMigration.run(service: service)
        #expect(outcome.migrated == 1)
        // B-950: Ein gerätelokales Konto wandert auf die gerätelokale Stufe, nicht auf die backup-fähige.
        #expect(accessibility(of: ordinary, service: service) == KeychainAccessibilityMigration.target(synchronizable: false))
        #expect(accessibility(of: account, service: service) == thisDeviceOnly)
        #expect(try store.recall(sourceID: playlist, playlistDigest: "d1") == "https://epg.test/b.xml")
    }
}

/// B-905 PR 5c (Plan §23.5): Der Abgleich über **dieselben Einstiege wie die Wurzelansicht** (`EPGCoordinatorEntry`,
/// `EPGReconcileTriggerID`) — mit echtem Schlüsselbund unter eigenem Dienst, nie dem der App. Der Freigabeschalter des
/// Builds bleibt `false`; die Tests öffnen ihn je Cache (`setSourcesGateForTesting`) und nie global.
@Suite(.serialized) @MainActor struct EPGReconcileHostedTests {
    func makeService() -> String { "de.lokalwerk.iptv.tests.b905.pr5c.\(UUID().uuidString)" }

    func cleanUp(_ service: String) {
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
        ] as CFDictionary)
    }

    func store(_ service: String) -> EPGAddressStore {
        EPGAddressStore(backend: KeychainEPGAddressAccounts(service: service, synchronizable: true))
    }

    func row(_ kind: EPGChangeKind, _ entry: UUID, counter: Int = 0, at seconds: TimeInterval = 0, version: UUID? = nil) -> EPGChangeRow {
        EPGChangeRow(
            changeID: UUID(), entryID: entry, kindRaw: kind.rawValue, counter: counter,
            createdAt: Date(timeIntervalSince1970: 1_800_000_000 + seconds), displayName: kind == .create ? "Q" : nil,
            addressVersionID: version, flag: kind == .create ? true : nil, intervalHours: nil, sortIndex: kind == .create ? 0 : nil,
            legacyPlaylistSourceID: nil
        )
    }

    func insert(_ rows: [EPGChangeRow], into container: ModelContainer) throws {
        let context = ModelContext(container)
        for row in rows { context.insert(row.makeModel()) }
        try context.save()
    }

    func triggerID(_ container: ModelContainer, isActive: Bool = true) throws -> EPGReconcileTriggerID {
        let context = ModelContext(container)
        return .make(
            changes: try context.fetch(FetchDescriptor<EPGSourceChange>()),
            sources: try context.fetch(FetchDescriptor<Source>()), isActive: isActive, isTreeEnabled: true
        )
    }

    // MARK: - A-03 Auslöser

    @Test func triggerIDChangesWithEveryDeliveredRow() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let before = try triggerID(container)
        try insert([row(.create, UUID(), version: UUID())], into: container)
        let after = try triggerID(container)
        #expect(before != after)
        #expect(try triggerID(container) == after, "gleiche Zeilen, gleiche Kennung")
    }

    @Test func triggerIDChangesWhenRowsAreReplacedByAsManyNewOnes() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        try insert((0..<4).map { row(.create, UUID(), at: Double($0), version: UUID()) }, into: container)
        let before = try triggerID(container)
        let context = ModelContext(container)
        let victim = try #require(try context.fetch(FetchDescriptor<EPGSourceChange>()).first)
        context.delete(victim)
        try context.save()
        try insert([row(.create, UUID(), at: 99, version: UUID())], into: container)

        let after = try triggerID(container)
        #expect(ModelContext(container).fetchCountOrZero(EPGSourceChange.self) == 4, "gleich viele Zeilen")
        #expect(before != after, "andere Zeilen: andere Kennung")
    }

    @Test func triggerIDFollowsALocalAndARemoteChangeOfTheLegacyMarkerWithIdenticalIDs() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let playlist = Source(kind: .m3uURL, displayName: "P")
        let local = ModelContext(container)
        local.insert(playlist)
        try local.save()
        let id = playlist.id
        let unmarked = try triggerID(container)

        // Lokal: derselbe Kontext setzt das Marker-Altfeld.
        playlist.epgOverrideSetAt = .now
        try local.save()
        let marked = try triggerID(container)
        #expect(unmarked != marked, "lokaler Feldwechsel bei gleicher Kennung")

        // Fern: Ein anderer Kontext (wie die Zustellung aus iCloud) nimmt das Feld wieder weg.
        let remote = ModelContext(container)
        for source in try remote.fetch(FetchDescriptor<Source>(predicate: #Predicate { $0.id == id })) { source.epgOverrideSetAt = nil }
        try remote.save()
        #expect(try triggerID(container) == unmarked, "ferner Feldwechsel bei gleicher Kennung")
    }

    @Test func triggerIDChangesWhenTheSceneBecomesActive() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        #expect(try triggerID(container, isActive: false) != triggerID(container, isActive: true), "R3-6: jeder Wechsel in den Vordergrund")
    }

    // MARK: - A-02 / A23 über den App-Einstieg

    func settles(_ coordinator: EPGRefreshCoordinator) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline {
            if await coordinator.isReconcileIdle { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    // MARK: - A-22 Wiederaufnahme beim Start

    @Test func recoveryRunsOncePerProcessOnStart() async throws {
        let service = makeService()
        defer { cleanUp(service) }
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let addresses = store(service)
        EPGCoordinatorEntry.resetStartRecoveryForTesting()
        defer { EPGCoordinatorEntry.resetStartRecoveryForTesting() }
        let entry = UUID(), version = UUID()
        try addresses.markPending(entryID: entry, version: version)
        try addresses.save(entryID: entry, address: "https://verwaist.example.test/x.xml", version: version)

        #expect(await EPGCoordinatorEntry.recoverPendingWritesOnceAtStart(
            container: container, addressStore: addresses, gateIsOpen: false
        ) == nil, "Schalter zu: nichts")
        #expect(addresses.versionState(entryID: entry, version: version) == .present)

        #expect(await EPGCoordinatorEntry.recoverPendingWritesOnceAtStart(
            container: container, addressStore: addresses, gateIsOpen: true
        ) == 1, "Vermerk ohne Zeile: die Fassung fällt")
        #expect(addresses.versionState(entryID: entry, version: version) == .absent)
        #expect(try addresses.pendingWrites().isEmpty)

        // Ein neuer Rest im selben Prozess bleibt bis zum nächsten Start liegen: einmal je Prozess.
        let second = UUID()
        try addresses.markPending(entryID: entry, version: second)
        try addresses.save(entryID: entry, address: "https://verwaist.example.test/y.xml", version: second)
        #expect(await EPGCoordinatorEntry.recoverPendingWritesOnceAtStart(
            container: container, addressStore: addresses, gateIsOpen: true
        ) == nil)
        #expect(addresses.versionState(entryID: entry, version: second) == .present)
    }

    // MARK: - A-24 echter Schlüsselbund: lokaler Reset

    @Test func afterACrashAndALocalResetNoVersionWithoutARowRemains() async throws {
        let service = makeService()
        defer { cleanUp(service) }
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let addresses = store(service)
        let entry = UUID(), version = UUID()
        try addresses.markPending(entryID: entry, version: version)
        try addresses.save(entryID: entry, address: "https://verwaist.example.test/x.xml", version: version)

        // Ohne Wiederaufnahme: Die lokale Löschung nimmt den Vermerk mit, die synchronisierte Fassung bleibt verwaist.
        try KeychainLocalDeletion.deleteAll(service: service)
        #expect(addresses.versionState(entryID: entry, version: version) == .present, "die Voraussetzung am echten Schlüsselbund")
        #expect(try addresses.pendingWrites().isEmpty)

        // Mit dem Port, in der Reihenfolge des Schritts: erst klären, dann lokal löschen.
        let second = UUID()
        try addresses.markPending(entryID: entry, version: second)
        try addresses.save(entryID: entry, address: "https://verwaist.example.test/y.xml", version: second)
        try await EPGResetRecovery(container: container, addressStore: addresses).recoverPendingEPGWrites()
        try KeychainLocalDeletion.deleteAll(service: service)

        #expect(addresses.versionState(entryID: entry, version: second) == .absent, "kein epg.*-Konto ohne Zeile")
        #expect(try addresses.pendingWrites().isEmpty)
    }

    // MARK: - A-28 (C24) über den App-Einstieg

    @Test func c24TheAdoptedSourceLoadsAfterItsPlaylistIsGone() async throws {
        let service = makeService()
        defer { cleanUp(service) }
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let addresses = store(service)
        let cache = ChannelCacheRepository.make(modelContainer: container)
        cache.setSourcesGateForTesting(true)
        cache.setEPGAddressStoreForTesting(addresses)
        defer { EPGRefreshCoordinator.release(container: container) }
        // Es gibt keine Playlist mehr (die letzte ist gelöscht); eine externe Quelle bleibt wirksam.
        let entry = try await EPGSourceRepository(modelContainer: container, addressStore: addresses)
            .create(name: "Extern", address: "https://epg.example.test/guide.xml")
        let downloads = Mutex(0)
        let download: @Sendable (URL, Int, Bool) async throws -> URL = { _, _, _ in
            downloads.withLock { $0 += 1 }
            let start = Date.now.addingTimeInterval(3600)
            let stop = start.addingTimeInterval(1800)
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.timeZone = TimeZone(secondsFromGMT: 0)
            format.dateFormat = "yyyyMMddHHmmss"
            let xml = "<tv><programme start=\"\(format.string(from: start)) +0000\" stop=\"\(format.string(from: stop)) +0000\" "
                + "channel=\"ex.de\"><title>Extern</title></programme></tv>"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("c24-\(UUID().uuidString).xml")
            try Data(xml.utf8).write(to: url)
            return url
        }

        let reports = await EPGCoordinatorEntry.runAutomaticPass(
            container: container, activePlaylist: nil, network: .unmetered, now: .now, cache: cache, download: download
        )

        #expect(reports.map(\.target) == [.external(entryID: entry)])
        #expect(reports.first?.result == .updated(count: 1, truncated: false), "lädt ohne aktive Playlist im nächsten Durchlauf")
        #expect(downloads.withLock { $0 } == 1)
    }
}

private extension ModelContext {
    func fetchCountOrZero<T: PersistentModel>(_ type: T.Type) -> Int { (try? fetchCount(FetchDescriptor<T>())) ?? 0 }
}

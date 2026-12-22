import Foundation
import Security
import SwiftData
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-905 PR 5a: Gerätebindung, Bindung an die aktuelle Playlist und
/// Auftrag.
@Suite struct EPGHeaderAddressBindingTests {
    static let header = HeaderTestSupport.header
    static let otherHeader = HeaderTestSupport.otherHeader
    typealias Fixture = HeaderTestSupport.Fixture

    private static func playlist(header: String?) -> String { HeaderTestSupport.playlist(header: header) }
    private static var xmltv: String { HeaderTestSupport.xmltv }

    // MARK: - Klasse „nur lesen, wenn nachweislich zur aktuellen Playlist“

    @Test func aChangedPlaylistAddressWithoutANewImportNeverFetchesTheOldFeed() async throws {
        let fx = try Fixture()
        _ = try await fx.importer(playlistHeader: Self.header).0.import(fx.source)
        #expect(try await fx.origin() == "header")
        try fx.changePlaylistAddress(to: "https://other-provider.example/playlist.m3u")

        let (refresher, requests) = fx.importer(playlistHeader: nil)
        #expect(try await refresher.refreshProgrammes(fx.source) == .unavailable)
        #expect(requests.paths.isEmpty)
    }

    @Test func aPlaylistChangeBetweenFetchAndRememberStoresNothing() async throws {
        let fx = try Fixture()
        let credentials = fx.credentials
        let reference = try #require(fx.source.credentialRef)
        let moved = try #require(M3UCredentialPayload.secretData(
            playlistURL: "https://other-provider.example/playlist.m3u", epgOverrideURL: nil
        ))
        let list = Self.playlist(header: Self.header)
        // Während des Playlist-Abrufs ersetzt jemand die Adresse (Bearbeiten-Maske).
        let transport = HTTPTransport { url in
            if url.path.hasSuffix(".xml") { return Data(Self.xmltv.utf8) }
            try credentials.save(credentialRef: reference, secret: moved)
            return Data(list.utf8)
        }
        let importer = SourceImporter(transport: transport, store: credentials, cache: fx.cache)
        _ = try await importer.import(fx.source)
        #expect(fx.backend.count == 0)
    }

    @Test func aFailedOverwriteBlocksTheHeaderFetchAcrossRepositoryInstances() async throws {
        let fx = try Fixture()
        let importing = fx.makeCache()
        _ = try await fx.importer(playlistHeader: Self.header, cache: importing).0.import(fx.source)
        fx.backend.setFailWrites(true)
        fx.backend.setFailRemovals(true)
        _ = try await fx.importer(playlistHeader: Self.otherHeader, cache: importing).0.import(fx.source)
        fx.backend.setFailWrites(false)
        fx.backend.setFailRemovals(false)
        // Der alte Kopf A liegt noch, ist aber gesperrt — auch für eine NEUE Instanz, wie der stille Abruf der App.
        #expect(try fx.remembered() == Self.header)
        let (refresher, requests) = fx.importer(playlistHeader: nil, cache: fx.makeCache())
        #expect(try await refresher.refreshProgrammes(fx.source) == .unavailable)
        #expect(requests.paths.isEmpty)
        // Ein späterer Import (weitere Instanz), der den Abgleich schafft, hebt die Sperre für alle auf.
        _ = try await fx.importer(playlistHeader: Self.otherHeader, cache: fx.makeCache()).0.import(fx.source)
        let (again, againRequests) = fx.importer(playlistHeader: nil, cache: fx.makeCache())
        #expect(try await again.refreshProgrammes(fx.source) == .refreshed(programmeCount: 1))
        #expect(againRequests.paths == ["/other.xml"])
    }

    @Test func aFailedForgetFallsBackToATombstone() async throws {
        let fx = try Fixture()
        _ = try await fx.importer(playlistHeader: Self.header).0.import(fx.source)
        fx.backend.setFailRemovals(true)
        _ = try await fx.importer(playlistHeader: nil).0.import(fx.source)
        fx.backend.setFailRemovals(false)
        // Das Löschen scheiterte, der Grabstein steht: Der alte Kopf ist auch nach einem Neustart
        // (neues Repository, keine Sperre im Speicher) unbrauchbar.
        #expect(try fx.record()?.rawValue == "")
        // Ein Neustart: Die Sperre im Speicher ist weg, der Grabstein im Schlüsselbund bleibt.
        EPGHeaderLedger.lift(fx.source.id)
        let restarted = ChannelCacheRepository.make(modelContainer: fx.container)
        restarted.setSourcesGateForTesting(true)
        restarted.setEPGHeaderAddressStoreForTesting(EPGHeaderAddressStore(backend: fx.backend))
        #expect(restarted.recalledHeaderAddress(sourceID: fx.source.id, playlistDigest: fx.playlistDigest()) == nil)
    }

    // MARK: - Auftrag

    private static let feedA = "https://epg.example.test/a.xml"
    private static let feedB = "https://epg.example.test/b.xml"

    private func titledImporter(_ fx: Fixture, header: String?) -> SourceImporter {
        let list = Self.playlist(header: header)
        let transport = HTTPTransport { url in
            func feed(_ title: String) -> Data {
                Data(Self.xmltv.replacingOccurrences(of: "Neue Sendung", with: title).utf8)
            }
            if url.path == "/a.xml" { return feed("Sendung A") }
            if url.path == "/b.xml" { return feed("Sendung B") }
            return Data(list.utf8)
        }
        return SourceImporter(transport: transport, store: fx.credentials, cache: fx.cache)
    }

    @Test func aSilentRunThatReadHeaderADoesNotDisplaceAnOrderOfAFullImportWithHeaderB() async throws {
        let fx = try Fixture()
        _ = try await titledImporter(fx, header: Self.feedA).import(fx.source)
        let silent = titledImporter(fx, header: nil)
        let admission = try await fx.cache.beginPlaylistRefreshAttempt(
            storeID: fx.source.id, at: Date(), orderGuard: fx.cache.orderCheck, expectedWrite: .legacyPath,
            select: { [digest = fx.playlistDigest(), cache = fx.cache, id = fx.source.id] in
                PlaylistRefreshSelection(
                    value: cache.recalledHeaderAddress(sourceID: id, playlistDigest: digest), headerGeneration: nil
                )
            }
        )
        guard case .admitted(let order, let selected) = admission else {
            Issue.record("nicht zugelassen")
            return
        }
        #expect(selected == Self.feedA)

        // Der Vollimport mit Kopf B kommt danach: Er entwertet die Kennung des stillen Laufs.
        let full = try await titledImporter(fx, header: Self.feedB).import(fx.source)
        #expect(full.epgSkipped == false)
        #expect(try ModelContext(fx.container).fetch(FetchDescriptor<CachedSourceMeta>()).first?.lastProgrammeAttemptID != order.attemptID)

        // Der stille Lauf schreibt jetzt trotzdem — mit Feed A und seiner alten Kennung. A darf nichts ändern.
        let result = try await silent.runEPGStage(
            from: [try #require(URL(string: Self.feedA))], sourceID: fx.source.id,
            timing: ImportTimingRecorder(sourceID: fx.source.id, route: ImportTimingRoute(.m3uURL)),
            onEvent: nil, epgOrigin: .set("header"), expectedWrite: .legacyPath, admittedOrder: order
        )
        #expect(result.failed)
        #expect(try await fx.cache.programmes(sourceID: fx.source.id).map(\.title) == ["Sendung B"])
    }

    @Test func aSilentRunAfterTheFullImportReadsHeaderBAndTheOrderOfBStaysValid() async throws {
        let fx = try Fixture()
        _ = try await titledImporter(fx, header: Self.feedA).import(fx.source)
        let full = try await titledImporter(fx, header: Self.feedB).import(fx.source)
        #expect(full.epgSkipped == false)
        let refresher = titledImporter(fx, header: nil)
        #expect(try await refresher.refreshProgrammes(fx.source) == .refreshed(programmeCount: 1))
        #expect(try await fx.cache.programmes(sourceID: fx.source.id).map(\.title) == ["Sendung B"])
    }

    @Test func everyFullImportStartInvalidatesARunningOrderEvenWithoutAFeed() async throws {
        let fx = try Fixture()
        _ = try await titledImporter(fx, header: Self.feedA).import(fx.source)
        func admit() async throws -> EPGOrder {
            let admission = try await fx.cache.beginPlaylistRefreshAttempt(
                storeID: fx.source.id, at: Date(), orderGuard: fx.cache.orderCheck, expectedWrite: .legacyPath,
                select: { PlaylistRefreshSelection(value: true, headerGeneration: nil) }
            )
            guard case .admitted(let order, _) = admission else { throw HeaderTestFailure() }
            return order
        }
        func valid(_ order: EPGOrder) throws -> Bool { try order.isStillValid(in: ModelContext(fx.container)) }
        var order = try await admit()
        guard case .run = try await fx.start(header: Self.feedB) else {
            Issue.record("kein Auftrag")
            return
        }
        #expect(try !valid(order))
        order = try await admit()
        guard case .run = try await fx.start(header: nil) else {
            Issue.record("kein Auftrag")
            return
        }
        #expect(try !valid(order))
        // Auch der Ausgang ohne Auftrag (eigene Adresse fehlt hier) entwertet und gleicht den Kopf ab.
        order = try await admit()
        guard case .customAddressMissing = try await fx.start(header: Self.feedA, overrideExpected: true) else {
            Issue.record("kein customAddressMissing")
            return
        }
        #expect(try !valid(order))
        #expect(try fx.remembered() == Self.feedA)
    }

    // MARK: - Gerätebindung

    /// B-950 (vorher je Konto): Die Stufe folgt dem Synchronizable-Flag. Kopf-Adressen,
    /// Vermerke und Apple-TV-Fassungen liegen gerätelokal und tragen `…ThisDeviceOnly`; nur eine
    /// synchronisierte Fassung trägt die Stufe der iCloud-Keychain.
    @Test func theLevelFollowsTheSyncFlagNotTheAccountName() {
        let thisDeviceOnly = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        #expect(KeychainAccessibilityMigration.target(synchronizable: false) == thisDeviceOnly)
        #expect(KeychainAccessibilityMigration.target == (kSecAttrAccessibleAfterFirstUnlock as String))
    }

    @Test func theStartMigrationKeepsLocalAccountsOnThisDevice() {
        let thisDeviceOnly = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        let backupLevel = KeychainAccessibilityMigration.target
        func row(_ account: String, _ level: String?, synchronizable: Bool?) -> [String: Any] {
            var row: [String: Any] = [kSecAttrAccount as String: account]
            if let level { row[kSecAttrAccessible as String] = level }
            if let synchronizable { row[kSecAttrSynchronizable as String] = synchronizable }
            return row
        }
        let local = [
            EPGHeaderAddressAccount.account(sourceID: UUID()),
            EPGAddressAccount.pending(entryID: UUID(), version: UUID()),
            EPGAddressAccount.version(entryID: UUID(), version: UUID()),
            "presence.deviceID",
            UUID().uuidString
        ]
        for account in local {
            // Gerätelokal und schon richtig: nichts zu tun.
            #expect(KeychainAccessibilityMigration.shouldMigrate(row(account, thisDeviceOnly, synchronizable: false)) == false)
            // Gerätelokal auf der backup-fähigen Stufe (Bestand vor B-950): wird gerätegebunden.
            #expect(KeychainAccessibilityMigration.shouldMigrate(row(account, backupLevel, synchronizable: false)))
            #expect(KeychainAccessibilityMigration.expectedLevel(row(account, backupLevel, synchronizable: false)) == thisDeviceOnly)
            // Ohne Flag-Angabe gilt das Item als gerätelokal, ohne Stufe als migrationsbedürftig.
            #expect(KeychainAccessibilityMigration.expectedLevel(row(account, nil, synchronizable: nil)) == thisDeviceOnly)
            #expect(KeychainAccessibilityMigration.shouldMigrate(row(account, nil, synchronizable: nil)))
        }
        // Gegenprobe: Ein synchronisiertes Konto bleibt auf der Stufe der iCloud-Keychain.
        let synced = EPGAddressAccount.version(entryID: UUID(), version: UUID())
        #expect(KeychainAccessibilityMigration.shouldMigrate(row(synced, backupLevel, synchronizable: true)) == false)
        #expect(KeychainAccessibilityMigration.expectedLevel(row(synced, thisDeviceOnly, synchronizable: true)) == backupLevel)
    }
}

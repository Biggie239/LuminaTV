import Foundation
import OSLog
import Security
import SwiftData
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-905 PR 5a (E8 b): Kopf-Adressen gerätelokal merken und einzeln abrufen (Plan §7.1, §8 Nr. 2, 5, 13, 15).
@Suite struct EPGHeaderAddressTests {
    static let header = HeaderTestSupport.header
    static let otherHeader = HeaderTestSupport.otherHeader
    typealias Fixture = HeaderTestSupport.Fixture
    typealias Requests = HeaderTestSupport.Requests

    // MARK: - Merken beim Import

    @Test func theFullImportRemembersTheHeaderAddressOnThisDeviceOnly() async throws {
        let fx = try Fixture()
        let (importer, _) = fx.importer(playlistHeader: Self.header)
        _ = try await importer.import(fx.source)

        #expect(try fx.remembered() == Self.header)
        // Gebunden an die Playlist — als Abdruck, nie als Adresse.
        #expect(try fx.record()?.playlistDigest == fx.playlistDigest())
        let stored = try String(data: fx.backend.read(account: fx.account), encoding: .utf8) ?? ""
        #expect(!stored.contains("provider.example"))
        #expect(fx.backend.isLocal(account: fx.account) == true)
        #expect(fx.backend.syncableAccounts().isEmpty)
        #expect(fx.backend.count == 1)
    }

    @Test func aChangedHeaderOverwritesAndAMissingHeaderDeletes() async throws {
        let fx = try Fixture()
        _ = try await fx.importer(playlistHeader: Self.header).0.import(fx.source)
        _ = try await fx.importer(playlistHeader: Self.otherHeader).0.import(fx.source)
        #expect(try fx.remembered() == Self.otherHeader)
        #expect(fx.backend.count == 1)

        _ = try await fx.importer(playlistHeader: nil).0.import(fx.source)
        #expect(fx.backend.count == 0)
    }

    @Test(arguments: ["guide.xml", "ftp://epg.example.test/g.xml", "   "])
    func anUnusableHeaderIsNotRemembered(_ raw: String) async throws {
        let fx = try Fixture()
        try fx.plant(raw: Self.header)
        _ = try await fx.importer(playlistHeader: raw).0.import(fx.source)
        #expect(fx.backend.count == 0)
    }

    @Test func aClosedSwitchWritesAndReadsNothing() async throws {
        let fx = try Fixture(gateOpen: false)
        let (importer, _) = fx.importer(playlistHeader: Self.header)
        _ = try await importer.import(fx.source)
        #expect(fx.backend.count == 0)

        // Selbst ein vorhandener Eintrag bleibt bei geschlossenem Schalter ungelesen: die Erneuerung
        // überspringt wie vor B-905.
        try fx.plant(raw: Self.header)
        let (refresher, requests) = fx.importer(playlistHeader: Self.header)
        let outcome = try await refresher.refreshProgrammes(fx.source)
        #expect(outcome == .unavailable)
        #expect(requests.paths.isEmpty)
    }

    @Test func theHeaderIsNeitherInTheStoreRowsNorInTheCatalog() async throws {
        let fx = try Fixture()
        _ = try await fx.importer(playlistHeader: Self.header).0.import(fx.source)
        let context = ModelContext(fx.container)
        let metas = try context.fetch(FetchDescriptor<CachedSourceMeta>())
        let sources = try context.fetch(FetchDescriptor<Source>())
        let dump = "\(metas.map { String(describing: $0.epgOriginRaw) }) \(sources.map(\.displayName))"
        for part in ["GEHEIM123", "epg.example.test", "token"] { #expect(!dump.contains(part)) }
        let programmes = try await fx.cache.programmes(sourceID: fx.source.id)
        #expect(programmes.allSatisfy { !$0.title.contains("GEHEIM123") })
    }

    // MARK: - Erneuerung ohne Playlist-Abruf

    @Test func theRefreshUsesTheRememberedHeaderAndFetchesOnlyTheFeed() async throws {
        let fx = try Fixture()
        _ = try await fx.importer(playlistHeader: Self.header).0.import(fx.source)
        #expect(try await fx.origin() == "header")

        let (refresher, requests) = fx.importer(playlistHeader: nil)
        let outcome = try await refresher.refreshProgrammes(fx.source)

        #expect(outcome == .refreshed(programmeCount: 1))
        #expect(requests.paths == ["/guide.xml"])
        #expect(try await fx.origin() == "header")
    }

    @Test func aHeaderPlaylistFromAnotherDeviceWithoutARememberedAddressStillSkips() async throws {
        let fx = try Fixture()
        _ = try await fx.importer(playlistHeader: Self.header).0.import(fx.source)
        try fx.backend.remove(account: fx.account)

        let (refresher, requests) = fx.importer(playlistHeader: Self.header)
        #expect(try await refresher.refreshProgrammes(fx.source) == .unavailable)
        #expect(requests.paths.isEmpty)
    }

    @Test func anUnreadableRememberedAddressSkipsInsteadOfGuessing() async throws {
        let fx = try Fixture()
        _ = try await fx.importer(playlistHeader: Self.header).0.import(fx.source)
        fx.backend.setFailReads(true)
        let (refresher, requests) = fx.importer(playlistHeader: nil)
        #expect(try await refresher.refreshProgrammes(fx.source) == .unavailable)
        #expect(requests.paths.isEmpty)
    }

    @Test func theOrderOfTheAddressChoiceStaysCustomThenHeaderThenDerivation() async throws {
        // Eigene Adresse schlägt Kopf.
        let custom = try Fixture(epgOverride: "https://custom.example.test/mine.xml")
        _ = try await custom.importer(playlistHeader: Self.header).0.import(custom.source)
        #expect(try await custom.origin() == "custom")
        let (customRefresh, customRequests) = custom.importer(playlistHeader: nil)
        _ = try await customRefresh.refreshProgrammes(custom.source)
        #expect(customRequests.paths == ["/mine.xml"])

        // Kopf schlägt Ableitung.
        let derived = try Fixture(secret: "https://provider.example/get.php?username=a&password=b")
        _ = try await derived.importer(playlistHeader: Self.header).0.import(derived.source)
        let (headerRefresh, headerRequests) = derived.importer(playlistHeader: nil)
        _ = try await headerRefresh.refreshProgrammes(derived.source)
        #expect(headerRequests.paths == ["/guide.xml"])

        // Ohne Kopf bleibt die Ableitung.
        _ = try await derived.importer(playlistHeader: nil).0.import(derived.source)
        let (derivedRefresh, derivedRequests) = derived.importer(playlistHeader: nil)
        _ = try await derivedRefresh.refreshProgrammes(derived.source)
        #expect(derivedRequests.paths == ["/xmltv.php"])
        #expect(try await derived.origin() == "derived")
    }

    // MARK: - Löschen

    @Test func deletingThePlaylistRemovesItsRememberedAddressOnly() async throws {
        let fx = try Fixture()
        _ = try await fx.importer(playlistHeader: Self.header).0.import(fx.source)
        let foreign = EPGHeaderAddressAccount.account(sourceID: UUID())
        fx.backend.inject(account: foreign, data: Data(Self.otherHeader.utf8))

        try await fx.cache.removeAll(sourceID: fx.source.id)

        #expect(try fx.backend.accounts() == [foreign])
    }

    @Test func aFailedAddressRemovalNeverBlocksDeletingThePlaylist() async throws {
        let fx = try Fixture()
        _ = try await fx.importer(playlistHeader: Self.header).0.import(fx.source)
        fx.backend.setFailRemovals(true)
        _ = try await fx.cache.removeAll(sourceID: fx.source.id)
        #expect(try await fx.cache.channels(sourceID: fx.source.id).isEmpty)
    }

    @Test func aStartForAnAlreadyDeletedPlaylistThrowsAndWritesNothing() async throws {
        let fx = try Fixture()
        let context = ModelContext(fx.container)
        let id = fx.source.id
        try context.delete(model: Source.self, where: #Predicate { $0.id == id })
        try context.save()
        await #expect(throws: ImportError.self) {
            _ = try await fx.start(header: Self.header)
        }
        #expect(fx.backend.count == 0)
    }

    // MARK: - Reset

    @Test func theAccountIsNotInTheFassungsSchemeSoNoSourceCleanupTouchesIt() throws {
        let fx = try Fixture()
        try fx.plant(raw: Self.header)
        #expect(EPGAddressAccount.parseVersion(fx.account) == nil)
        #expect(EPGAddressAccount.parsePending(fx.account) == nil)
        #expect(EPGAddressAccount.entryID(ofVersionAccount: fx.account) == nil)
        let store = EPGAddressStore(backend: fx.backend)
        #expect(try store.purgeVersions(ofEntries: [fx.source.id]) == 0)
        try store.deleteAll(entryID: fx.source.id)
        #expect(fx.backend.count == 1)
    }

    @Test func aResetBeforeTheWriteWritesNothing() async throws {
        let fx = try Fixture()
        let gate = ActivityQuiesce()
        gate.engage()
        await ActivityQuiesce.$current.withValue(gate) {
            await #expect(throws: ActivityQuiesced.self) {
                _ = try await fx.start(header: Self.header)
            }
        }
        #expect(fx.backend.count == 0)
    }

    @Test func aResetDuringTheWriteRemovesTheOwnRow() async throws {
        let fx = try Fixture()
        let gate = ActivityQuiesce()
        fx.backend.setAfterWrite { account in
            if account.hasPrefix("epg-header.") { gate.engage() }
        }
        await ActivityQuiesce.$current.withValue(gate) {
            await #expect(throws: ActivityQuiesced.self) {
                _ = try await fx.start(header: Self.header)
            }
        }
        #expect(fx.backend.count == 0)
    }

    // MARK: - Protokoll (Plan §8 Nr. 2, 5)

    @Test func noLogLineCarriesTheAddress() async throws {
        let fx = try Fixture()
        let started = Date()
        _ = try await fx.importer(playlistHeader: Self.header).0.import(fx.source)
        // Der Fehlerpfad („Merken scheitert“) schreibt ebenfalls nur Typ, Domäne und Code.
        fx.backend.setFailRemovals(true)
        _ = try await fx.importer(playlistHeader: nil).0.import(fx.source)
        _ = try await fx.importer(playlistHeader: Self.header).0.refreshProgrammes(fx.source)

        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let position = store.position(date: started.addingTimeInterval(-1))
        let lines = try store.getEntries(at: position).compactMap { ($0 as? OSLogEntryLog)?.composedMessage }
        // Gegenprobe: Das Protokoll ist lesbar und enthält die Zeilen dieses Laufs (sonst bewiese der Test nichts).
        #expect(lines.contains { $0.contains(fx.source.id.uuidString) })
        for part in ["GEHEIM123", "GEHEIM456", "epg.example.test", "guide.xml", "token="] {
            #expect(!lines.contains { $0.contains(part) })
        }
    }
}

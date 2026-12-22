import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-905 PR 5a: Der getorte M3U-EPG-Start. Ein Kopf-Abgleich wird nur wirksam,
/// wenn er zum aktuellen Playlist-Stand **und** zum aktuellen Auftrag gehört; jeder Fehler auf dem Weg
/// sperrt den alten Kopf für alle Leser.
@Suite struct EPGHeaderAddressStartTests {
    static let headerA = "https://epg.example.test/a.xml"
    static let headerB = "https://epg.example.test/b.xml"
    typealias Fixture = HeaderTestSupport.Fixture

    // MARK: - Überholter Lauf: keine Mutation

    @Test func aLateRunOfTheOldPlaylistChangesNothingAndLeavesTheNewHeaderAndOrdersAlone() async throws {
        let fx = try Fixture()
        let oldDigest = fx.playlistDigest()
        // Die Playlist-Adresse wechselt, der Import der neuen Playlist speichert seinen Kopf.
        try fx.changePlaylistAddress(to: "https://other-provider.example/playlist.m3u")
        let newDigest = fx.playlistDigest("https://other-provider.example/playlist.m3u")
        guard case .run(let current, _) = try await fx.start(
            header: Self.headerB, playlistDigest: newDigest, identity: .current(digest: newDigest)
        ) else {
            Issue.record("kein Auftrag")
            return
        }
        let attemptBefore = try fx.attemptID()
        let recordBefore = try fx.record()

        // Der alte Lauf kehrt zurück — mit Kopf A und dem alten Abdruck. Die jetzige Identität ist die neue.
        let late = try await fx.start(header: Self.headerA, playlistDigest: oldDigest, identity: .current(digest: newDigest))
        guard case .superseded = late else {
            Issue.record("nicht überholt")
            return
        }
        #expect(try fx.record() == recordBefore)
        #expect(try fx.attemptID() == attemptBefore)
        #expect(try current.isStillValid(in: ModelContext(fx.container)))
        // Auch ein später Lauf OHNE Kopf löscht den Kopf der aktuellen Playlist nicht.
        _ = try await fx.start(header: nil, playlistDigest: oldDigest, identity: .current(digest: newDigest))
        #expect(try fx.record() == recordBefore)
    }

    @Test func anUnreadableCurrentIdentityEndsTheRunWithoutAnyMutation() async throws {
        let fx = try Fixture()
        try fx.plant(raw: Self.headerA)
        let before = try fx.record()
        let attemptBefore = try fx.attemptID()
        guard case .superseded = try await fx.start(header: Self.headerB, identity: .unreadable) else {
            Issue.record("nicht überholt")
            return
        }
        guard case .superseded = try await fx.start(header: nil, identity: .unreadable) else {
            Issue.record("nicht überholt")
            return
        }
        #expect(try fx.record() == before)
        #expect(try fx.attemptID() == attemptBefore)
        // Gegenprobe: Ein bestätigt fehlender Kopf der aktuellen Playlist löscht dagegen.
        guard case .run = try await fx.start(header: nil) else {
            Issue.record("kein Auftrag")
            return
        }
        #expect(fx.backend.count == 0)
    }

    @Test func aTemporarilyUnreadableAccessThroughTheImporterChangesNothing() async throws {
        let fx = try Fixture()
        try fx.plant(raw: Self.headerA)
        let before = try fx.record()
        // Die Nutzlast ist beim Start nicht lesbar: Der Lauf endet als Teilfehler, ohne zu schreiben.
        let credentials = fx.credentials
        let reference = try #require(fx.source.credentialRef)
        let list = HeaderTestSupport.playlist(header: Self.headerB)
        let transport = HTTPTransport { url in
            if url.path.hasSuffix(".xml") { return Data(HeaderTestSupport.xmltv.utf8) }
            try credentials.save(credentialRef: reference, secret: Data("kein-url".utf8))
            return Data(list.utf8)
        }
        let summary = try await SourceImporter(transport: transport, store: credentials, cache: fx.cache).import(fx.source)
        #expect(summary.epgSkipped)
        #expect(try fx.record() == before)
    }

    // MARK: - Tabelle unter dem Tor

    @Test func aTableThatSaysNothingNowLeavesHeaderAndOrderUntouchedEvenIfItSaidSomethingBefore() async throws {
        let table = EPGImportTableTests()
        let fx = try await table.prepare(.defaultNotAdopted, withList: true)
        let backend = MemoryEPGAddressAccounts()
        fx.cache.setEPGHeaderAddressStoreForTesting(EPGHeaderAddressStore(backend: backend))
        let digest = ImportMapping.stableDigest(fx.playlistURLText)
        let input = M3UEPGStartInput(
            customAddress: nil, overrideExpected: false, rawHeaderValue: Self.headerB,
            playlistURL: try #require(URL(string: fx.playlistURLText)), playlistDigest: digest,
            headerTicket: EPGHeaderLedger.issueTicket()
        )
        // Die Vorentscheidung vor dem Tor sagt „schreiben“ …
        #expect(try fx.cache.programmeImportWrite(sourceID: fx.playlist.id) == .legacyPath)
        let attemptBefore = try fx.meta(fx.playlist.id)?.lastProgrammeAttemptID
        // … dann schaltet der Nutzer den Anbieter aus: Unter dem Tor entscheidet die Tabelle neu.
        try await fx.device.repository.setProviderEnabled(playlist: fx.playlist.id, enabled: false)
        let start = try await fx.cache.beginM3UEPGStage(
            sourceID: fx.playlist.id, input: input, identity: { .current(digest: digest) }
        )
        guard case .quiet = start else {
            Issue.record("nicht still")
            return
        }
        #expect(backend.count == 0)
        #expect(try fx.meta(fx.playlist.id)?.lastProgrammeAttemptID == attemptBefore)
    }

    @Test func anUnreadableTableLeavesHeaderAndOrderUntouched() async throws {
        let fx = try Fixture()
        try fx.plant(raw: Self.headerA)
        let before = try fx.record()
        let attemptBefore = try fx.attemptID()
        fx.cache.setChangeRowReadFailureForTesting(HeaderTestFailure())
        let outcome = try await fx.start(header: Self.headerB)
        fx.cache.setChangeRowReadFailureForTesting(nil)
        guard case .unreadable = outcome else {
            Issue.record("nicht unlesbar")
            return
        }
        #expect(try fx.record() == before)
        #expect(try fx.attemptID() == attemptBefore)
        #expect(!EPGHeaderLedger.snapshot(fx.source.id).blocked)
    }

    @Test(arguments: [M3UEPGStartPhase.beforeKeychain, .beforeRegistration])
    func aFailureAnywhereOnTheWayBlocksTheOldHeaderUntilASuccessfulStart(phase: M3UEPGStartPhase) async throws {
        let fx = try Fixture()
        _ = try await fx.importer(playlistHeader: Self.headerA).0.import(fx.source)
        let failing = fx.makeCache()
        await failing.setStartFailureForTest { if $0 == phase { throw HeaderTestFailure() } }
        await #expect(throws: HeaderTestFailure.self) { _ = try await fx.start(header: Self.headerB, cache: failing) }
        #expect(EPGHeaderLedger.snapshot(fx.source.id).blocked)
        #expect(fx.makeCache().recalledHeaderAddress(sourceID: fx.source.id, playlistDigest: fx.playlistDigest()) == nil)
        guard case .run = try await fx.start(header: Self.headerB) else {
            Issue.record("kein Auftrag")
            return
        }
        #expect(!EPGHeaderLedger.snapshot(fx.source.id).blocked)
        #expect(fx.makeCache().recalledHeaderAddress(sourceID: fx.source.id, playlistDigest: fx.playlistDigest()) == Self.headerB)
    }

    // MARK: - Abbruch

    @Test func aCancelledSelectionDoesNotTouchTheOrderOfARunningRefresh() async throws {
        let fx = try Fixture()
        _ = try await fx.importer(playlistHeader: Self.headerA).0.import(fx.source)
        let before = try fx.attemptID()
        let cache = fx.cache
        let id = fx.source.id
        let task = Task {
            try await cache.beginPlaylistRefreshAttempt(
                storeID: id, at: Date(), orderGuard: cache.orderCheck, expectedWrite: .legacyPath,
                select: {
                    withUnsafeCurrentTask { $0?.cancel() }
                    return PlaylistRefreshSelection(value: "feeds", headerGeneration: nil)
                }
            )
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(try fx.attemptID() == before)
    }

    @Test func aCancelledStartChangesNothing() async throws {
        let fx = try Fixture()
        try fx.plant(raw: Self.headerA)
        let before = try fx.record()
        let attemptBefore = try fx.attemptID()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await fx.start(header: Self.headerB)
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(try fx.record() == before)
        #expect(try fx.attemptID() == attemptBefore)
    }

    // MARK: - Header und Kennung gehören zusammen

    @Test(arguments: [true, false])
    func headerAndOrderAlwaysComeFromTheSameStart(withFeedRun: Bool) async throws {
        for _ in 0..<15 {
            let fx = try Fixture()
            let second: String? = withFeedRun ? Self.headerB : nil
            async let first = fx.start(header: Self.headerA)
            async let other = fx.start(header: second)
            let results = try await [first, other]
            // Der Auftrag, der jetzt noch gilt, gehört dem Start, dessen Kopf im Schlüsselbund steht.
            let context = ModelContext(fx.container)
            var winners: [String?] = []
            for (index, result) in results.enumerated() {
                if case .run(let order, _) = result, try order.isStillValid(in: context) {
                    winners.append(index == 0 ? Self.headerA : second)
                }
            }
            #expect(winners.count == 1)
            #expect(try fx.remembered() == winners.first ?? nil)
        }
    }

    // MARK: - Fehler vor dem Schlüsselbund sperren

    @Test func aFailureBeforeTheKeychainBlocksTheOldHeaderForEveryInstance() async throws {
        let fx = try Fixture()
        _ = try await fx.importer(playlistHeader: Self.headerA, cache: fx.makeCache()).0.import(fx.source)
        #expect(try fx.remembered() == Self.headerA)
        // Das Anmelden der Kennung scheitert (Lesefehler der Änderungszeilen beim Prüfen) …
        let failing = fx.makeCache()
        await failing.setStartFailureForTest { phase in
            if phase == .beforeKeychain { throw HeaderTestFailure() }
        }
        await #expect(throws: HeaderTestFailure.self) { _ = try await fx.start(header: Self.headerB, cache: failing) }
        // … und der alte Kopf A ist danach für jede Instanz gesperrt, auch nachdem der Fehler weg ist.
        let (refresher, requests) = fx.importer(playlistHeader: nil, cache: fx.makeCache())
        #expect(try await refresher.refreshProgrammes(fx.source) == .unavailable)
        #expect(requests.paths.isEmpty)
        // Ein erfolgreicher Start hebt die Sperre auf.
        _ = try await fx.importer(playlistHeader: Self.headerB, cache: fx.makeCache()).0.import(fx.source)
        let (again, againRequests) = fx.importer(playlistHeader: nil, cache: fx.makeCache())
        #expect(try await again.refreshProgrammes(fx.source) == .refreshed(programmeCount: 1))
        #expect(againRequests.paths == ["/b.xml"])
    }

    @Test func aResetThroughTheImporterWrapperIsPassedOnAndBlocksNothing() async throws {
        let fx = try Fixture()
        _ = try await fx.importer(playlistHeader: Self.headerA).0.import(fx.source)
        let request = SourceImporter.M3UEPGStageRequest(
            playlistURL: try #require(URL(string: "https://provider.example/playlist.m3u")),
            customAddress: nil, overrideExpected: false, rawEPGAddress: Self.headerB, channelCount: 1,
            sourceID: fx.source.id, source: fx.source, playlistDigest: fx.playlistDigest(), headerTicket: nil
        )
        let gate = ActivityQuiesce()
        gate.engage()
        let importer = fx.importer(playlistHeader: Self.headerB).0
        await ActivityQuiesce.$current.withValue(gate) {
            await #expect(throws: ActivityQuiesced.self) { _ = try await importer.startM3UEPG(request) }
        }
        #expect(!EPGHeaderLedger.snapshot(fx.source.id).blocked)
    }
}

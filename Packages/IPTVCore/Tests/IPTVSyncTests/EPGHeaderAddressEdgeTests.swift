import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-905 PR 5a: Abbruch, Reset und Löschen an den Rändern des Kopf-Mechanismus.
@Suite struct EPGHeaderAddressEdgeTests {
    typealias Fixture = HeaderTestSupport.Fixture
    static let headerA = "https://epg.example.test/a.xml"
    static let headerB = "https://epg.example.test/b.xml"

    /// Ein Riegel, an dem ein Transport kontrolliert wartet.
    private actor Latch {
        private var isOpen = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        func wait() async {
            if isOpen { return }
            await withCheckedContinuation { waiters.append($0) }
        }
        func open() {
            isOpen = true
            waiters.forEach { $0.resume() }
            waiters = []
        }
    }

    // MARK: - Abbruch nach der Identitätslesung

    @Test func aCancellationDuringTheIdentityReadChangesNeitherHeaderNorOrderNorTicket() async throws {
        let fx = try Fixture()
        let ticketA = EPGHeaderLedger.issueTicket()
        let ticketBetween = EPGHeaderLedger.issueTicket()
        let ticketB = EPGHeaderLedger.issueTicket()
        guard case .run(let orderA, _) = try await fx.start(header: Self.headerA, ticket: ticketA) else {
            Issue.record("kein Auftrag")
            return
        }
        let record = try fx.record()
        let attempt = try fx.attemptID()
        let input = M3UEPGStartInput(
            customAddress: nil, overrideExpected: false, rawHeaderValue: Self.headerB,
            playlistURL: try #require(URL(string: "https://provider.example/playlist.m3u")),
            playlistDigest: fx.playlistDigest(), headerTicket: ticketB
        )
        let digest = fx.playlistDigest()
        let cache = fx.cache
        let id = fx.source.id
        let task = Task {
            try await cache.beginM3UEPGStage(sourceID: id, input: input, identity: {
                // Der Abbruch trifft mitten in die Identitätslesung, die den passenden Abdruck liefert.
                withUnsafeCurrentTask { $0?.cancel() }
                return .current(digest: digest)
            })
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }

        #expect(try fx.record() == record)
        #expect(try fx.attemptID() == attempt)
        #expect(try orderA.isStillValid(in: ModelContext(fx.container)))
        #expect(!EPGHeaderLedger.snapshot(id).blocked)
        // Das Ticket von B wurde nicht angenommen: ein Lauf mit kleinerem, aber neuerem als A kommt durch.
        guard case .run = try await fx.start(header: Self.headerB, ticket: ticketBetween) else {
            Issue.record("Ticket wurde fälschlich angenommen")
            return
        }
    }

    // MARK: - Reset im Grabstein-Zweig

    @Test func aResetBeforeTheTombstoneIsPassedOnAndTheBlockStays() async throws {
        let fx = try Fixture()
        try fx.plant(raw: Self.headerA)
        let attempt = try fx.attemptID()
        let gate = ActivityQuiesce()
        // Überschreiben und Löschen scheitern; nach dem Löschversuch setzt der Reset ein.
        fx.backend.setFailWrites(true)
        fx.backend.setFailRemovals(true)
        fx.backend.setOnRemoval { _ in gate.engage() }
        let request = SourceImporter.M3UEPGStageRequest(
            playlistURL: try #require(URL(string: "https://provider.example/playlist.m3u")),
            customAddress: nil, overrideExpected: false, rawEPGAddress: Self.headerB, channelCount: 1,
            sourceID: fx.source.id, source: fx.source, playlistDigest: fx.playlistDigest(), headerTicket: nil
        )
        let importer = fx.importer(playlistHeader: Self.headerB).0
        await ActivityQuiesce.$current.withValue(gate) {
            await #expect(throws: ActivityQuiesced.self) { _ = try await importer.startM3UEPG(request) }
        }
        fx.backend.setOnRemoval(nil)
        #expect(try fx.attemptID() == attempt)
        // Die Sperre aus den echten Schlüsselbundfehlern bleibt.
        #expect(EPGHeaderLedger.snapshot(fx.source.id).blocked)
        EPGHeaderLedger.lift(fx.source.id)
    }

    // MARK: - Löschen

    @Test func aPlaylistDeletedDuringTheImportLeavesNoAddress() async throws {
        let fx = try Fixture()
        try fx.plant(raw: Self.headerA)
        let started = Latch()
        let release = Latch()
        let credentials = fx.credentials
        let list = HeaderTestSupport.playlist(header: Self.headerB)
        let requests = HeaderTestSupport.Requests()
        let transport = HTTPTransport { url in
            requests.add(url.path)
            if url.path.hasSuffix(".xml") { return Data(HeaderTestSupport.xmltv.utf8) }
            await started.open()
            await release.wait()
            return Data(list.utf8)
        }
        let importer = SourceImporter(transport: transport, store: credentials, cache: fx.cache)
        let source = fx.source
        let importing = Task { try await importer.import(source) }
        await started.wait()

        // Die Playlist wird gelöscht, während der Import auf sie wartet (Zeile zuerst, dann der Cache).
        let context = ModelContext(fx.container)
        let id = fx.source.id
        try context.delete(model: Source.self, where: #Predicate { $0.id == id })
        try context.save()
        _ = try await fx.cache.removeAll(sourceID: id)
        #expect(fx.backend.count == 0)

        await release.open()
        await #expect(throws: ImportError.self) { _ = try await importing.value }
        #expect(fx.backend.count == 0, "kein Kopf")
        #expect(try fx.metaRows().isEmpty, "keine Statuszeile, keine Kennung")
        #expect(requests.paths == ["/playlist.m3u"], "kein Feed-Abruf")
    }

    @Test func theOrphanSweepRemovesTheRememberedHeaderOfAPlaylistDeletedElsewhere() async throws {
        let fx = try Fixture()
        _ = try await fx.importer(playlistHeader: Self.headerA).0.import(fx.source)
        #expect(try fx.remembered() == Self.headerA)
        #expect(try !fx.metaRows().isEmpty)
        // Die Zeile verschwindet aus iCloud (anderes Gerät); Meta-Zeile und Kopf bleiben zunächst liegen.
        let context = ModelContext(fx.container)
        let id = fx.source.id
        try context.delete(model: Source.self, where: #Predicate { $0.id == id })
        try context.save()
        #expect(fx.backend.count == 1)

        try await fx.makeCache().removeCachesForDeletedSources()

        #expect(fx.backend.count == 0)
        #expect(try fx.metaRows().isEmpty)
    }
}

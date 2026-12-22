import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-905 PR 2 (Fehlerklasse): **Kein Schreibvorgang außer dem
/// Umschwenk-Erfolg und dem ausdrücklichen Leerpfad ändert, welche Generation bzw. welcher Altpool für
/// eine Playlist gelesen wird** (`ProgrammeFetch.activeGeneration`).
///
/// Ausgangslage jedes Tests: Die jüngste Meta-Zeile hat keinen Marker, eine ältere hat einen; der
/// Leser nimmt seit B-939 die jüngste Zeile MIT Marker (`SourceMetaSelection`) und zeigt die Sendung
/// „Alt" aus deren Generation (vorher: aus dem Altpool, wegen „jüngste Zeile").
@Suite struct EPGStatusMarkerInvariantTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private struct Setup {
        let container: ModelContainer
        let cache: ChannelCacheRepository
        let store: InMemoryCredentialStore
        let source: SourceSnapshot
        let olderMarker: UUID
        var p: UUID { source.id }
    }

    private func setUp() throws -> Setup {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let store = InMemoryCredentialStore()
        let source = SourceSnapshot(id: UUID(), kind: .xtream, displayName: "P", credentialRef: UUID(), createdAt: Date())
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try XtreamCredentialPayload(
            host: "provider.example", port: 8080, username: "demo_user", password: "secret", https: false
        ).encoded())
        let marker = UUID()
        let context = ModelContext(container)
        context.insert(CachedSourceMeta(sourceID: source.id, lastRefreshedAt: start, activeProgrammeGeneration: marker))
        context.insert(CachedSourceMeta(sourceID: source.id, lastRefreshedAt: start.addingTimeInterval(100)))
        context.insert(CachedProgramme(
            channelTvgID: "tvg-1", title: "Alt", start: start, stop: start.addingTimeInterval(900),
            sourceID: source.id, generation: marker
        ))
        try context.save()
        return Setup(
            container: container, cache: ChannelCacheRepository.make(modelContainer: container),
            store: store, source: source, olderMarker: marker
        )
    }

    private func expectSelectionUnchanged(_ s: Setup, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        #expect(
            try ProgrammeFetch.activeGeneration(sourceID: s.p, in: ModelContext(s.container)) == s.olderMarker,
            sourceLocation: sourceLocation
        )
        let now = try await ProgrammeStore(modelContainer: s.container)
            .nowNext(tvgID: "tvg-1", sourceID: s.p, at: start.addingTimeInterval(300)).now?.title
        #expect(now == "Alt", "lesbare Sendung unverändert", sourceLocation: sourceLocation)
        let p = s.p
        let markers = try ModelContext(s.container).fetch(
            FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == p })
        ).compactMap(\.activeProgrammeGeneration)
        #expect(markers == [s.olderMarker], "der ältere Marker bleibt, wo er war", sourceLocation: sourceLocation)
    }

    @Test func theStartingPointReadsTheMarkerRowsGeneration() async throws {
        try await expectSelectionUnchanged(try setUp())
    }

    @Test func registeringAnAttemptKeepsTheSelection() async throws {
        let s = try setUp()
        let order = try await s.cache.beginProgrammeAttempt(
            storeID: s.p, purpose: .import, at: start, orderGuard: s.cache.orderCheck
        )
        #expect(order != nil)
        #expect(try await s.cache.programmeAttemptStatus(sourceID: s.p).attemptID == order?.attemptID)
        try await expectSelectionUnchanged(s)
    }

    @Test func invalidatingTheOrderKeepsTheSelection() async throws {
        let s = try setUp()
        try await s.cache.changeProgrammeAddress(storeID: s.p, write: {})
        try await expectSelectionUnchanged(s)
    }

    @Test func writingAFailureWordKeepsTheSelection() async throws {
        let s = try setUp()
        let order = try #require(try await s.cache.beginProgrammeAttempt(
            storeID: s.p, purpose: .import, at: start, orderGuard: s.cache.orderCheck
        ))
        #expect(try await s.cache.recordProgrammeFailure(order: order, word: .download, orderGuard: s.cache.orderCheck))
        #expect(try await s.cache.programmeAttemptStatus(sourceID: s.p).failureWord == .download)
        try await expectSelectionUnchanged(s)
    }

    @Test func aNetworkFailureAfterRegistrationKeepsTheSelection() async throws {
        let s = try setUp()
        let importer = SourceImporter(
            transport: HTTPTransport { _ in throw URLError(.notConnectedToInternet) }, store: s.store, cache: s.cache
        )
        #expect(try await importer.refreshProgrammes(s.source) == .failed)
        try await expectSelectionUnchanged(s)
    }

    @Test func aCancellationAfterRegistrationKeepsTheSelection() async throws {
        let s = try setUp()
        let started = EPGSignal()
        let importer = SourceImporter(
            transport: HTTPTransport { _ in
                started.fire()
                try await Task.sleep(for: .seconds(30))
                return Data()
            },
            store: s.store, cache: s.cache
        )
        let task = Task { try await importer.refreshProgrammes(s.source) }
        await started.wait()
        task.cancel()
        _ = await task.result
        try await expectSelectionUnchanged(s)
    }

    /// Ein Umschwenk, der erst nach ① scheitert (überholter Auftrag), darf die Auswahl auch nicht
    /// verschieben — ① konsolidiert nicht mehr.
    @Test func aSupersededSwapKeepsTheSelection() async throws {
        let s = try setUp()
        let cache = s.cache
        let p = s.p
        let importer = SourceImporter(
            transport: HTTPTransport { _ in
                _ = try await cache.beginProgrammeAttempt(
                    storeID: p, purpose: .import, at: Date(), orderGuard: cache.orderCheck
                )
                return Data("""
                <tv><programme start="20990701120000 +0200" stop="20990701130000 +0200" channel="tvg-1">\
                <title>Neu</title></programme></tv>
                """.utf8)
            },
            store: s.store, cache: s.cache
        )
        #expect(try await importer.refreshProgrammes(s.source) == .superseded)
        try await expectSelectionUnchanged(s)
    }

    /// Nur der gelungene Umschwenk ändert die Auswahl — und konsolidiert dabei die Duplikate.
    @Test func onlyASuccessfulSwapChangesTheSelectionAndHealsTheDuplicates() async throws {
        let s = try setUp()
        let importer = SourceImporter(
            transport: HTTPTransport { _ in
                Data("""
                <tv><programme start="20990701120000 +0200" stop="20990701130000 +0200" channel="tvg-1">\
                <title>Neu</title></programme></tv>
                """.utf8)
            },
            store: s.store, cache: s.cache
        )
        #expect(try await importer.refreshProgrammes(s.source) == .refreshed(programmeCount: 1))
        let p = s.p
        let rows = try ModelContext(s.container).fetch(
            FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == p })
        )
        #expect(rows.count == 1)
        #expect(rows.first?.activeProgrammeGeneration != nil)
        #expect(rows.first?.activeProgrammeGeneration != s.olderMarker)
    }
}

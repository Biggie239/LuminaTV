import Foundation
import SwiftData
import IPTVModels
import IPTVProviders
import Testing
@testable import IPTVSync

/// B-823: Netz zuerst; nur Netzfehler fallen auf die gespeicherte Folgenliste zurück.
@Suite struct CachedSeriesEpisodeLoaderTests {
    private static let fixture = """
    {"info": {"name": "Northern Lights", "plot": "Text"},
     "episodes": {"1": [
       {"id": "70001", "episode_num": 1, "title": "Ankunft", "container_extension": "mp4", "season": 1,
        "info": {"movie_image": "https://img.example/1.jpg", "plot": "Folge 1"}}]}}
    """

    /// Schaltbarer Transport: Antwort oder Fehler.
    private final class Switch: @unchecked Sendable {
        private let lock = NSLock()
        private var action: @Sendable () throws -> Data = { Data(CachedSeriesEpisodeLoaderTests.fixture.utf8) }
        private var requests = 0
        var requestCount: Int { lock.withLock { requests } }
        func set(_ new: @escaping @Sendable () throws -> Data) { lock.withLock { action = new } }
        func run() throws -> Data {
            let current = lock.withLock { () -> @Sendable () throws -> Data in
                requests += 1
                return action
            }
            return try current()
        }
    }

    private struct Rig {
        let container: ModelContainer
        let source: SourceSnapshot
        let network: Switch
        let loader: CachedSeriesEpisodeLoader
        let cache: SeriesEpisodeListCache
    }

    private func makeRig() throws -> Rig {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let ref = UUID()
        let source = SourceSnapshot(
            id: UUID(), kind: .xtream, displayName: "Test", credentialRef: ref, createdAt: Date()
        )
        try seedSource(source, in: container)
        let store = InMemoryCredentialStore()
        try store.save(
            credentialRef: ref,
            secret: XtreamCredentialPayload(
                host: "provider.example", port: 8080, username: "u", password: "p", https: false
            ).encoded()
        )
        let network = Switch()
        let transport = HTTPTransport { _ in try network.run() }
        let cache = SeriesEpisodeListCache.make(modelContainer: container)
        return Rig(
            container: container, source: source, network: network,
            loader: CachedSeriesEpisodeLoader(
                base: SeriesEpisodeLoader(transport: transport, store: store), cache: cache
            ),
            cache: cache
        )
    }

    @Test func aSuccessfulLoadIsFreshAndGetsStored() async throws {
        let rig = try makeRig()
        let result = try await rig.loader.loadSeriesInfo(seriesID: "42", source: rig.source)
        #expect(result.storedAt == nil)
        #expect(result.info.info?.name == "Northern Lights")
        let stored = try await rig.cache.cached(sourceID: rig.source.id, seriesID: "42")
        #expect(stored?.info.episodesBySeasonNumber[1]?.first?.info?.plot == "Folge 1")
    }

    @Test func aNetworkErrorFallsBackToTheStoredList() async throws {
        let rig = try makeRig()
        _ = try await rig.loader.loadSeriesInfo(seriesID: "42", source: rig.source)
        rig.network.set { throw URLError(.notConnectedToInternet) }

        let result = try await rig.loader.loadSeriesInfo(seriesID: "42", source: rig.source)
        #expect(result.storedAt != nil)
        #expect(result.info.episodesBySeasonNumber[1]?.first?.title == "Ankunft")
    }

    @Test func otherNetworkCodesFallBackToo() async throws {
        let rig = try makeRig()
        _ = try await rig.loader.loadSeriesInfo(seriesID: "42", source: rig.source)
        rig.network.set { throw URLError(.timedOut) }
        let result = try await rig.loader.loadSeriesInfo(seriesID: "42", source: rig.source)
        #expect(result.storedAt != nil)
    }

    /// Der echte Transport macht aus HTTP 401/403/5xx `URLError(.badServerResponse)`
    /// (`HTTPTransport.fetchLimited`) – eine Antwort des Panels, kein Verbindungsausfall.
    @Test func httpRejectionsAsBadServerResponseDoNotFallBack() async throws {
        let rig = try makeRig()
        _ = try await rig.loader.loadSeriesInfo(seriesID: "42", source: rig.source)
        rig.network.set { throw URLError(.badServerResponse) }
        await #expect(throws: SeriesLoadError.network(.badServerResponse)) {
            _ = try await rig.loader.loadSeriesInfo(seriesID: "42", source: rig.source)
        }
    }

    @Test(arguments: [
        URLError.Code.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost,
        .cannotConnectToHost, .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed
    ])
    func connectionAndTimeoutFailuresFallBack(code: URLError.Code) async throws {
        let rig = try makeRig()
        _ = try await rig.loader.loadSeriesInfo(seriesID: "42", source: rig.source)
        rig.network.set { throw URLError(code) }
        let result = try await rig.loader.loadSeriesInfo(seriesID: "42", source: rig.source)
        #expect(result.storedAt != nil)
    }

    @Test(arguments: [
        URLError.Code.badServerResponse, .userAuthenticationRequired, .cannotParseResponse, .cancelled
    ])
    func responseErrorsDoNotFallBack(code: URLError.Code) async throws {
        let rig = try makeRig()
        _ = try await rig.loader.loadSeriesInfo(seriesID: "42", source: rig.source)
        rig.network.set { throw URLError(code) }
        await #expect(throws: SeriesLoadError.network(code)) {
            _ = try await rig.loader.loadSeriesInfo(seriesID: "42", source: rig.source)
        }
    }

    @Test func aRejectionFromThePanelDoesNotFallBack() async throws {
        let rig = try makeRig()
        _ = try await rig.loader.loadSeriesInfo(seriesID: "42", source: rig.source)
        rig.network.set { Data(#"{"user_info": {"auth": 0, "status": "Expired"}}"#.utf8) }
        await #expect(throws: SeriesLoadError.badResponse) {
            _ = try await rig.loader.loadSeriesInfo(seriesID: "42", source: rig.source)
        }
    }

    @Test func aMissingCredentialDoesNotFallBack() async throws {
        let rig = try makeRig()
        _ = try await rig.loader.loadSeriesInfo(seriesID: "42", source: rig.source)
        let withoutRef = SourceSnapshot(
            id: rig.source.id, kind: .xtream, displayName: "Test", credentialRef: nil, createdAt: Date()
        )
        await #expect(throws: SeriesLoadError.missingCredential) {
            _ = try await rig.loader.loadSeriesInfo(seriesID: "42", source: withoutRef)
        }
    }

    @Test func aNonNumericSeriesDoesNotFallBack() async throws {
        let rig = try makeRig()
        await #expect(throws: SeriesLoadError.invalidSource) {
            _ = try await rig.loader.loadSeriesInfo(seriesID: "abc", source: rig.source)
        }
    }

    @Test func withoutAStoredListTheNetworkErrorStays() async throws {
        let rig = try makeRig()
        rig.network.set { throw URLError(.notConnectedToInternet) }
        await #expect(throws: SeriesLoadError.network(.notConnectedToInternet)) {
            _ = try await rig.loader.loadSeriesInfo(seriesID: "42", source: rig.source)
        }
    }

    @Test func aListOlderThanThirtyDaysIsNoFallback() async throws {
        let rig = try makeRig()
        let old = Date().addingTimeInterval(-31 * 86_400)
        try await rig.cache.store(
            try JSONDecoder().decode(XtreamSeriesInfo.self, from: Data(Self.fixture.utf8)),
            sourceID: rig.source.id, seriesID: "42", fetchedAt: old
        )
        rig.network.set { throw URLError(.notConnectedToInternet) }
        await #expect(throws: SeriesLoadError.network(.notConnectedToInternet)) {
            _ = try await rig.loader.loadSeriesInfo(seriesID: "42", source: rig.source)
        }
    }

    @Test func aFailingWriteNeverLosesTheFreshAnswer() async throws {
        let rig = try makeRig()
        // Quelle gelöscht: der Schreibweg weist ab, die Antwort kommt trotzdem an.
        let id = rig.source.id
        let context = ModelContext(rig.container)
        try context.delete(model: Source.self, where: #Predicate { $0.id == id })
        try context.save()
        let result = try await rig.loader.loadSeriesInfo(seriesID: "42", source: rig.source)
        #expect(result.storedAt == nil)
        #expect(result.info.info?.name == "Northern Lights")
    }

    // MARK: - Schreibverhalten bei verspätetem Rücklauf und Abbruch (B-979 PR 3, Grenzliste)

    /// **Belegt (B-979 PR 3, Grenzliste):** Ein Erfolg wird gespeichert (`aSuccessfulLoadIsFreshAndGetsStored`) — auch dann, wenn
    /// der Aufrufer nur nicht mehr wartet (die Start-Bühne lässt den Lader nach dem Zeitdeckel weiterlaufen). Ist der **Task des
    /// Laders selbst abgebrochen**, schreibt der Speicher nichts: Die Antwort kommt zwar an, `cache.store` weist sie ab
    /// (`try?`). Ein Abbruch der Bühne (`cancel()`) bricht den Lader-Task deshalb ab und hinterlässt keinen Eintrag.
    @Test func aCancelledLoaderTaskLeavesNoStoredList() async throws {
        let rig = try makeRig()
        let task = Task { try await rig.loader.loadSeriesInfo(seriesID: "42", source: rig.source) }
        task.cancel()
        _ = await task.result
        #expect(try await rig.cache.cached(sourceID: rig.source.id, seriesID: "42") == nil)
    }

    @Test func aFailedOrCancelledTransportWritesNothing() async throws {
        let rig = try makeRig()
        rig.network.set { throw URLError(.cancelled) }
        await #expect(throws: SeriesLoadError.self) {
            _ = try await rig.loader.loadSeriesInfo(seriesID: "42", source: rig.source)
        }
        #expect(try await rig.cache.cached(sourceID: rig.source.id, seriesID: "42") == nil)
    }
}

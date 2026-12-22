import Testing
import Foundation
import SwiftData
import Synchronization
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-891 PR 2: Zeitzone der Anmeldeantwort (Speichern, Import) und Archiv-Auflösung des Resolvers.
/// Fixtures ohne echte Zugangsdaten.
@Suite struct ArchiveTimeZoneAndResolverTests {
    // MARK: - Zeitzone speichern

    private func makeRepo(kind: SourceKind = .xtream) throws -> (ChannelCacheRepository, UUID) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, kind: kind, in: container)
        return (ChannelCacheRepository.make(modelContainer: container), sourceID)
    }

    @Test func zeitzoneWirdGespeichert() async throws {
        let (repo, id) = try makeRepo()
        #expect(try await repo.storedServerTimeZoneID(sourceID: id) == nil)
        try await repo.storeConnectionLimit(
            sourceID: id, accountDigest: "d", maxConnections: 1,
            serverTimeZone: .set("Europe/Amsterdam")
        )
        #expect(try await repo.storedServerTimeZoneID(sourceID: id) == "Europe/Amsterdam")
    }

    @Test func andereAufruferLoeschenDieZeitzoneNicht() async throws {
        let (repo, id) = try makeRepo()
        try await repo.storeConnectionLimit(
            sourceID: id, accountDigest: "d", maxConnections: 1, serverTimeZone: .set("Europe/Berlin")
        )
        // Aufruf wie `ConnectionLimitResolver`: kennt die Zeitzone nicht.
        try await repo.storeConnectionLimit(sourceID: id, accountDigest: "d", maxConnections: 2)
        try await repo.storeConnectionLimit(
            sourceID: id, accountDigest: "d", maxConnections: 3, serverTimeZone: .unchanged
        )
        #expect(try await repo.storedServerTimeZoneID(sourceID: id) == "Europe/Berlin")
        #expect(try await repo.storedConnectionLimit(sourceID: id)?.maxConnections == 3)
    }

    @Test func gelieferteAbwesenheitSetztAufNil() async throws {
        let (repo, id) = try makeRepo()
        try await repo.storeConnectionLimit(
            sourceID: id, accountDigest: "d", maxConnections: 1, serverTimeZone: .set("Europe/Berlin")
        )
        try await repo.storeConnectionLimit(
            sourceID: id, accountDigest: "d", maxConnections: 1, serverTimeZone: .cleared
        )
        #expect(try await repo.storedServerTimeZoneID(sourceID: id) == nil)
    }

    @Test func nurBekannteKennungenGeltenAlsGueltig() {
        func update(_ zone: String?) -> ServerTimeZoneUpdate {
            ServerTimeZoneUpdate(serverInfo: XtreamServerInfo(
                url: nil, port: nil, httpsPort: nil, serverProtocol: nil, timezone: zone
            ))
        }
        #expect(update("Europe/Amsterdam") == .set("Europe/Amsterdam"))
        #expect(update(" Europe/Berlin ") == .set("Europe/Berlin"))
        #expect(update("Mars/Olympus") == .cleared)
        #expect(update("") == .cleared)
        #expect(update(nil) == .cleared)
        #expect(ServerTimeZoneUpdate(serverInfo: nil) == .cleared)
    }

    // MARK: - Zeitzone im Import

    private func makePayload() -> XtreamCredentialPayload {
        XtreamCredentialPayload(
            host: "provider.example", port: 8080, username: "demo_user", password: "secret", https: false
        )
    }

    private func makeSnapshot() -> SourceSnapshot {
        SourceSnapshot(id: UUID(), kind: .xtream, displayName: "Xtream", credentialRef: UUID(), createdAt: Date())
    }

    private static let streamsJSON = """
    [ { "num": 1, "name": "Das Erste", "stream_type": "live", "stream_id": 101, "category_id": "1",
        "tv_archive": 1, "tv_archive_duration": "3" },
      { "num": 2, "name": "Ohne", "stream_type": "live", "stream_id": 102, "category_id": "1",
        "tv_archive": 0, "tv_archive_duration": 0 } ]
    """
    private static let categoriesJSON = """
    [ { "category_id": "1", "category_name": "News", "parent_id": 0 } ]
    """

    private func authJSON(timezone: String?) -> String {
        let server = timezone.map { ", \"server_info\": { \"url\": \"provider.example\", \"timezone\": \"\($0)\" }" } ?? ""
        return "{ \"user_info\": { \"auth\": 1, \"status\": \"Active\", \"max_connections\": \"1\" }\(server) }"
    }

    /// Zählt Anmeldeanfragen (ohne `action`), damit „keine zweite Anfrage" belegt ist.
    private func transport(auth: String, authCount: RequestCounter) -> HTTPTransport {
        HTTPTransport { url in
            let action = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "action" }?.value
            switch action {
            case nil:
                // Nur `player_api.php` ist die Anmeldung; der EPG-Abruf (`xmltv.php`) hat ebenfalls
                // keine `action` und soll weder gezählt noch mit der Anmeldeantwort bedient werden.
                guard url.path.hasSuffix("player_api.php") else { throw URLError(.fileDoesNotExist) }
                authCount.increment()
                return Data(auth.utf8)
            case "get_live_categories": return Data(Self.categoriesJSON.utf8)
            case "get_live_streams": return Data(Self.streamsJSON.utf8)
            default: throw URLError(.fileDoesNotExist)
            }
        }
    }

    @Test func importSpeichertArchivtiefeUndZeitzoneMitEinerAnmeldung() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makePayload().encoded())

        let authCount = RequestCounter()
        let importer = SourceImporter(
            transport: transport(auth: authJSON(timezone: "Europe/Amsterdam"), authCount: authCount),
            store: store, cache: cache
        )
        _ = try await importer.import(source)

        #expect(authCount.value == 1)
        #expect(try await cache.storedServerTimeZoneID(sourceID: source.id) == "Europe/Amsterdam")
        let channels = try await cache.channels(sourceID: source.id)
        #expect(channels.first { $0.streamID == "101" }?.archiveDays == 3)
        #expect(channels.first { $0.streamID == "102" }?.archiveDays == 0)
    }

    @Test func importLoeschtZeitzoneWennAnbieterKeineGueltigeMehrLiefert() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makePayload().encoded())

        for (timezone, expected) in [
            ("Europe/Amsterdam", "Europe/Amsterdam"), ("Mars/Olympus", nil), ("Europe/Berlin", "Europe/Berlin"),
            (nil, nil)
        ] as [(String?, String?)] {
            let importer = SourceImporter(
                transport: transport(auth: authJSON(timezone: timezone), authCount: RequestCounter()),
                store: store, cache: cache
            )
            _ = try await importer.import(source)
            #expect(try await cache.storedServerTimeZoneID(sourceID: source.id) == expected)
        }
    }

    /// ADR 0002: Im Katalog und auf der Meta-Zeile landen nur Tiefe und Zeitzonen-Kennung —
    /// keine Adresse, kein Zugang.
    @Test func keineAdresseUndKeinZugangLandenInDerAblage() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makePayload().encoded())
        let importer = SourceImporter(
            transport: transport(auth: authJSON(timezone: "Europe/Amsterdam"), authCount: RequestCounter()),
            store: store, cache: cache
        )
        _ = try await importer.import(source)

        let channels = try await cache.channels(sourceID: source.id)
        #expect(!channels.isEmpty)
        for channel in channels {
            #expect(channel.addressFields.allSatisfy { $0 == nil })
            let json = try #require(String(bytes: JSONEncoder().encode(channel), encoding: .utf8))
            for forbidden in ["secret", "demo_user", "provider.example", "timeshift", "8080"] {
                #expect(!json.contains(forbidden))
            }
        }
        let context = ModelContext(container)
        let rows = try context.fetch(FetchDescriptor<CachedChannel>())
        #expect(rows.allSatisfy { $0.streamURL == nil })
        let meta = try #require(try context.fetch(FetchDescriptor<CachedSourceMeta>()).first)
        #expect(meta.serverTimeZoneID == "Europe/Amsterdam")
    }

    // MARK: - Resolver

    private func failingTransport() -> HTTPTransport {
        HTTPTransport { _ in throw URLError(.fileDoesNotExist) }
    }

    private func start() -> Date { Date(timeIntervalSince1970: 1_800_000_000) }

    @Test func resolverBautArchivAdresseFuerXtream() async throws {
        let source = makeSnapshot()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makePayload().encoded())
        let resolver = StreamURLResolver(transport: failingTransport(), store: store)
        let item = PlayableItem(streamID: "101", title: "Das Erste", kind: .live, sourceID: source.id)
        let zone = try #require(TimeZone(identifier: "Europe/Amsterdam"))

        let url = try await resolver.resolveArchiveStream(
            item: item, source: source, start: start(), durationMinutes: 45, serverTimeZone: zone
        )

        let path = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)).percentEncodedPath
        #expect(path.hasPrefix("/timeshift/demo_user/secret/45/"))
        #expect(path.hasSuffix("/101.ts"))
        // Serverzeit Amsterdam: 1_800_000_000 = 2027-01-15 08:00:00 UTC = 09:00 MEZ.
        #expect(path.contains("/2027-01-15:09-00/"))
    }

    @Test func resolverLehntM3UQuelleAb() async throws {
        let source = SourceSnapshot(
            id: UUID(), kind: .m3uURL, displayName: "M3U", credentialRef: UUID(), createdAt: Date()
        )
        let resolver = StreamURLResolver(transport: failingTransport(), store: InMemoryCredentialStore())
        let item = PlayableItem(streamID: "101", title: "A", kind: .live, sourceID: source.id)
        await #expect(throws: ResolveError.unsupportedKind) {
            try await resolver.resolveArchiveStream(
                item: item, source: source, start: start(), durationMinutes: 30, serverTimeZone: .gmt
            )
        }
    }

    @Test func resolverLehntNichtLiveItemsAb() async throws {
        let source = makeSnapshot()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makePayload().encoded())
        let resolver = StreamURLResolver(transport: failingTransport(), store: store)
        let item = PlayableItem(streamID: "55", title: "Film", kind: .vod, sourceID: source.id)
        await #expect(throws: ResolveError.unsupportedKind) {
            try await resolver.resolveArchiveStream(
                item: item, source: source, start: start(), durationMinutes: 30, serverTimeZone: .gmt
            )
        }
    }

    @Test func resolverMeldetFehlendeZugangsdaten() async throws {
        let resolver = StreamURLResolver(transport: failingTransport(), store: InMemoryCredentialStore())
        let source = makeSnapshot()
        let item = PlayableItem(streamID: "101", title: "A", kind: .live, sourceID: source.id)
        await #expect(throws: ResolveError.missingCredential) {
            try await resolver.resolveArchiveStream(
                item: item, source: source, start: start(), durationMinutes: 30, serverTimeZone: .gmt
            )
        }
    }

    @Test func resolverLehntUngueltigeKennungUndDauerAb() async throws {
        let source = makeSnapshot()
        let store = InMemoryCredentialStore()
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makePayload().encoded())
        let resolver = StreamURLResolver(transport: failingTransport(), store: store)

        let badID = PlayableItem(streamID: "abc", title: "A", kind: .live, sourceID: source.id)
        await #expect(throws: ResolveError.invalidSource) {
            try await resolver.resolveArchiveStream(
                item: badID, source: source, start: start(), durationMinutes: 30, serverTimeZone: .gmt
            )
        }
        let item = PlayableItem(streamID: "101", title: "A", kind: .live, sourceID: source.id)
        await #expect(throws: ResolveError.invalidSource) {
            try await resolver.resolveArchiveStream(
                item: item, source: source, start: start(), durationMinutes: 0, serverTimeZone: .gmt
            )
        }
    }
}

/// Zählt Anmeldeanfragen threadsicher (`Mutex` ist nicht kopierbar und taugt nicht als Parameter).
private final class RequestCounter: Sendable {
    private let storage = Mutex(0)
    func increment() { storage.withLock { $0 += 1 } }
    var value: Int { storage.withLock { $0 } }
}

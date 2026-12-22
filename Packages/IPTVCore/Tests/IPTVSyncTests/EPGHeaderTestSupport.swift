import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// Gemeinsames Gerüst der Kopf-Adressen-Tests (B-905 PR 5a): ein Gerät mit eigener Attrappe des
/// Schlüsselbunds, einer M3U-Playlist und einem Importer mit zählendem Transport.
enum HeaderTestSupport {
    static let header = "https://epg.example.test/guide.xml?token=GEHEIM123"
    static let otherHeader = "https://epg2.example.test/other.xml?token=GEHEIM456"

    static let xmltv = """
    <tv>
      <programme start="20990701120000 +0200" stop="20990701130000 +0200" channel="das.de">
        <title>Neue Sendung</title>
      </programme>
    </tv>
    """

    static func playlist(header: String?) -> String {
        let head = header.map { "#EXTM3U url-tvg=\"\($0)\"" } ?? "#EXTM3U"
        return "\(head)\n#EXTINF:-1 tvg-id=\"das.de\",Das Erste\nhttp://host/stream/1.ts\n"
    }

    /// Zählt die abgerufenen Adressen (Pfad) — nie die Adresse selbst im Protokoll.
    final class Requests: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        var paths: [String] { lock.withLock { stored } }
        func add(_ path: String) { lock.withLock { stored.append(path) } }
    }

    struct Fixture {
        let container: ModelContainer
        let cache: ChannelCacheRepository
        let credentials = InMemoryCredentialStore()
        let backend = MemoryEPGAddressAccounts()
        let source: SourceSnapshot
        var account: String { EPGHeaderAddressAccount.account(sourceID: source.id) }

        init(
            gateOpen: Bool = true, secret: String = "https://provider.example/playlist.m3u",
            epgOverride: String? = nil
        ) throws {
            container = try ModelContainerFactory.makeInMemoryContainer()
            cache = ChannelCacheRepository.make(modelContainer: container)
            cache.setSourcesGateForTesting(gateOpen)
            cache.setEPGHeaderAddressStoreForTesting(EPGHeaderAddressStore(backend: backend))
            cache.setEPGAddressStoreForTesting(EPGAddressStore(backend: MemoryEPGAddressAccounts()))
            let reference = UUID()
            source = SourceSnapshot(
                id: UUID(), kind: .m3uURL, displayName: "M3U", credentialRef: reference, createdAt: Date(),
                epgOverrideSetAt: epgOverride == nil ? nil : Date()
            )
            try seedSource(source, in: container)
            let data = try #require(M3UCredentialPayload.secretData(playlistURL: secret, epgOverrideURL: epgOverride))
            try credentials.save(credentialRef: reference, secret: data)
        }

        /// Ein Importer, dessen Playlist `header` nennt; Feeds antworten mit dem festen XMLTV.
        func importer(
            playlistHeader: String?, requests: Requests = Requests(), cache: ChannelCacheRepository? = nil
        ) -> (SourceImporter, Requests) {
            let list = HeaderTestSupport.playlist(header: playlistHeader)
            let transport = HTTPTransport { url in
                requests.add(url.path)
                if url.path.hasSuffix(".xml") || url.path.hasSuffix("/xmltv.php") {
                    return Data(HeaderTestSupport.xmltv.utf8)
                }
                return Data(list.utf8)
            }
            return (SourceImporter(transport: transport, store: credentials, cache: cache ?? self.cache), requests)
        }

        /// Eine **weitere** Repository-Instanz auf demselben Container und demselben Schlüsselbund — wie die App
        /// sie je Vollimport und je stillem Abruf erzeugt.
        func makeCache(gateOpen: Bool = true) -> ChannelCacheRepository {
            let other = ChannelCacheRepository.make(modelContainer: container)
            other.setSourcesGateForTesting(gateOpen)
            other.setEPGHeaderAddressStoreForTesting(EPGHeaderAddressStore(backend: backend))
            other.setEPGAddressStoreForTesting(EPGAddressStore(backend: MemoryEPGAddressAccounts()))
            return other
        }

        /// Der getorte M3U-EPG-Start mit frei wählbarer Playlist-Identität.
        func start(
            header: String?, playlistDigest: String? = nil, identity: PlaylistIdentity? = nil,
            overrideExpected: Bool = false, cache: ChannelCacheRepository? = nil, ticket: UInt64? = nil
        ) async throws -> M3UEPGStart {
            let digest = playlistDigest ?? self.playlistDigest()
            let input = M3UEPGStartInput(
                customAddress: nil, overrideExpected: overrideExpected, rawHeaderValue: header,
                playlistURL: try #require(URL(string: "https://provider.example/playlist.m3u")),
                playlistDigest: digest, headerTicket: ticket ?? EPGHeaderLedger.issueTicket()
            )
            let now = identity ?? .current(digest: self.playlistDigest())
            return try await (cache ?? self.cache).beginM3UEPGStage(
                sourceID: source.id, input: input, identity: { now }
            )
        }

        func metaRows() throws -> [CachedSourceMeta] { try ModelContext(container).fetch(FetchDescriptor<CachedSourceMeta>()) }

        func attemptID() throws -> UUID? {
            try ModelContext(container).fetch(FetchDescriptor<CachedSourceMeta>()).first?.lastProgrammeAttemptID
        }

        /// Der gemerkte Kopfwert (roh) aus dem Konto.
        func remembered() throws -> String? {
            try record()?.rawValue
        }

        func record() throws -> EPGHeaderAddressRecord? {
            guard let data = try? backend.read(account: account) else { return nil }
            return try JSONDecoder().decode(EPGHeaderAddressRecord.self, from: data)
        }

        /// Abdruck der Playlist-Adresse, die die Fixture im Zugangsspeicher führt.
        func playlistDigest(_ url: String = "https://provider.example/playlist.m3u") -> String {
            ImportMapping.stableDigest(url)
        }

        /// Schreibt ein Konto, wie es ein früherer Import hinterlassen hätte.
        func plant(raw: String, url: String = "https://provider.example/playlist.m3u") throws {
            let data = try JSONEncoder().encode(EPGHeaderAddressRecord(playlistDigest: playlistDigest(url), rawValue: raw))
            try backend.write(account: account, data: data, local: true)
        }

        /// Ersetzt die Playlist-Adresse im Zugangsspeicher (wie die Bearbeiten-Maske, gleiche Referenz).
        func changePlaylistAddress(to url: String) throws {
            let data = try #require(M3UCredentialPayload.secretData(playlistURL: url, epgOverrideURL: nil))
            try credentials.save(credentialRef: try #require(source.credentialRef), secret: data)
        }

        func origin() async throws -> String? {
            try await cache.programmeRefreshState(sourceID: source.id).originRaw
        }
    }
}

struct HeaderTestFailure: Error {}

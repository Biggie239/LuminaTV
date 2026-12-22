import Testing
import Foundation
import IPTVModels
import IPTVProviders
@testable import IPTVSync

private let sampleM3U = """
#EXTM3U
#EXTINF:-1 tvg-id="das.de" tvg-logo="http://x/logo.png" group-title="DE",Das Erste
http://host/stream/1.ts
#EXTINF:-1 tvg-id="zdf.de" group-title="DE",ZDF
http://host/stream/2.ts
#EXTINF:-1 group-title="Signed",Token TV
http://host/live/maxuser/pass123/9.ts
"""

@Suite struct SourceImporterM3UTests {
    private func makeSnapshot(kind: SourceKind = .m3uURL, credentialRef: UUID? = UUID()) -> SourceSnapshot {
        SourceSnapshot(
            id: UUID(),
            kind: kind,
            displayName: "Test-Quelle",
            credentialRef: credentialRef,
            createdAt: Date()
        )
    }

    @Test func importM3UStoresChannelsWithCorrectSourceIDAndStreamURL() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("https://provider.example/playlist.m3u".utf8))

        let transport = HTTPTransport { _ in Data(sampleM3U.utf8) }
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        let summary = try await importer.import(source)

        #expect(summary.channelCount == 3)
        #expect(summary.programmeCount == 0)
        #expect(summary.epgSkipped == true)

        let channels = try await cache.channels(sourceID: source.id)
        #expect(channels.count == 3)
        #expect(channels.allSatisfy { $0.sourceID == source.id })
        #expect(channels.contains { $0.name == "Das Erste" && $0.streamURL == "http://host/stream/1.ts" })

        // ADR 0002 end-to-end: der Xtream-signierte Playlist-Eintrag landet OHNE URL im Cache,
        // und kein persistiertes Feld trägt Credential-Bestandteile.
        let signed = try #require(channels.first { $0.name == "Token TV" })
        #expect(signed.streamURL == nil)
        for channel in channels {
            #expect(!channel.streamID.contains("pass123"))
            #expect(!(channel.streamURL ?? "").contains("pass123"))
        }
    }

    @Test func importM3UWithoutCredentialThrowsMissingCredential() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot(credentialRef: nil)
        try seedSource(source, in: container)

        let transport = HTTPTransport { _ in Data(sampleM3U.utf8) }
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        await #expect(throws: ImportError.self) {
            _ = try await importer.import(source)
        }
    }

    @Test func importM3UWithUnresolvableCredentialThrowsMissingCredential() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot(credentialRef: UUID()) // nie gespeichert
        try seedSource(source, in: container)

        let transport = HTTPTransport { _ in Data(sampleM3U.utf8) }
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        do {
            _ = try await importer.import(source)
            Issue.record("import(_:) hätte werfen müssen")
        } catch ImportError.missingCredential {
            // erwartet
        } catch {
            Issue.record("Falscher Fehlertyp: \(error)")
        }
    }

    @Test func importM3UWithInvalidStoredURLThrowsInvalidURL() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("not a url".utf8))

        let transport = HTTPTransport { _ in Data(sampleM3U.utf8) }
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        do {
            _ = try await importer.import(source)
            Issue.record("import(_:) hätte werfen müssen")
        } catch ImportError.invalidURL {
            // erwartet
        } catch {
            Issue.record("Falscher Fehlertyp: \(error)")
        }
    }

    /// B-765 (Vertrauensgrenze): `loadM3UAccess` prüft seither mit derselben Kern-Regel wie das
    /// Formular (`M3UEPGAddressResolution.validHTTPURL`) statt mit der vorherigen, leichter
    /// zufriedenen `url.scheme != nil`. Jede dieser vier Adressen wäre VOR B-765 als Schema
    /// „gültig" durchgegangen (ein Schema war jeweils vorhanden) und hätte den Import bis zu
    /// einem Transport-/Parse-Fehler weiterlaufen lassen — jetzt scheitert er hier, VOR der ersten
    /// Anfrage (der Stub-Transport unten würde bei einem tatsächlichen Aufruf eine falsche Fixture
    /// liefern, nicht geprüft — der Test zeigt nur, dass er nie erreicht wird).
    @Test(arguments: [
        "file:///etc/passwd",
        "javascript:alert(1)",
        "data:text/plain;base64,SGVsbG8=",
        "http://",
    ])
    func importM3UWithUntrustedSchemeOrHostlessURLThrowsInvalidURL(raw: String) async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data(raw.utf8))

        let transport = HTTPTransport { _ in Data(sampleM3U.utf8) }
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        do {
            _ = try await importer.import(source)
            Issue.record("import(_:) hätte für \(raw) werfen müssen")
        } catch ImportError.invalidURL {
            // erwartet
        } catch {
            Issue.record("Falscher Fehlertyp für \(raw): \(error)")
        }
    }

    @Test func importM3UPropagatesTransportFailureAsNetworkError() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("https://provider.example/playlist.m3u".utf8))

        let transport = HTTPTransport { _ in throw URLError(.notConnectedToInternet) }
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        do {
            _ = try await importer.import(source)
            Issue.record("import(_:) hätte werfen müssen")
        } catch ImportError.network {
            // erwartet
        } catch {
            Issue.record("Falscher Fehlertyp: \(error)")
        }
    }

    @Test func importM3UPropagatesParseFailureAsParseError() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("https://provider.example/playlist.m3u".utf8))

        let transport = HTTPTransport { _ in Data() } // leere Playlist → M3UParseError
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        do {
            _ = try await importer.import(source)
            Issue.record("import(_:) hätte werfen müssen")
        } catch ImportError.parse {
            // erwartet
        } catch {
            Issue.record("Falscher Fehlertyp: \(error)")
        }
    }

    @Test func importM3UReplacesRatherThanDuplicatesOnRepeatedImport() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("https://provider.example/playlist.m3u".utf8))

        let transport = HTTPTransport { _ in Data(sampleM3U.utf8) }
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        _ = try await importer.import(source)
        let secondSummary = try await importer.import(source)

        #expect(secondSummary.channelCount == 3)
        #expect(try await cache.channelCount(sourceID: source.id) == 3)
    }
    }

// MARK: - M3U-EPG über url-tvg (B-114)

private let sampleM3UWithEPG = """
#EXTM3U url-tvg="http://epg.example/guide.xml"
#EXTINF:-1 tvg-id="das.de" group-title="DE",Das Erste
http://host/stream/1.ts
"""

// Bewusst weit in der Zukunft: Diese allgemeinen Importtests prüfen nicht die B-788-Aufbewahrung.
private let sampleXMLTV = """
<tv>
  <programme start="20990702120000 +0200" stop="20990702130000 +0200" channel="das.de">
    <title>Tagesschau</title>
  </programme>
  <programme start="20990702130000 +0200" stop="20990702140000 +0200" channel="das.de">
    <title>Wetter</title>
  </programme>
</tv>
"""

@Suite struct SourceImporterM3UEPGTests {
    private func makeSnapshot() -> SourceSnapshot {
        SourceSnapshot(id: UUID(), kind: .m3uURL, displayName: "M3U mit EPG", credentialRef: UUID(), createdAt: Date())
    }

    /// Transport, der Playlist- und EPG-Anfragen am Host unterscheidet.
    private func makeTransport(playlist: Data, epg: Data?) -> HTTPTransport {
        HTTPTransport { url in
            if url.host() == "epg.example" {
                guard let epg else { throw URLError(.cannotConnectToHost) }
                return epg
            }
            return playlist
        }
    }

    private func xmltvDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMddHHmmss Z"
        return formatter.string(from: date)
    }

    @Test func importM3UWithURLTVGImportsProgrammes() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("https://provider.example/playlist.m3u".utf8))

        let transport = makeTransport(playlist: Data(sampleM3UWithEPG.utf8), epg: Data(sampleXMLTV.utf8))
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        let summary = try await importer.import(source)

        #expect(summary.channelCount == 1)
        #expect(summary.programmeCount == 2)
        #expect(summary.epgSkipped == false)
        #expect(summary.partialFailures.isEmpty)

        let programmes = try await cache.programmes(sourceID: source.id)
        #expect(programmes.count == 2)
        #expect(programmes.allSatisfy { $0.sourceID == source.id })
    }

    /// B-878 B1: Was vor mehr als 12 Stunden endete, entfällt; Laufendes und Kommendes bleiben.
    @Test func importM3URetainsCurrentAndFutureButDropsExpiredProgrammes() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: Data("https://provider.example/playlist.m3u".utf8)
        )

        let now = Date.now
        let epg = """
        <tv>
          <programme start="\(xmltvDate(now.addingTimeInterval(-14 * 3_600)))" \
                     stop="\(xmltvDate(now.addingTimeInterval(-13 * 3_600)))" channel="das.de">
            <title>Abgelaufen</title>
          </programme>
          <programme start="\(xmltvDate(now.addingTimeInterval(-1_800)))" \
                     stop="\(xmltvDate(now.addingTimeInterval(1_800)))" channel="das.de">
            <title>Läuft</title>
          </programme>
          <programme start="\(xmltvDate(now.addingTimeInterval(3_600)))" \
                     stop="\(xmltvDate(now.addingTimeInterval(7_200)))" channel="das.de">
            <title>Zukunft</title>
          </programme>
        </tv>
        """
        let importer = SourceImporter(
            transport: makeTransport(
                playlist: Data(sampleM3UWithEPG.utf8), epg: Data(epg.utf8)
            ),
            store: store,
            cache: cache
        )

        let summary = try await importer.import(source)

        #expect(summary.programmeCount == 2)
        #expect(try await cache.programmes(sourceID: source.id).map(\.title).sorted() == ["Läuft", "Zukunft"])
    }

    @Test func importM3UKeepsOldEPGWhenDownloadFails() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("https://provider.example/playlist.m3u".utf8))

        // Erster Import: EPG erfolgreich.
        _ = try await SourceImporter(
            transport: makeTransport(playlist: Data(sampleM3UWithEPG.utf8), epg: Data(sampleXMLTV.utf8)),
            store: store,
            cache: cache
        ).import(source)
        #expect(try await cache.programmes(sourceID: source.id).count == 2)

        // Refresh mit totem EPG-Endpoint: alter Programmführer bleibt, .epg-Teilfehler.
        let summary = try await SourceImporter(
            transport: makeTransport(playlist: Data(sampleM3UWithEPG.utf8), epg: nil),
            store: store,
            cache: cache
        ).import(source)

        #expect(summary.epgSkipped == true)
        #expect(summary.partialFailures.contains(.epg))
        #expect(try await cache.programmes(sourceID: source.id).count == 2)
    }

    @Test func importM3UWithoutHeaderSkipsEPGWithoutPartialFailure() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("https://provider.example/playlist.m3u".utf8))

        let plainPlaylist = "#EXTM3U\n#EXTINF:-1,Kanal\nhttp://host/stream/1.ts"
        let importer = SourceImporter(
            transport: makeTransport(playlist: Data(plainPlaylist.utf8), epg: nil),
            store: store,
            cache: cache
        )

        let summary = try await importer.import(source)

        #expect(summary.epgSkipped == true)
        #expect(summary.partialFailures.isEmpty)
        #expect(try await cache.programmes(sourceID: source.id).isEmpty)
    }

    @Test func importM3UClearsStaleEPGWhenURLTVGDisappears() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("https://provider.example/playlist.m3u".utf8))

        // Erster Import mit EPG-Quelle.
        _ = try await SourceImporter(
            transport: makeTransport(playlist: Data(sampleM3UWithEPG.utf8), epg: Data(sampleXMLTV.utf8)),
            store: store,
            cache: cache
        ).import(source)
        #expect(try await cache.programmes(sourceID: source.id).count == 2)

        // Anbieter entfernt url-tvg dauerhaft: veralteter Programmführer muss geräumt werden —
        // anders als beim transienten Download-Fehler (dort bleibt der alte Stand bewusst stehen).
        let plainPlaylist = "#EXTM3U\n#EXTINF:-1,Kanal\nhttp://host/stream/1.ts"
        let summary = try await SourceImporter(
            transport: makeTransport(playlist: Data(plainPlaylist.utf8), epg: nil),
            store: store,
            cache: cache
        ).import(source)

        #expect(summary.epgSkipped == true)
        #expect(summary.partialFailures.isEmpty)
        #expect(try await cache.programmes(sourceID: source.id).isEmpty)
    }

    @Test func importM3UTreatsUnusableURLTVGAsMissing() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: Data("https://provider.example/playlist.m3u".utf8))

        let badHeader = "#EXTM3U url-tvg=\"http://\"\n#EXTINF:-1,Kanal\nhttp://host/stream/1.ts"
        let importer = SourceImporter(
            transport: makeTransport(playlist: Data(badHeader.utf8), epg: nil),
            store: store,
            cache: cache
        )

        let summary = try await importer.import(source)

        #expect(summary.epgSkipped == true)
        #expect(summary.partialFailures.isEmpty)

        // Auch die Text-Variante ohne URL-Form gehört in den "unbrauchbar"-Pfad.
        let textHeader = "#EXTM3U url-tvg=\"kein url\"\n#EXTINF:-1,Kanal\nhttp://host/stream/1.ts"
        let summary2 = try await SourceImporter(
            transport: makeTransport(playlist: Data(textHeader.utf8), epg: nil),
            store: store,
            cache: cache
        ).import(source)
        #expect(summary2.epgSkipped == true)
        #expect(summary2.partialFailures.isEmpty)
    }
}

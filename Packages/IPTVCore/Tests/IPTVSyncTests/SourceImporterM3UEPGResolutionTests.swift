import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-733 PR 3: Import-Verdrahtung der Adressauflösung.
struct SourceImporterM3UEPGResolutionTests {
    private let plainPlaylist = """
    #EXTM3U
    #EXTINF:-1 tvg-id="das.de",Das Erste
    http://host/stream/1.ts
    """
    // Bewusst weit in der Zukunft: Diese Adressauflösung prüft nicht die B-788-Aufbewahrung.
    private let xmltv = """
    <tv>
      <programme start="20990701120000 +0200" stop="20990701130000 +0200" channel="das.de">
        <title>Tagesschau</title>
      </programme>
    </tv>
    """

    private func makeSnapshot() -> SourceSnapshot {
        SourceSnapshot(
            id: UUID(), kind: .m3uURL, displayName: "M3U-Quelle",
            credentialRef: UUID(), createdAt: Date()
        )
    }

    private func origin(in container: ModelContainer, sourceID: UUID) throws -> String? {
        try ModelContext(container).fetch(
            FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == sourceID })
        ).first?.epgOriginRaw
    }

    @Test func derivablePlaylistWithoutHeaderImportsProgrammes() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: Data("https://provider.example/get.php?username=demo&password=secret".utf8)
        )
        let transport = HTTPTransport { url in
            if url.path.hasSuffix("/xmltv.php") { return Data(xmltv.utf8) }
            return Data(plainPlaylist.utf8)
        }
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        let summary = try await importer.import(source)

        #expect(summary.programmeCount == 1)
        #expect(summary.epgSkipped == false)
        #expect(summary.partialFailures.isEmpty)
        #expect(try origin(in: container, sourceID: source.id) == "derived")
        let titles = try await cache.programmes(sourceID: source.id).map(\.title)
        #expect(titles == ["Tagesschau"])
    }

    /// Vorher startete dieser Test ohne Altbestand UND
    /// ohne gesetzte Herkunft — „danach leer" wäre also auch dann wahr gewesen, wenn `skipEPGStage`
    /// den Bestand überhaupt nicht angefasst hätte. Jetzt existieren VORHER ein Altbestand und eine
    /// gesetzte Herkunft, und beide müssen `clearingEPGOrigin` tatsächlich geräumt haben.
    @Test func playlistWithoutPatternStillSkipsAndClears() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try await cache.replaceProgrammes(sourceID: source.id, [
            CachedProgrammeDTO(
                channelTvgID: "das.de", title: "Alte Sendung",
                start: Date(timeIntervalSince1970: 1_000), stop: Date(timeIntervalSince1970: 2_000)
            )
        ], epgOrigin: .set("derived"))
        #expect(try origin(in: container, sourceID: source.id) == "derived")
        #expect(try await cache.programmes(sourceID: source.id).isEmpty == false)
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: Data("https://provider.example/playlist.m3u".utf8)
        )
        let importer = SourceImporter(
            transport: HTTPTransport { _ in Data(plainPlaylist.utf8) },
            store: store,
            cache: cache
        )

        let summary = try await importer.import(source)

        #expect(summary.epgSkipped == true)
        #expect(summary.epgSkipReason == .noAddressInPlaylist)
        #expect(summary.partialFailures.isEmpty)
        #expect(try await cache.programmes(sourceID: source.id).isEmpty)
        #expect(try origin(in: container, sourceID: source.id) == nil)
    }

    @Test func unreachableDerivationKeepsOldProgrammes() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try await cache.replaceProgrammes(sourceID: source.id, [
            CachedProgrammeDTO(
                channelTvgID: "das.de", title: "Bestehende Sendung",
                start: Date(timeIntervalSince1970: 1_000), stop: Date(timeIntervalSince1970: 2_000)
            )
        ])
        let store = InMemoryCredentialStore()
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: Data("https://provider.example/get.php?username=demo&password=secret".utf8)
        )
        let importer = SourceImporter(
            transport: HTTPTransport { url in
                if url.path.hasSuffix("/xmltv.php") { throw URLError(.cannotConnectToHost) }
                return Data(plainPlaylist.utf8)
            },
            store: store,
            cache: cache
        )

        let summary = try await importer.import(source)

        #expect(summary.epgSkipped == true)
        #expect(summary.partialFailures == [.epg])
        let titles = try await cache.programmes(sourceID: source.id).map(\.title)
        #expect(titles == ["Bestehende Sendung"])
    }

    @Test func customPayloadWithoutHeaderImportsFromOverride() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        let override = "https://custom.example/xmltv.php?username=demo&password=secret"
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: try M3UCredentialPayload(
                version: 2,
                playlistURL: "https://provider.example/playlist.m3u",
                epgOverrideURL: override
            ).encoded()
        )
        let transport = HTTPTransport { url in
            if url.host() == "custom.example" { return Data(xmltv.utf8) }
            return Data(plainPlaylist.utf8)
        }
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        let summary = try await importer.import(source)

        #expect(summary.programmeCount == 1)
        #expect(summary.epgSkipped == false)
        #expect(try origin(in: container, sourceID: source.id) == "custom")
    }

    /// Bisher war nur die erfolgreiche eigene Adresse und
    /// die unerreichbare ABGELEITETE Adresse getestet — der Weg `epgOverrideURL` → Abruf genau
    /// dieser einen Adresse → Fehlschlag lief ungedeckt. Ein versehentliches `skipEPGStage` auf
    /// diesem Zweig würde den Altbestand LÖSCHEN statt ihn stehen zu lassen; dieser Test belegt,
    /// dass das nicht passiert.
    @Test func unreachableCustomOverrideKeepsOldProgrammes() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try await cache.replaceProgrammes(sourceID: source.id, [
            CachedProgrammeDTO(
                channelTvgID: "das.de", title: "Bestehende Sendung",
                start: Date(timeIntervalSince1970: 1_000), stop: Date(timeIntervalSince1970: 2_000)
            )
        ])
        let store = InMemoryCredentialStore()
        let override = "https://custom.example/xmltv.php?username=demo&password=secret"
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: try M3UCredentialPayload(
                version: 2,
                playlistURL: "https://provider.example/playlist.m3u",
                epgOverrideURL: override
            ).encoded()
        )
        let importer = SourceImporter(
            transport: HTTPTransport { url in
                if url.host() == "custom.example" { throw URLError(.cannotConnectToHost) }
                return Data(plainPlaylist.utf8)
            },
            store: store,
            cache: cache
        )

        let summary = try await importer.import(source)

        #expect(summary.epgSkipped == true)
        #expect(summary.partialFailures == [.epg])
        let titles = try await cache.programmes(sourceID: source.id).map(\.title)
        #expect(titles == ["Bestehende Sendung"])
    }

    @Test func markerWithoutLocalPayloadSkipsWithoutClearing() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let source = SourceSnapshot(
            id: UUID(), kind: .m3uURL, displayName: "M3U-Quelle",
            credentialRef: UUID(), createdAt: Date(), epgOverrideSetAt: Date()
        )
        try seedSource(source, in: container)
        try await cache.replaceProgrammes(sourceID: source.id, [
            CachedProgrammeDTO(
                channelTvgID: "das.de", title: "Bestehende Sendung",
                start: Date(timeIntervalSince1970: 1_000), stop: Date(timeIntervalSince1970: 2_000)
            )
        ])
        let store = InMemoryCredentialStore()
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: Data("https://provider.example/get.php?username=demo&password=secret".utf8)
        )
        let importer = SourceImporter(
            transport: HTTPTransport { _ in Data(plainPlaylist.utf8) },
            store: store,
            cache: cache
        )

        let summary = try await importer.import(source)

        #expect(summary.epgSkipped == true)
        #expect(summary.epgSkipReason == .customAddressMissingOnDevice)
        #expect(summary.partialFailures.isEmpty)
        let titles = try await cache.programmes(sourceID: source.id).map(\.title)
        #expect(titles == ["Bestehende Sendung"])
    }

    /// T3 (Nachtrag zur Arbeitsliste PR 4), erste Richtung: Secret ist v2 MIT Übersteuerung,
    /// `epgOverrideSetAt` ist `nil` (Punkt-3-Zustand — trifft auf einem Zweitgerät zu, dessen
    /// per iCloud-Keychain gesynctes Secret bereits angekommen ist, während der über CloudKit
    /// separat synchronisierte Marker noch nachzieht). `M3UEPGAddressResolution.resolve` prüft
    /// die lokal vorhandene, brauchbare Übersteuerung VOR dem Marker (s. dortige Reihenfolge) —
    /// dieses Gerät nutzt die Adresse also direkt, der fehlende Marker bleibt hier folgenlos.
    /// Funktional bereits von `customPayloadWithoutHeaderImportsFromOverride` mitgedeckt (auch
    /// dort ein Snapshot ohne Marker); dieser Test macht den Punkt-3-Bezug explizit.
    @Test func overrideSecretWithoutMarkerStillUsesCustomAddress() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot() // epgOverrideSetAt bleibt nil — s. Doku oben.
        try seedSource(source, in: container)
        let override = "https://custom.example/xmltv.php?username=demo&password=secret"
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: try M3UCredentialPayload(
                version: 2,
                playlistURL: "https://provider.example/playlist.m3u",
                epgOverrideURL: override
            ).encoded()
        )
        let transport = HTTPTransport { url in
            if url.host() == "custom.example" { return Data(xmltv.utf8) }
            return Data(plainPlaylist.utf8)
        }
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        let summary = try await importer.import(source)

        #expect(summary.epgSkipped == false)
        #expect(try origin(in: container, sourceID: source.id) == "custom")
    }

    /// T2 (Nachtrag zur Arbeitsliste PR 3): `setEPGOrigin` legt bei fehlender Meta-Zeile eine neue
    /// an (B-733 PR 3, Punkt 4) — ein Zweig, den ein voller Import praktisch nie trifft, weil die
    /// Kanal-Stufe die Zeile bereits vor der EPG-Stufe anlegt (`registerSourceForCacheCleanup`).
    /// Direkter Aufruf auf einer Quelle OHNE jede vorherige Cache-Aktivität trifft ihn absichtlich.
    /// „Genau eine" ist der eigentliche Punkt: Doppelte Meta-Zeilen kommen in diesem Modell real
    /// vor, dafür existiert die Konsolidierungslogik (`consolidatedSourceMeta`).
    @Test func setEPGOriginCreatesExactlyOneMetaRowWhenNoneExists() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let source = makeSnapshot()
        try seedSource(source, in: container)

        try await cache.setEPGOrigin("derived", sourceID: source.id)

        let sourceID = source.id
        let rows = try ModelContext(container).fetch(
            FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == sourceID })
        )
        #expect(rows.count == 1)
        #expect(rows.first?.epgOriginRaw == "derived")
    }

    /// T3 (Nachtrag zur Arbeitsliste PR 3): Hält die Punkt-5-Entscheidung fest — `epgOriginRaw` ist
    /// ein VERLAUF („zuletzt erfolgreich von dort"), kein ZUSTAND. Ein zweiter, gescheiterter Abruf
    /// nach einem erfolgreichen `derived`-Import lässt den Wert unverändert stehen, exakt wie beim
    /// Programmführer selbst (B-600: alter Bestand bleibt vollständig sichtbar). Siehe die
    /// ausführliche Begründung an `CachedSourceMeta.epgOriginRaw`.
    @Test func originStaysAtLastSuccessAfterASubsequentFailure() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: Data("https://provider.example/get.php?username=demo&password=secret".utf8)
        )
        let reachableTransport = HTTPTransport { url in
            if url.path.hasSuffix("/xmltv.php") { return Data(xmltv.utf8) }
            return Data(plainPlaylist.utf8)
        }
        let unreachableTransport = HTTPTransport { url in
            if url.path.hasSuffix("/xmltv.php") { throw URLError(.cannotConnectToHost) }
            return Data(plainPlaylist.utf8)
        }
        let firstImporter = SourceImporter(transport: reachableTransport, store: store, cache: cache)

        let firstSummary = try await firstImporter.import(source)
        #expect(firstSummary.epgSkipped == false)
        #expect(try origin(in: container, sourceID: source.id) == "derived")

        // Neuer Importer für den zweiten Lauf — derselbe Store/Cache, nur der Transport wechselt.
        // Ein gemeinsam gefangener veränderlicher Zustand wäre unter Swift 6 strict concurrency an
        // dieser Stelle ohnehin kein `@Sendable`-Abschluss.
        let secondImporter = SourceImporter(transport: unreachableTransport, store: store, cache: cache)
        let secondSummary = try await secondImporter.import(source)

        #expect(secondSummary.epgSkipped == true)
        #expect(secondSummary.partialFailures == [.epg])
        #expect(try origin(in: container, sourceID: source.id) == "derived")
        let titles = try await cache.programmes(sourceID: source.id).map(\.title)
        #expect(titles == ["Tagesschau"])
    }

    @Test func headerAddressStillSetsHeaderOrigin() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: Data("https://provider.example/playlist.m3u".utf8)
        )
        let playlist = """
        #EXTM3U url-tvg="https://guide.example/xmltv.xml"
        #EXTINF:-1 tvg-id="das.de",Das Erste
        http://host/stream/1.ts
        """
        let transport = HTTPTransport { url in
            if url.host() == "guide.example" { return Data(xmltv.utf8) }
            return Data(playlist.utf8)
        }
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        let summary = try await importer.import(source)

        #expect(summary.programmeCount == 1)
        #expect(summary.epgSkipped == false)
        #expect(try origin(in: container, sourceID: source.id) == "header")
    }
}

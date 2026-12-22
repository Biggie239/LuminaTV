import Testing
import Foundation
import SwiftData
import IPTVModels
import IPTVParsing
import IPTVProviders
@testable import IPTVSync

/// B-891 PR 2: Datenweg des Senderarchivs — Mapping, Schema, Snapshot, Zeitzone, Auflösung.
/// Keine Oberfläche, keine Sitzung. Fixtures ohne echte Zugangsdaten.
@Suite struct ArchiveDataTests {
    // MARK: - Mapping

    private func liveStream(json: String) throws -> XtreamLiveStream {
        try JSONDecoder().decode(XtreamLiveStream.self, from: Data(json.utf8))
    }

    private func streamJSON(archive: String?, duration: String?) -> String {
        var fields = ["\"name\": \"Sender\"", "\"stream_id\": 7", "\"stream_type\": \"live\""]
        if let archive { fields.append("\"tv_archive\": \(archive)") }
        if let duration { fields.append("\"tv_archive_duration\": \(duration)") }
        return "{ \(fields.joined(separator: ", ")) }"
    }

    struct ArchiveCase: Sendable, CustomTestStringConvertible {
        let archive: String?
        let duration: String?
        let expected: Int
        var testDescription: String { "tv_archive=\(archive ?? "-") dauer=\(duration ?? "-") -> \(expected)" }
    }

    @Test(arguments: [
        ArchiveCase(archive: "1", duration: "3", expected: 3),            // Zahlen
        ArchiveCase(archive: "\"1\"", duration: "\"7\"", expected: 7),  // Texte, wie viele Panels sie liefern
        ArchiveCase(archive: "1", duration: "0", expected: 0),            // Dauer 0
        ArchiveCase(archive: "1", duration: "-2", expected: 0),           // negative Dauer
        ArchiveCase(archive: "1", duration: nil, expected: 0),            // Dauer fehlt
        ArchiveCase(archive: "1", duration: "\"\"", expected: 0),         // Dauer leer
        ArchiveCase(archive: "0", duration: "5", expected: 0),            // Archiv aus trotz Dauer
        ArchiveCase(archive: "2", duration: "5", expected: 0),            // nur genau 1 zählt
        ArchiveCase(archive: nil, duration: "5", expected: 0)             // Schalter fehlt
    ])
    func xtreamMappingSetztArchivtiefe(_ testCase: ArchiveCase) throws {
        let stream = try liveStream(json: streamJSON(archive: testCase.archive, duration: testCase.duration))
        #expect(ImportMapping.xtreamLive(stream).archiveDays == testCase.expected)
    }

    @Test func m3uSenderBehaltenNull() {
        let item = ParsedM3UItem(name: "TV", url: "http://h/s.ts")
        #expect(ImportMapping.m3uItem(item).archiveDays == 0)
    }

    @Test func xtreamFilmeUndSerienTragenNull() {
        let film = XtreamVODStream(
            num: 1, name: "F", streamID: 1, streamIcon: nil, categoryID: nil, rating: nil,
            added: nil, containerExtension: "mp4"
        )
        #expect(ImportMapping.xtreamVOD(film).archiveDays == 0)
    }

    // MARK: - Modell, Snapshot, PlayableItem

    @Test func snapshotKopiertArchivtiefe() {
        let kanal = CachedChannel(streamID: "1", name: "A", sourceID: UUID(), archiveDays: 4)
        #expect(CachedChannelSnapshot(copying: kanal).archiveDays == 4)
        #expect(CachedChannelSnapshot(copying: CachedChannel(streamID: "2", name: "B")).archiveDays == 0)
    }

    @Test func snapshotDekodiertAlteSnapshotsOhneDasFeld() throws {
        let snapshot = CachedChannelSnapshot(
            copying: CachedChannel(streamID: "1", name: "A", sourceID: UUID(), archiveDays: 4)
        )
        let data = try JSONEncoder().encode(snapshot)
        #expect(try JSONDecoder().decode(CachedChannelSnapshot.self, from: data).archiveDays == 4)

        // Ein vor B-891 gespeicherter Snapshot kennt den Schlüssel nicht.
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json.removeValue(forKey: "archiveDaysStorage") != nil)
        let alt = try JSONSerialization.data(withJSONObject: json)
        let dekodiert = try JSONDecoder().decode(CachedChannelSnapshot.self, from: alt)
        #expect(dekodiert.archiveDays == 0)
        #expect(dekodiert.streamID == "1")
    }

    @Test func nullTiefeWirdNichtGeschriebenUndVergleichtGleich() throws {
        let a = CachedChannelSnapshot(streamID: "1", name: "A", kind: .live, sourceID: nil, archiveDays: 0)
        let b = CachedChannelSnapshot(streamID: "1", name: "A", kind: .live, sourceID: nil)
        #expect(a == b)
        #expect(a != CachedChannelSnapshot(streamID: "1", name: "A", kind: .live, sourceID: nil, archiveDays: 2))
        let json = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(a)) as? [String: Any]
        )
        #expect(json["archiveDaysStorage"] == nil)
    }

    @Test func playableItemUebernimmtArchivtiefeNurAusDemKanalSnapshot() {
        let mit = CachedChannelSnapshot(streamID: "1", name: "A", kind: .live, sourceID: nil, archiveDays: 3)
        #expect(PlayableItem(channelSnapshot: mit, title: "A").archiveDays == 3)
        #expect(PlayableItem(streamID: "2", title: "x", kind: .live).archiveDays == 0)
        #expect(PlayableItem(streamID: "3", title: "x", kind: .vod, archiveDays: -5).archiveDays == 0)
        let episode = XtreamEpisode(id: 9, episodeNum: 1, title: "E", containerExtension: "mkv", season: 1)
        #expect(PlayableItem(episode: episode, seriesTitle: "S", sourceID: nil, parentSeriesStreamID: nil)?
            .archiveDays == 0)
    }

    @Test func archivtiefeUeberlebtDenImportBisInDenSnapshot() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, kind: .xtream, in: container)
        let repo = ChannelCacheRepository.make(modelContainer: container)
        try await repo.replaceChannels(sourceID: sourceID, [
            CachedChannelDTO(streamID: "1", name: "Mit", groupTitle: "G", kind: .live, archiveDays: 3),
            CachedChannelDTO(streamID: "2", name: "Ohne", groupTitle: "G", kind: .live)
        ])
        let page = try await repo.channels(
            sourceID: sourceID, kind: .live, groupTitle: "G", limit: 10, offset: 0, sort: .nameAsc
        )
        #expect(page.first { $0.name == "Mit" }?.archiveDays == 3)
        #expect(page.first { $0.name == "Ohne" }?.archiveDays == 0)
    }

    // MARK: - Schema und Bestands-Store

    @Test func schemaTraegtDieVorgabewerte() throws {
        let channel = try #require(Schema([CachedChannel.self]).entities.first { $0.name == "CachedChannel" })
        let days = try #require(channel.attributes.first { $0.name == "archiveDays" })
        #expect(days.defaultValue as? Int == 0)
        #expect(!days.isOptional)
        // Kein Index, kein Unique-Merkmal.
        #expect(!channel.uniquenessConstraints.flatMap { $0 }.contains("archiveDays"))

        let meta = try #require(Schema([CachedSourceMeta.self]).entities.first { $0.name == "CachedSourceMeta" })
        let zone = try #require(meta.attributes.first { $0.name == "serverTimeZoneID" })
        #expect(zone.isOptional)
    }

    /// Ein echter Alt-Store lässt sich nicht bauen (das Schema kennt die Spalten schon). Belegt wird,
    /// dass ein Bestands-Store mit Zeilen im lokalen Schema klaglos wieder öffnet, die neuen Felder
    /// ihre Vorgabe tragen und gesetzte Werte den Neustart überleben.
    @Test func bestandsStoreOeffnetMitVorgabeUndBehaeltWerte() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "archiv-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appending(path: "local.store")
        let sourceID = UUID()

        let schema = ModelContainerFactory.localSchema
        do {
            let container = try ModelContainer(
                for: schema, configurations: ModelConfiguration(schema: schema, url: storeURL)
            )
            let context = ModelContext(container)
            context.insert(CachedChannel(streamID: "alt", name: "Bestand", sourceID: sourceID))
            context.insert(CachedChannel(streamID: "neu", name: "Neu", sourceID: sourceID, archiveDays: 5))
            let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: .now)
            meta.serverTimeZoneID = "Europe/Amsterdam"
            context.insert(meta)
            try context.save()
        }

        let container = try ModelContainer(
            for: schema, configurations: ModelConfiguration(schema: schema, url: storeURL)
        )
        let context = ModelContext(container)
        let channels = try context.fetch(FetchDescriptor<CachedChannel>())
        #expect(channels.first { $0.streamID == "alt" }?.archiveDays == 0)
        #expect(channels.first { $0.streamID == "neu" }?.archiveDays == 5)
        #expect(try context.fetch(FetchDescriptor<CachedSourceMeta>()).first?.serverTimeZoneID == "Europe/Amsterdam")
    }
}

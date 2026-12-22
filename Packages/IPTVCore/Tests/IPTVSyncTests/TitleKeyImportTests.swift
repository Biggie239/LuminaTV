import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P2 (Plan 3.3, Abschnitt 11 „Kennung beim Import"): Die Titel-Kennung entsteht im Import,
/// im selben Aktor, vor dem Einfügen — und der Stempel kippt im selben `save()` wie der Marker.
@Suite struct TitleKeyImportTests {
    private func movie(_ id: String, _ name: String, tmdb: Int? = nil, group: String = "Filme") -> CachedChannelDTO {
        CachedChannelDTO(
            streamID: id, name: name, groupTitle: group, kind: .vod, providerTMDBID: tmdb
        )
    }

    private func stored(_ container: ModelContainer, _ sourceID: UUID) throws -> [CachedChannel] {
        let context = ModelContext(container)
        return try context.fetch(FetchDescriptor<CachedChannel>(
            predicate: #Predicate { $0.sourceID == sourceID }, sortBy: [SortDescriptor(\.importOrder)]
        ))
    }

    private func meta(_ container: ModelContainer, _ sourceID: UUID) throws -> CachedSourceMeta? {
        let context = ModelContext(container)
        return try context.fetch(FetchDescriptor<CachedSourceMeta>(
            predicate: #Predicate { $0.sourceID == sourceID }
        )).first
    }

    @Test func xtreamFilmeBekommenNummernKennungUndNurIhrStempel() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, kind: .xtream, in: container)

        try await repo.replaceChannels(sourceID: sourceID, kind: .vod, [
            movie("1", "DE| Matrix (1999)", tmdb: 603),
            movie("2", "EN| The Matrix (1999)", tmdb: 603, group: "Englisch"),
            movie("3", "Anderer Film (2001)", tmdb: 77)
        ])

        let rows = try stored(container, sourceID)
        #expect(rows.map(\.titleKey) == ["t:603", "t:603", "t:77"])
        let meta = try #require(try meta(container, sourceID))
        #expect(meta.vodTitleKeyVersion == TitleIdentity.ruleVersion)
        // Kind-gescopter Import: die anderen Arten und das Verzeichnis bleiben ungestempelt.
        #expect(meta.seriesTitleKeyVersion == 0)
        #expect(meta.seriesDirectoryTitleKeyVersion == 0)
        #expect(meta.hasCurrentTitleKeys(for: .vod))
        #expect(!meta.hasCurrentTitleKeys(for: .series))
        #expect(!meta.hasCurrentTitleKeys(for: .live))
    }

    @Test func m3uImportTraegtNamenKennungenFuerFilmeUndVerzeichnisUndLeerFuerLiveUndFolgen() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let episode: (String, String, String) -> CachedChannelDTO = { id, name, group in
            CachedChannelDTO(
                streamID: id, name: name, groupTitle: group, kind: .series,
                seriesKey: "die serie 2019", seriesDisplayTitle: "Die Serie (2019)",
                seasonNumber: 1, episodeNumber: 1
            )
        }
        try await repo.replaceChannels(sourceID: sourceID, [
            CachedChannelDTO(streamID: "l1", name: "Sender Eins", groupTitle: "TV", kind: .live),
            movie("m1", "DE| Pig (2021)", group: "Deutsch"),
            movie("m2", "EN| Pig (2021)", group: "Englisch"),
            movie("m3", "Ohne Jahr"),
            episode("e1", "Die Serie (2019) S01 E01", "Serien A"),
            episode("e2", "Die Serie (2019) S01 E01", "Serien B")
        ])

        let rows = Dictionary(uniqueKeysWithValues: try stored(container, sourceID).map { ($0.streamID, $0.titleKey) })
        #expect(rows["l1"] == "")
        #expect(rows["m1"] == rows["m2"])
        #expect(rows["m1"]?.hasPrefix("n:") == true)
        #expect(rows["m3"] == "")
        // M3U-Folgenzeilen bleiben leer; ihre Serie führt das Verzeichnis.
        #expect(rows["e1"] == "")
        #expect(rows["e2"] == "")

        let context = ModelContext(container)
        let directory = try context.fetch(FetchDescriptor<CachedSeries>(
            sortBy: [SortDescriptor(\.groupTitle)]
        ))
        #expect(directory.count == 2)
        #expect(Set(directory.map(\.titleKey)).count == 1)
        #expect(directory.first?.titleKey.hasPrefix("n:") == true)

        let meta = try #require(try meta(container, sourceID))
        #expect(meta.vodTitleKeyVersion == TitleIdentity.ruleVersion)
        #expect(meta.seriesTitleKeyVersion == TitleIdentity.ruleVersion)
        #expect(meta.hasCurrentSeriesDirectoryTitleKeys)
    }

    @Test func schnappschussTraegtDieKennung() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, kind: .xtream, in: container)
        try await repo.replaceChannels(sourceID: sourceID, kind: .vod, [movie("1", "Film (2020)", tmdb: 5)])

        let snapshot = try #require(try await repo.channels(sourceID: sourceID).first)
        #expect(snapshot.titleKey == "t:5")
        // Alte Snapshots ohne den Schlüssel dekodieren weiter (Feld ist optional gespeichert).
        let encoded = try JSONEncoder().encode(snapshot)
        var json = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        json.removeValue(forKey: "titleKeyStorage")
        let legacy = try JSONDecoder().decode(
            CachedChannelSnapshot.self, from: JSONSerialization.data(withJSONObject: json)
        )
        #expect(legacy.titleKey == "")
    }

    /// Ein Fehler im Schreiblauf (hier in Phase ②) lässt den Stempel aus — er steht ausschließlich
    /// im Umschwenk-`save()`.
    @Test func fehlgeschlagenerSchreiblaufStempeltNicht() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, kind: .xtream, in: container)

        struct Boom: Error {}
        await #expect(throws: Boom.self) {
            try await repo.swapForTest(sourceID: sourceID, scopedKind: .vod) { _, _ in throw Boom() }
        }
        let meta = try meta(container, sourceID)
        #expect(meta?.vodTitleKeyVersion ?? 0 == 0)
        #expect(meta?.hasCurrentTitleKeys(for: .vod) != true)
    }

    /// Film und Serie werden getrennt zugeordnet (die Identität ist (Quelle, Art, Kennung)); Live
    /// bleibt leer, auch mit Jahr im Namen.
    @Test func artenWerdenGetrenntZugeordnetUndLiveBleibtLeer() {
        let keys = ChannelCacheRepository.titleKeys(for: [
            movie("1", "Dune (2021)", tmdb: 10),
            CachedChannelDTO(streamID: "2", name: "Dune (2021)", kind: .series, providerTMDBID: 10),
            CachedChannelDTO(streamID: "3", name: "Sender (2021)", kind: .live)
        ])
        #expect(keys == ["t:10", "t:10", ""])
    }
}

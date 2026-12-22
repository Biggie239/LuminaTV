import Testing
import Foundation
import SwiftData
import IPTVModels
import IPTVParsing
import IPTVProviders
@testable import IPTVSync

/// B-893 Teil 3: Das Radio-Kennzeichen reist von der Playlist bis in den Player.
@Suite struct RadioFlagTests {
    // MARK: - Mapping

    @Test func m3uMappingSetztDasKennzeichenNurFuerLive() {
        let radio = ParsedM3UItem(name: "Funk", url: "http://h/s.ts", isRadio: true)
        #expect(ImportMapping.m3uItem(radio).isRadio)

        let film = ParsedM3UItem(name: "Film", url: "http://h/movie/u/p/1.mp4", isRadio: true)
        #expect(ImportMapping.m3uItem(film).kind == .vod)
        #expect(!ImportMapping.m3uItem(film).isRadio)

        let serie = ParsedM3UItem(name: "Serie S01E01", url: "http://h/series/u/p/2.mkv", isRadio: true)
        #expect(ImportMapping.m3uItem(serie).kind == .series)
        #expect(!ImportMapping.m3uItem(serie).isRadio)

        #expect(!ImportMapping.m3uItem(ParsedM3UItem(name: "TV", url: "http://h/s.ts")).isRadio)
    }

    private func xtream(_ type: String?) -> XtreamLiveStream {
        XtreamLiveStream(
            num: 1, name: "Sender", streamType: type, streamID: 5, streamIcon: nil,
            epgChannelID: nil, categoryID: nil, tvArchive: nil, tvArchiveDuration: nil
        )
    }

    @Test func xtreamErkenntRadioNurAmExaktenWert() {
        #expect(ImportMapping.xtreamLive(xtream("radio_streams")).isRadio)
        #expect(!ImportMapping.xtreamLive(xtream("live")).isRadio)
        #expect(!ImportMapping.xtreamLive(xtream("Radio_Streams")).isRadio)
        #expect(!ImportMapping.xtreamLive(xtream("radio")).isRadio)
        #expect(!ImportMapping.xtreamLive(xtream(nil)).isRadio)
    }

    @Test func xtreamFilmeUndSerienTragenNie() {
        let film = XtreamVODStream(
            num: 1, name: "F", streamID: 1, streamIcon: nil, categoryID: nil, rating: nil,
            added: nil, containerExtension: "mp4"
        )
        #expect(!ImportMapping.xtreamVOD(film).isRadio)
    }

    // MARK: - Modell, Snapshot, PlayableItem

    @Test func snapshotKopiertDasKennzeichen() {
        let radio = CachedChannel(streamID: "1", name: "Funk", sourceID: UUID(), isRadio: true)
        #expect(CachedChannelSnapshot(copying: radio).isRadio)
        #expect(!CachedChannelSnapshot(copying: CachedChannel(streamID: "2", name: "TV")).isRadio)
    }

    @Test func snapshotDekodiertAlteSnapshotsOhneDasFeld() throws {
        let snapshot = CachedChannelSnapshot(
            copying: CachedChannel(streamID: "1", name: "Funk", sourceID: UUID(), isRadio: true)
        )
        let data = try JSONEncoder().encode(snapshot)
        #expect(try JSONDecoder().decode(CachedChannelSnapshot.self, from: data).isRadio)

        // Ein vor Teil 3 gespeicherter Snapshot kennt den Schlüssel nicht.
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "radioStorage")
        let alt = try JSONSerialization.data(withJSONObject: json)
        let dekodiert = try JSONDecoder().decode(CachedChannelSnapshot.self, from: alt)
        #expect(!dekodiert.isRadio)
        #expect(dekodiert.streamID == "1")
    }

    @Test func kennzeichenAusDemSnapshotGleichtEinemOhne() {
        let a = CachedChannelSnapshot(streamID: "1", name: "A", kind: .live, sourceID: nil, isRadio: false)
        let b = CachedChannelSnapshot(streamID: "1", name: "A", kind: .live, sourceID: nil)
        #expect(a == b)
        #expect(a != CachedChannelSnapshot(streamID: "1", name: "A", kind: .live, sourceID: nil, isRadio: true))
    }

    @Test func playableItemUebernimmtDasKennzeichenAusDemSnapshot() {
        let radio = CachedChannelSnapshot(streamID: "1", name: "Funk", kind: .live, sourceID: nil, isRadio: true)
        #expect(PlayableItem(channelSnapshot: radio, title: radio.name).isRadio)
        let tv = CachedChannelSnapshot(streamID: "2", name: "TV", kind: .live, sourceID: nil)
        #expect(!PlayableItem(channelSnapshot: tv, title: tv.name).isRadio)
        #expect(!PlayableItem(streamID: "3", title: "x", kind: .vod).isRadio)
    }

    @Test func kennzeichenUeberlebtDenImportBisInDenSnapshot() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, kind: .m3uURL, in: container)
        let repo = ChannelCacheRepository.make(modelContainer: container)
        try await repo.replaceChannels(sourceID: sourceID, [
            CachedChannelDTO(streamID: "1", name: "Funk", groupTitle: "G", kind: .live, isRadio: true),
            CachedChannelDTO(streamID: "2", name: "Fernsehen", groupTitle: "G", kind: .live)
        ])
        let page = try await repo.channels(
            sourceID: sourceID, kind: .live, groupTitle: "G", limit: 10, offset: 0, sort: .nameAsc
        )
        #expect(page.first { $0.name == "Funk" }?.isRadio == true)
        #expect(page.first { $0.name == "Fernsehen" }?.isRadio == false)
    }

    @Test func schemaTraegtDenVorgabewert() throws {
        let entity = try #require(Schema([CachedChannel.self]).entities.first { $0.name == "CachedChannel" })
        let attribute = try #require(entity.attributes.first { $0.name == "isRadio" })
        #expect(attribute.defaultValue as? Bool == false)
    }
}

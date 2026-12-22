#if DEBUG
import Foundation
import IPTVModels
import IPTVSync
import SwiftData

extension TVVersionHarness {
    /// UT8: Das Raster der Gruppe mit dem Titel in zwei Fassungen und der Einzelkarte; der Favorit liegt nur an `film-0`. Das Schreib-Tor bleibt
    /// zu (der Simulator öffnet es nie, und kein Prüfstand darf es mit einer Testnaht öffnen: `TitleGroupingWriteGateTests`): Das Kartenmenü
    /// ist der Basisweg.
    static func seedRaster(in container: ModelContainer, source: Source) {
        let generation = UUID()
        let context = container.mainContext
        let meta = CachedSourceMeta(sourceID: source.id, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .vod)
        context.insert(meta)
        let group = TVVersionFixtureData.rasterGroup
        context.insert(CachedChannelGroup(sourceID: source.id, kind: .vod, groupTitle: group, channelCount: 3, generation: generation))
        let rows = [
            ("film-0", TVVersionFixtureData.filmTitle, TVVersionFixtureData.titleKey),
            ("film-1", TVVersionFixtureData.filmTitle, TVVersionFixtureData.titleKey),
            ("film-c", TVVersionFixtureData.favoritesSingleTitle, "t:fixture-einzel")
        ]
        for (index, (streamID, name, key)) in rows.enumerated() {
            context.insert(CachedChannel(
                streamID: streamID, name: name, groupTitle: group, streamURL: "", kind: .vod, sourceID: source.id,
                importOrder: index, generation: generation, titleKey: key
            ))
        }
        context.insert(FavoriteChannel(channelStreamID: "film-0", sourceID: source.id, kind: .vod))
    }
}
#endif

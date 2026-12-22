import Foundation
import IPTVModels
import IPTVSync
@testable import IPTVMetadata

/// Baustoff der Kopf-Dateitests: ein Schlüssel und ein Slide-Modell ohne Datenbank.
enum CatalogHeroTestSupport {
    static func key(
        sourceID: UUID = UUID(), kind: ChannelKind = .vod, generation: UUID? = UUID(),
        trendFetchedAt: Date? = Date(), derivationVersion: Int = 0,
        hiddenGroups: [String] = [], startGroups: String = "\u{0}"
    ) -> CatalogHeroCacheKey {
        CatalogHeroCacheKey(
            sourceID: sourceID, kind: kind, catalogGeneration: generation,
            derivationVersion: derivationVersion, trendFetchedAt: trendFetchedAt,
            contentLanguage: "de-DE", hiddenGroups: hiddenGroups, startGroups: startGroups,
            allowsArtwork: true, allowsInformation: true, hasAPIKey: false
        )
    }

    static func channel(_ streamID: String, group: String? = "Filme") -> CachedChannelSnapshot {
        CachedChannelSnapshot(
            streamID: streamID, name: "Film \(streamID)", logoURL: "https://anbieter.test/\(streamID).jpg",
            groupTitle: group, kind: .vod, sourceID: nil,
            providerAddedAt: Date(timeIntervalSince1970: 1_700_000_000.25),
            firstSeenAt: Date(timeIntervalSince1970: 1_700_000_100.5)
        )
    }

    static func slide(
        _ id: String, versions: [CachedChannelSnapshot]? = nil
    ) -> CatalogHeroSlideModel {
        let all = versions ?? [channel(id)]
        return CatalogHeroSlideModel(
            id: id,
            target: .movie(CatalogHeroVersions(all)!),
            posterURL: "https://anbieter.test/\(id).jpg",
            title: "Film \(id)", categoryTitle: "Filme", overview: "Handlung",
            ratingText: "7.5", yearText: "2024", genreText: nil, pot: .recent
        )
    }
}

extension CatalogHeroFileStore {
    /// Schreibt mit einem soeben geholten Ticket — für Tests, die das Ticket nicht prüfen. Die
    /// Ticket-Tests (`CatalogHeroFileStoreTicketTests`) rufen `write(…ticket:)` unmittelbar.
    func write(
        slides: [CatalogHeroSlideModel], key: CatalogHeroCacheKey, builtAt: Date = Date()
    ) throws {
        try write(slides: slides, key: key, ticket: currentTicket(), builtAt: builtAt)
    }
}

extension CatalogHeroFileStore {
    /// Die Plätze der Datei, wenn deren Schlüssel exakt `key` ist (die frühere exakte Lesung).
    func read(key: CatalogHeroCacheKey) -> [CatalogHeroSlideModel]? {
        guard let file = stored(sourceID: key.sourceID, kind: key.kind), file.key == key else { return nil }
        return file.slides
    }
}

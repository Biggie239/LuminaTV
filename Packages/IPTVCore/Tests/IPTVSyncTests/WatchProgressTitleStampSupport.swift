import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P5a (Plan §29.7, Korrekturen A2, A3, A7, A14): Die Stempel-Suiten laufen **zusammen serialisiert**, weil ST2 den
/// gerätelokalen Schalter kurz umlegt; die drei Suiten (Film, Folgen, Marke) sind darunter geschachtelt.
@Suite("Stempel an der Fortschrittszeile (B-908 P5a)", .serialized) enum WatchProgressTitleStamp {
    struct Fields: Equatable {
        var key: String?
        var season: Int?
        var episode: Int?
        var parent: String?
        static let none = Fields(key: nil, season: nil, episode: nil, parent: nil)
    }

    static func list(_ episodes: String) -> String { #"{"seasons":[{"number":2,"episodes":[\#(episodes)]}]}"# }
}

/// Die gemeinsame Bühne der Stempel-Suiten: Behauptungen, Welten, Schreibaufrufe. Alle Namen und Kennungen sind erfunden.
protocol StampTestBed {}

extension StampTestBed {
    typealias Fields = WatchProgressTitleStamp.Fields

    func claim(film id: String = "11", in world: TitleWorld, key: String? = nil) -> ProgressTitleClaim? {
        TitleGroupingReleaseGate.$testOverride.withValue(true) {
            ProgressTitleClaim(item: PlayableItem(
                streamID: id, title: "Testfilm", kind: .vod, sourceID: world.source, titleKey: key ?? world.key
            ))
        }
    }

    func claim(
        episode id: String, parent: String?, season: Int = 2, number: Int = 3, in world: TitleWorld, key: String? = nil
    ) -> ProgressTitleClaim? {
        TitleGroupingReleaseGate.$testOverride.withValue(true) {
            ProgressTitleClaim(item: PlayableItem(
                streamID: id, title: "Testserie — Folge", kind: .series, sourceID: world.source, seriesTitle: "Testserie",
                parentSeriesStreamID: parent, episodeNumbering: EpisodeNumbering(season: season, episode: number),
                titleKey: key ?? world.key
            ))
        }
    }

    func fields(_ world: TitleWorld, _ id: String) throws -> Fields {
        let row = try #require(try world.progressRows().first { $0.streamID == id })
        return Fields(key: row.titleKey, season: row.seasonNumber, episode: row.episodeNumber, parent: row.parentSeriesStreamID)
    }

    func play(
        _ world: TitleWorld, _ id: String, _ kind: ChannelKind, position: Double = 100, duration: Double? = 6000,
        claim: ProgressTitleClaim?, gateOpen: Bool = true
    ) async throws {
        try await TitleGroupingReleaseGate.$testOverride.withValue(gateOpen) {
            try await world.progressRepository().record(
                streamID: id, sourceID: world.source, kind: kind, position: position, duration: duration, title: claim
            )
        }
    }

    func finish(
        _ world: TitleWorld, _ id: String, claim: ProgressTitleClaim?, gateOpen: Bool = true
    ) async throws {
        try await TitleGroupingReleaseGate.$testOverride.withValue(gateOpen) {
            try await world.progressRepository().markFinished(
                streamID: id, sourceID: world.source, kind: .series, title: claim
            )
        }
    }

    func position(_ world: TitleWorld, _ id: String) throws -> Double {
        try #require(try world.progressRows().first { $0.streamID == id }).positionSeconds
    }

    /// Bühne mit einer Xtream-Folge: Serie „P1“ im Katalog (Art `.series`, Kennung der Bühne).
    func xtreamWorld(parentKey: String? = nil) throws -> TitleWorld {
        let world = try TitleWorld(kind: .xtream)
        try world.channel("P1", kind: .series, key: parentKey)
        return world
    }

    /// Bühne mit einer M3U-Folge: Folgenzeile „e1“ (Serie „serie“, Gruppe „Frei“, Staffel 2, Folge 3) und Verzeichniszeile.
    func m3uWorld(directoryKey: String? = nil, group: String = "Frei", season: Int = 2, number: Int = 3) throws -> TitleWorld {
        let world = try TitleWorld()
        try world.channel("e1", kind: .series, group: group, key: "", seriesKey: "serie", season: season, episode: number)
        try world.directory(seriesKey: "serie", group: "Frei", key: directoryKey)
        return world
    }

    /// Eine gespeicherte Folgenliste der Serie „P1“ (JSON wie `SeriesEpisodeListPayload`).
    func storeList(
        _ world: TitleWorld, json: String, version: Int = CachedSeriesEpisodeList.currentPayloadVersion,
        fetchedAt: Date = Date()
    ) throws {
        let context = ModelContext(world.container)
        context.insert(CachedSeriesEpisodeList(
            sourceID: world.source, seriesID: "P1", payload: Data(json.utf8), payloadVersion: version, fetchedAt: fetchedAt
        ))
        try context.save()
    }
}

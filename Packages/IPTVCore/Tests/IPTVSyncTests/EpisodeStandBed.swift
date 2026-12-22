import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Die gemeinsamen Hilfen der Folgenstand-Leser-Suiten (B-908 P5d-2): Aufruf des Lesers mit Tor, Schalter und
/// Prüfnaht, Paare und die häufigsten Fassungen. Die Suiten halten die Bühne in `world`.
@MainActor
protocol EpisodeStandBed {
    var world: EpisodeStandWorld { get }
}

extension EpisodeStandBed {
    func read(
        _ entry: TitleEntryRef? = nil, own: [String] = [], locks: ContentLockSnapshot = .off, enabled: Bool = true,
        open: Bool = true, directoryTitleKey: String? = nil, probe: ChannelCacheRepository.EpisodeStandProbe = .init()
    ) async throws -> TitleEpisodeStandReading {
        try world.save()
        let repository = ChannelCacheRepository.make(modelContainer: world.container)
        let ref = entry ?? world.xtreamEntry()
        return try await TitleGroupingReadGate.$testOverride.withValue(open) {
            try await repository.titleEpisodeStands(
                ChannelCacheRepository.EpisodeStandRequest(
                    entry: ref, directoryTitleKey: directoryTitleKey, ownEpisodeStreamIDs: own, locks: locks,
                    userEnabled: enabled
                ),
                probe: probe
            )
        }
    }

    func pair(_ season: Int, _ episode: Int) -> EpisodeNumbering { EpisodeNumbering(season: season, episode: episode)! }

    /// Die Fassungen „a“ (Einstieg), „b“ und „c“ mit der Kennung des Titels (Xtream).
    func threeVersions() {
        world.version("a", order: 1)
        world.version("b", order: 2)
        world.version("c", order: 3)
    }

    /// Eine fremde Xtream-Folge der Serie `parent`.
    @discardableResult
    func foreignEpisode(
        _ id: String, parent: String, season: Int = 1, number: Int = 1, position: Double = 300, updated: TimeInterval = 5,
        finished: Bool = false
    ) -> WatchProgress {
        world.progress(id, parent: parent, season: season, number: number, position: position, updated: updated, finished: finished)
    }
}

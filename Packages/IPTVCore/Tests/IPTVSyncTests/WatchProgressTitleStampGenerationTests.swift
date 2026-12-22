#if DEBUG
import Testing
import Foundation
@testable import IPTVSync
@testable import IPTVModels

/// B-908 P5c: Die Behauptung eines Fortschrittsschreibers gehört zur Öffnung des Schreib-Tors, in der sie
/// entstand. Nach zu → auf stempelt sie nicht mehr; der Fortschritt wird trotzdem gespeichert. Läuft ohne `testOverride`,
/// allein mit dem Debug-Öffner (Prüfnaht des Umgebungsnachweises), und seriell wie die übrigen Stempel-Suiten.
extension WatchProgressTitleStamp {
    @Suite struct Herkunft: StampTestBed {
        private func open<T>(_ body: () async throws -> T) async rethrows -> T {
            let previous = TitleGroupingReleaseGate.debugWriteRawValue
            defer { TitleGroupingReleaseGate.setDebugWriteOverride(previous) }
            TitleGroupingReleaseGate.setDebugWriteOverride(true)
            return try await TitleGroupingReleaseGate.$evidenceOverride.withValue(true) { try await body() }
        }

        private func filmClaim(_ world: TitleWorld) -> ProgressTitleClaim? {
            ProgressTitleClaim(item: PlayableItem(
                streamID: "11", title: "Testfilm", kind: .vod, sourceID: world.source, titleKey: world.key))
        }

        private func episodeClaim(_ world: TitleWorld) -> ProgressTitleClaim? {
            ProgressTitleClaim(item: PlayableItem(
                streamID: "501", title: "Testserie — Folge", kind: .series, sourceID: world.source, seriesTitle: "Testserie",
                parentSeriesStreamID: "P1", episodeNumbering: EpisodeNumbering(season: 2, episode: 3), titleKey: world.key))
        }

        private func record(_ world: TitleWorld, _ id: String, _ kind: ChannelKind, _ claim: ProgressTitleClaim?) async throws {
            try await world.progressRepository().record(
                streamID: id, sourceID: world.source, kind: kind, position: 100, duration: 6000, title: claim)
        }

        @Test func eineBehauptungAusDerErstenOeffnungStempeltNachZuUndAufNicht() async throws {
            let world = try TitleWorld()
            try world.channel("11")
            try await open {
                let stale = filmClaim(world)
                #expect(stale?.generation == TitleGroupingReleaseGate.generation)
                TitleGroupingReleaseGate.setDebugWriteOverride(false)
                TitleGroupingReleaseGate.setDebugWriteOverride(true)
                try await record(world, "11", .vod, stale)
                #expect(try fields(world, "11") == .none, "alte Generation: kein Identitätsfeld")
                #expect(try position(world, "11") == 100, "der Fortschritt wird trotzdem gespeichert")
            }
        }

        @Test func eineBehauptungDerGleichenGenerationStempelt() async throws {
            let world = try TitleWorld()
            try world.channel("11")
            try await open {
                try await record(world, "11", .vod, filmClaim(world))
                #expect(try fields(world, "11") == Fields(key: world.key, season: nil, episode: nil, parent: nil))
            }
        }

        @Test func einAbschlussMitAlterGenerationStempeltNichtUndGleicheGenerationSchon() async throws {
            let world = try xtreamWorld()
            try await open {
                let stale = episodeClaim(world)
                TitleGroupingReleaseGate.setDebugWriteOverride(false)
                TitleGroupingReleaseGate.setDebugWriteOverride(true)
                try await world.progressRepository().markFinished(
                    streamID: "501", sourceID: world.source, kind: .series, title: stale)
                #expect(try fields(world, "501") == .none)
                try await world.progressRepository().markFinished(
                    streamID: "501", sourceID: world.source, kind: .series, title: episodeClaim(world))
                #expect(try fields(world, "501") == Fields(key: world.key, season: 2, episode: 3, parent: "P1"))
            }
        }

        @Test func derBevorzugteDownloadTraegtDieGenerationDesOnlineItemsNichtDieVonJetzt() async throws {
            let source = UUID()
            let download = DownloadSnapshot(
                id: UUID(), streamID: "11", sourceID: source, kind: .vod, displayTitle: "F", episodeSeriesTitle: nil,
                containerExtension: "mp4", normalizedStreamKey: nil, currentAttemptID: nil, retainedAttemptIDs: [],
                relativeFilePath: "f.mp4", byteCount: 1, expectedByteCount: 1, allowsCellular: false, cellularStalled: false,
                cellularSynthesized: false, status: .completed, failureReason: nil, createdAt: Date(), providerArtworkURL: nil)
            try await open {
                let online = PlayableItem(streamID: "11", title: "F", kind: .vod, sourceID: source, titleKey: "t:1")
                TitleGroupingReleaseGate.setDebugWriteOverride(false)
                TitleGroupingReleaseGate.setDebugWriteOverride(true)
                let now = TitleGroupingReleaseGate.generation
                #expect(online.titleKeyGeneration != now)
                let chosen = PlayableItem.preferredPlaybackItem(onlineItem: online, download: download)
                #expect(chosen.localDownloadID == download.id, "der fertige Download wird gewählt")
                #expect(chosen.titleKey == "t:1")
                #expect(chosen.titleKeyGeneration == online.titleKeyGeneration, "die Generation der Entstehung bleibt")
            }
        }
    }
}
#endif

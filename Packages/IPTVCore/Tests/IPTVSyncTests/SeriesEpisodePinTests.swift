import Testing
import Foundation
@testable import IPTVSync

/// B-908 P5d-1 (Plan §29.29.4, PN1 bis PN4): Das festgehaltene Knopfziel auf den (abgebildeten) Ständen.
@Suite struct SeriesEpisodePinTests {
    private typealias Resolver = SeriesEpisodeProgressResolver

    private let episodes: [Resolver.Episode] = [
        .init(streamID: "e1", seasonLabel: "Staffel 1", seasonNumber: 1, episodeLabel: "Folge 1", episodeNumber: 1),
        .init(streamID: "e2", seasonLabel: "Staffel 1", seasonNumber: 1, episodeLabel: "Folge 2", episodeNumber: 2),
        .init(streamID: "e3", seasonLabel: "Staffel 2", seasonNumber: 2, episodeLabel: "Folge 1", episodeNumber: 1),
        .init(streamID: "e4", seasonLabel: "Staffel 2", seasonNumber: 2, episodeLabel: "Folge 2", episodeNumber: 2)
    ]

    private func snapshot(
        _ stream: String, position: Double = 600, duration: Double = 1200, updated: TimeInterval = 100, finished: Bool = false
    ) -> WatchProgressSnapshot {
        WatchProgressSnapshot(
            streamID: stream, sourceID: UUID(), kind: .series, positionSeconds: position, durationSeconds: duration,
            updatedAt: Date(timeIntervalSince1970: 1_000_000 + updated), finished: finished,
            displayTitle: nil, episodeSeriesTitle: nil, containerExtension: nil
        )
    }

    @Test func pn1VorauswahlBleibtAufIhrerFolgeAuchBeiFertig() {
        // e1 fertig, e3 teilweise und jünger: ohne Pin zielt der Knopf auf e3.
        let snapshots = ["e1": snapshot("e1", position: 1200, finished: true), "e3": snapshot("e3", updated: 300)]
        #expect(Resolver.resolve(episodes: episodes, snapshots: snapshots, pin: nil).cta?.episode.streamID == "e3")

        let finished = Resolver.resolve(episodes: episodes, snapshots: snapshots, pin: .preferred(streamID: "e1"))
        #expect(finished.cta == .init(episode: episodes[0], action: .play, remainingSeconds: nil), "auch bei „fertig“: Abspielen")
        #expect(finished.initialSeasonLabel == "Staffel 1")
        #expect(finished.rows == Resolver.resolve(episodes: episodes, snapshots: snapshots).rows, "die Zeilen bleiben")

        let partial = Resolver.resolve(episodes: episodes, snapshots: snapshots, pin: .preferred(streamID: "e3"))
        #expect(partial.cta == .init(episode: episodes[2], action: .resume, remainingSeconds: 600))
        #expect(partial.initialSeasonLabel == "Staffel 2")

        let other = Resolver.resolve(episodes: episodes, snapshots: snapshots, pin: .preferred(streamID: "e4"))
        #expect(other.cta == .init(episode: episodes[3], action: .play, remainingSeconds: nil), "ohne Stand: von vorn")
        #expect(other.initialSeasonLabel == "Staffel 2")
    }

    @Test func pn2UebernahmeGehtBeiFertigZurNaechstenOffenenFolge() {
        let snapshots = [
            "e2": snapshot("e2", position: 1200, finished: true), "e3": snapshot("e3", position: 1200, finished: true)
        ]
        let finished = Resolver.resolve(episodes: episodes, snapshots: snapshots, pin: .carried(episodes[1]))
        #expect(finished.cta?.episode.streamID == "e4", "e2 fertig, e3 fertig: die nächste nicht beendete danach")
        #expect(finished.cta?.action == .play)
        #expect(finished.initialSeasonLabel == "Staffel 2")

        let open = Resolver.resolve(episodes: episodes, snapshots: ["e2": snapshot("e2")], pin: .carried(episodes[1]))
        #expect(open.cta == .init(episode: episodes[1], action: .resume, remainingSeconds: 600), "offen: die Folge selbst")
        #expect(Resolver.resolve(episodes: episodes, snapshots: [:], pin: .carried(episodes[1])).cta?.episode.streamID == "e2")
    }

    @Test func pn3OhnePinWieResolve() {
        let snapshots = ["e1": snapshot("e1", position: 1200, finished: true), "e2": snapshot("e2", updated: 200)]
        #expect(
            Resolver.resolve(episodes: episodes, snapshots: snapshots, pin: nil)
                == Resolver.resolve(episodes: episodes, snapshots: snapshots)
        )
        #expect(Resolver.resolve(episodes: [], snapshots: [:], pin: nil) == Resolver.resolve(episodes: [], snapshots: [:]))
    }

    @Test func pn4PinAufFehlenderFolgeIstWirkungslos() {
        let snapshots = ["e2": snapshot("e2")]
        let base = Resolver.resolve(episodes: episodes, snapshots: snapshots)
        let missing = Resolver.Episode(
            streamID: "zz", seasonLabel: "Staffel 9", seasonNumber: 9, episodeLabel: "Folge 9", episodeNumber: 9
        )
        #expect(Resolver.resolve(episodes: episodes, snapshots: snapshots, pin: .preferred(streamID: "zz")) == base)
        #expect(Resolver.resolve(episodes: episodes, snapshots: snapshots, pin: .carried(missing)) == base)
        #expect(base.cta?.episode.streamID == "e2", "Positivprobe: die Basis zielt auf den Teilstand")
    }

    @Test func pinArtenSindVerschiedenDieselbeFolgeBeiFertig() {
        // Gleiche Folge, gleicher Stand „fertig“: Vorauswahl bleibt (Abspielen), Übernahme geht weiter.
        let snapshots = ["e2": snapshot("e2", position: 1200, finished: true)]
        #expect(Resolver.resolve(episodes: episodes, snapshots: snapshots, pin: .preferred(streamID: "e2")).cta?.episode.streamID == "e2")
        #expect(Resolver.resolve(episodes: episodes, snapshots: snapshots, pin: .carried(episodes[1])).cta?.episode.streamID == "e3")
    }
}

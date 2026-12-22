import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P4e-2 (Plan §28.8 HE9, §28.17 A6): „Andere Fassung wählen“ aus der Fehleransicht der M3U-Serienseite.
@Suite(.serialized) @MainActor struct OtherVersionM3UHostedTests: M3UVersionWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    private func script() -> M3ULoadScript {
        let script = M3ULoadScript()
        for key in ["a", "b", "c"] { script.set(episodes(key, seasons: [1: 2, 2: 3]), for: dirRef(key)) }
        return script
    }

    private func open(keys: [String]) async throws -> M3UHosted {
        let reader = DirectoryDeckReader()
        provideDirectory(reader, keys: keys)
        let hosted = try hostM3U(reader: reader, script: script())
        hosted.probe.recordsOnly = true
        await settle { shownM3U(hosted) == menuID("a") && page(hosted)?.phase == .loaded }
        return hosted
    }

    private func fail(_ hosted: M3UHosted, started: String, failed: EpisodeNumbering?) throws {
        let play = try #require(hosted.probe.playEpisode)
        play(started, .automatic)
        let offer = try #require(hosted.probe.otherVersion.offer?())
        offer.choose(.init(episode: failed))
        let id = try #require(hosted.probe.otherVersion.closedByPress)
        let dismiss = try #require(hosted.probe.otherVersion.dismissed)
        dismiss()
        let disappeared = try #require(hosted.probe.otherVersion.disappeared)
        disappeared(id)
    }

    @Test func he9M3UWechseltDirektAufDieGescheiterteFolge() async throws {
        try await withDebugGate(true) {
            let hosted = try await open(keys: ["a", "b"])
            try fail(hosted, started: "a-1-1", failed: EpisodeNumbering(season: 2, episode: 2))
            await settle { shownKey(hosted) == "b" && page(hosted)?.phase == .loaded }
            #expect(shownKey(hosted) == "b")
            #expect(page(hosted)?.buttonEpisode == "b-2-2", "Zielfolge der gescheiterten Folge")
            #expect(hosted.probe.opened.count == 1, "kein Start")
            await hosted.close()
        }
    }

    @Test func dialogUndWahl() async throws {
        try await withDebugGate(true) {
            let hosted = try await open(keys: ["a", "b", "c"])
            try fail(hosted, started: "a-1-1", failed: EpisodeNumbering(season: 1, episode: 2))
            await settle { hosted.probe.otherVersion.dialogs.last?.entries != nil }
            #expect(hosted.probe.otherVersion.dialogs.last?.entries?.map(\.id) == [menuID("b"), menuID("c")])
            let frame = try #require(hosted.probe.otherVersion.dialogs.last)
            frame.choose(menuID("c"))
            await settle { shownKey(hosted) == "c" && page(hosted)?.phase == .loaded }
            #expect(page(hosted)?.buttonEpisode == "c-1-2")
            await hosted.close()
        }
    }
}
#endif

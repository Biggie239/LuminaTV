import Testing
import SwiftData
import Foundation
import IPTVModels
@testable import IPTVSync

@Suite struct DataModelRoundtripTests {

    /// In-Memory-Context über eine explizite Typliste (kein CloudKit im Test).
    private func inMemoryContext(_ types: any PersistentModel.Type...) throws -> ModelContext {
        let schema = Schema(types)
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return ModelContext(try ModelContainer(for: schema, configurations: config))
    }

    @Test func sourceRoundtrip() throws {
        let ctx = try inMemoryContext(Source.self)
        let ref = UUID()
        ctx.insert(Source(kind: .xtream, displayName: "Mein Anbieter", credentialRef: ref))
        try ctx.save()

        let fetched = try ctx.fetch(FetchDescriptor<Source>())
        #expect(fetched.count == 1)
        #expect(fetched.first?.kind == .xtream)
        #expect(fetched.first?.displayName == "Mein Anbieter")
        #expect(fetched.first?.credentialRef == ref)
    }

    @Test func favoriteRoundtrip() throws {
        let ctx = try inMemoryContext(FavoriteChannel.self)
        let sourceID = UUID()
        ctx.insert(FavoriteChannel(channelStreamID: "123", sourceID: sourceID, sortIndex: 2))
        try ctx.save()
        let f = try ctx.fetch(FetchDescriptor<FavoriteChannel>()).first
        #expect(f?.channelStreamID == "123")
        #expect(f?.sourceID == sourceID)
        #expect(f?.sortIndex == 2)
    }

    @Test func watchProgressRoundtrip() throws {
        let ctx = try inMemoryContext(WatchProgress.self)
        ctx.insert(WatchProgress(streamID: "vod-9", positionSeconds: 120, durationSeconds: 3600))
        try ctx.save()
        let w = try ctx.fetch(FetchDescriptor<WatchProgress>()).first
        #expect(w?.streamID == "vod-9")
        #expect(w?.positionSeconds == 120)
        #expect(w?.durationSeconds == 3600)
        // Additiv (B-213): ohne explizite Angabe bleiben alle Snapshot-Felder nil.
        #expect(w?.displayTitle == nil)
        #expect(w?.episodeSeriesTitle == nil)
        #expect(w?.containerExtension == nil)
    }

    @Test func watchProgressEpisodeSnapshotRoundtrip() throws {
        // B-213: Titel-/Artwork-/Extension-Snapshot für Episoden-Fortschritt (kein Cache-Eintrag
        // für Episoden, siehe `WatchProgress.displayTitle`-Doku) — muss roundtripfähig sein.
        let ctx = try inMemoryContext(WatchProgress.self)
        ctx.insert(WatchProgress(
            streamID: "70001", kind: .series, positionSeconds: 300, durationSeconds: 1200,
            displayTitle: "Northern Lights — Ankunft", episodeSeriesTitle: "Northern Lights",
            containerExtension: "mkv"
        ))
        try ctx.save()
        let w = try ctx.fetch(FetchDescriptor<WatchProgress>()).first
        #expect(w?.displayTitle == "Northern Lights — Ankunft")
        #expect(w?.episodeSeriesTitle == "Northern Lights")
        #expect(w?.containerExtension == "mkv")
    }

    @Test func channelOverrideRoundtrip() throws {
        let ctx = try inMemoryContext(ChannelOverride.self)
        ctx.insert(ChannelOverride(channelStreamID: "42", customName: "Mein Name", isHidden: true, sortIndex: 5))
        try ctx.save()
        let o = try ctx.fetch(FetchDescriptor<ChannelOverride>()).first
        #expect(o?.customName == "Mein Name")
        #expect(o?.isHidden == true)
        #expect(o?.sortIndex == 5)
    }
}

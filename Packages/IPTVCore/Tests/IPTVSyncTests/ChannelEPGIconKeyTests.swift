import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// **Der Logo-Schlüssel je Senderform und die Leser-Fabrik** (B-904 PR 3): Snapshot, Cache-Modell
/// und Player-Item bilden denselben Schlüssel wie der Programm-Lookup — und nur für Live-Sender
/// mit Quelle.
@Suite struct ChannelEPGIconKeyTests {
    private let source = UUID()

    private func snapshot(
        kind: ChannelKind = .live, sourceID: UUID? = nil, tvgID: String? = "feed-1",
        name: String = "DE: Sport One HD", epgName: String? = "Sport One", shift: Int? = nil,
        streamID: String = "1"
    ) -> CachedChannelSnapshot {
        CachedChannelSnapshot(
            streamID: streamID, name: name, tvgID: tvgID, kind: kind, sourceID: sourceID ?? source,
            epgName: epgName, epgShiftSeconds: shift
        )
    }

    private func expectedKey(
        tvgID: String? = "feed-1", name: String = "DE: Sport One HD", epgName: String? = "Sport One"
    ) throws -> EPGIconKey {
        let lookup = try #require(LiveProgrammeLayout.channelLookup(
            tvgID: tvgID, name: name, epgName: epgName, shiftSeconds: nil
        ))
        return lookup.iconKey(sourceID: source)
    }

    @Test func aLiveChannelWithSourceGetsTheLookupKey() throws {
        let key = try expectedKey()
        #expect(snapshot().epgIconKey == key)
    }

    @Test func moviesAndSeriesNeverGetAKey() {
        #expect(snapshot(kind: .vod).epgIconKey == nil)
        #expect(snapshot(kind: .series).epgIconKey == nil)
        let item = PlayableItem(channelSnapshot: snapshot(kind: .vod), title: "Film")
        #expect(item.epgIconKey == nil)
    }

    @Test func aChannelWithoutSourceNeverGetsAKey() {
        let snapshot = CachedChannelSnapshot(
            streamID: "1", name: "Sport One", tvgID: "feed-1", kind: .live, sourceID: nil
        )
        #expect(snapshot.epgIconKey == nil)
        #expect(CachedChannel(streamID: "1", name: "Sport One", tvgID: "feed-1", kind: .live, sourceID: nil)
            .epgIconKey == nil)
        #expect(PlayableItem(channelSnapshot: snapshot, title: "Sport One").epgIconKey == nil)
    }

    @Test func allThreeFormsYieldTheSameKey() throws {
        let snap = snapshot()
        let model = CachedChannel(
            streamID: "1", name: "DE: Sport One HD", tvgID: "feed-1", kind: .live, sourceID: source,
            epgName: "Sport One"
        )
        let item = PlayableItem(channelSnapshot: snap, title: snap.name)
        let key = try expectedKey()
        #expect(snap.epgIconKey == key)
        #expect(model.epgIconKey == key)
        #expect(item.epgIconKey == key)
    }

    @Test func theTimeShiftDoesNotChangeTheKey() {
        #expect(snapshot(shift: 7200).epgIconKey == snapshot(shift: nil).epgIconKey)
        #expect(snapshot(shift: 7200).epgIconKey != nil)
    }

    @Test func preferringTakesTheZapChannelEvenWhenItsKeyIsNil() throws {
        let item = PlayableItem(channelSnapshot: snapshot(), title: "DE: Sport One HD")
        let other = snapshot(tvgID: "feed-2", name: "Doku Plus", epgName: nil, streamID: "2")
        let movie = snapshot(kind: .vod, streamID: "3")
        #expect(item.epgIconKey(preferring: other) == other.epgIconKey)
        #expect(item.epgIconKey(preferring: other) != item.epgIconKey)
        // Der Zapp-Sender hat keinen Schlüssel: Das Logo des Start-Senders darf nicht durchrutschen.
        #expect(item.epgIconKey != nil)
        #expect(item.epgIconKey(preferring: movie) == nil)
        // Ohne Zapp-Sender gilt der Schlüssel des Items.
        #expect(item.epgIconKey(preferring: nil) == item.epgIconKey)
    }

    // MARK: Leser-Fabrik

    @MainActor
    @Test func theFactoryReadsAStoredIcon() async throws {
        let fx = try EPGIconFixture()
        try await fx.importFeeds([EPGIconFixture.feed(
            channels: [EPGIconChannel(id: "feed-1", names: ["Sport One"], icon: "https://l.example/sport.png")],
            programmesOn: ["feed-1"]
        )])
        let lookup = try #require(LiveProgrammeLayout.channelLookup(tvgID: "feed-1", name: "x", shiftSeconds: nil))
        let key = lookup.iconKey(sourceID: fx.sourceID)
        let reader = EPGIconBatchReader.reading(from: fx.container)
        let answer = await reader.answer(for: key)
        #expect(answer.outcome == .address("https://l.example/sport.png"))
    }

    @MainActor
    @Test func theFactoryAnswersNoneNotNoAnswerForAnEmptyStore() async throws {
        let fx = try EPGIconFixture()
        let lookup = try #require(LiveProgrammeLayout.channelLookup(tvgID: "feed-1", name: "x", shiftSeconds: nil))
        let reader = EPGIconBatchReader.reading(from: fx.container)
        let answer = await reader.answer(for: lookup.iconKey(sourceID: fx.sourceID))
        #expect(answer.outcome == .none)
    }
}

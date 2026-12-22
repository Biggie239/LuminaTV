import Foundation
import SwiftData
import Testing
import IPTVEPG
import IPTVModels
import IPTVSync
@testable import IPTVPlayerSession

/// **Rückweg Freigabeschalter** (B-905 PR 5d, Plan §22, §23.11): Bei geschlossenem Schalter liest der Player-Cache
/// wie auf `release/2.0`. **Diese Suite nutzt nur API, die es auch auf der Basis gibt**
/// (`PlayerNowNextCache(container:sourceID:)`, `loadIfNeeded`, `entry(for:)`); ihre Erwartungen wurden einmal auf
/// `origin/release/2.0` @ `e8e89519e` gemessen und gelten unverändert auf dem Zweig (Messprotokoll im PR).
@MainActor
@Suite("PlayerNowNextCache – Schalter zu")
struct PlayerNowNextCacheClosedGateTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func lookup(_ id: String) throws -> LiveProgrammeLayout.ChannelLookup {
        try #require(LiveProgrammeLayout.channelLookup(tvgID: id, name: id, shiftSeconds: nil))
    }

    private struct Row {
        let channel: String
        let title: String
        var desc: String?
        let from: TimeInterval
        let to: TimeInterval
    }

    private func seeded(_ rows: [Row], sourceID: UUID) throws -> ModelContainer {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        for row in rows {
            context.insert(CachedProgramme(
                channelTvgID: row.channel, title: row.title, desc: row.desc,
                start: start.addingTimeInterval(row.from), stop: start.addingTimeInterval(row.to), sourceID: sourceID
            ))
        }
        try context.save()
        return container
    }

    @Test func aRunningProgrammeAndTheNextOneAreCachedWithTheirDescriptions() async throws {
        let sourceID = UUID()
        let container = try seeded([
            Row(channel: "a.de", title: "Jetzt", desc: " Text jetzt ", from: 0, to: 1800),
            Row(channel: "a.de", title: "Danach", desc: "Text danach", from: 1800, to: 3600)
        ], sourceID: sourceID)
        let cache = PlayerNowNextCache(container: container, sourceID: sourceID)
        let channel = try lookup("a.de")
        #expect(cache.entry(for: channel) == nil)
        await cache.loadIfNeeded(channel, at: start.addingTimeInterval(60))
        #expect(cache.entry(for: channel)?.now?.title == "Jetzt")
        #expect(cache.entry(for: channel)?.now?.desc == "Text jetzt")
        #expect(cache.entry(for: channel)?.next?.title == "Danach")
        #expect(cache.entry(for: channel)?.next?.desc == "Text danach")
    }

    @Test func aCacheHitIsServedWithoutReadingAgainUntilTheProgrammeEnds() async throws {
        let sourceID = UUID()
        let container = try seeded([Row(channel: "a.de", title: "Jetzt", from: 0, to: 1800)], sourceID: sourceID)
        let cache = PlayerNowNextCache(container: container, sourceID: sourceID)
        let channel = try lookup("a.de")
        await cache.loadIfNeeded(channel, at: start.addingTimeInterval(60))
        // Danach kommt eine neue Sendung in die Datenbank; solange der Eintrag nicht abgelaufen ist, liest niemand neu.
        let context = ModelContext(container)
        context.insert(CachedProgramme(
            channelTvgID: "a.de", title: "Später", start: start.addingTimeInterval(1800),
            stop: start.addingTimeInterval(3600), sourceID: sourceID
        ))
        try context.save()
        await cache.loadIfNeeded(channel, at: start.addingTimeInterval(120))
        #expect(cache.entry(for: channel)?.next == nil)
        await cache.loadIfNeeded(channel, at: start.addingTimeInterval(1900))
        #expect(cache.entry(for: channel)?.now?.title == "Später")
    }

    @Test func aChannelWithoutProgrammeIsCachedAsEmptyForAMinute() async throws {
        let sourceID = UUID()
        let container = try seeded([], sourceID: sourceID)
        let cache = PlayerNowNextCache(container: container, sourceID: sourceID)
        let channel = try lookup("a.de")
        await cache.loadIfNeeded(channel, at: start)
        #expect(cache.entry(for: channel) == NowNext(now: nil, next: nil))
        let context = ModelContext(container)
        context.insert(CachedProgramme(
            channelTvgID: "a.de", title: "Neu", start: start.addingTimeInterval(-60),
            stop: start.addingTimeInterval(3600), sourceID: sourceID
        ))
        try context.save()
        await cache.loadIfNeeded(channel, at: start.addingTimeInterval(30))
        #expect(cache.entry(for: channel)?.now == nil, "binnen der Minute wird nicht neu gelesen")
        await cache.loadIfNeeded(channel, at: start.addingTimeInterval(61))
        #expect(cache.entry(for: channel)?.now?.title == "Neu")
    }

    @Test func eachChannelHasItsOwnEntryAndOtherSourcesStayInvisible() async throws {
        let sourceID = UUID()
        let container = try seeded([
            Row(channel: "a.de", title: "Eins", from: 0, to: 1800), Row(channel: "b.de", title: "Zwei", from: 0, to: 1800)
        ], sourceID: sourceID)
        let other = PlayerNowNextCache(container: container, sourceID: UUID())
        let cache = PlayerNowNextCache(container: container, sourceID: sourceID)
        let (first, second) = try (lookup("a.de"), lookup("b.de"))
        await cache.loadIfNeeded(first, at: start.addingTimeInterval(60))
        await cache.loadIfNeeded(second, at: start.addingTimeInterval(60))
        await other.loadIfNeeded(first, at: start.addingTimeInterval(60))
        #expect(cache.entry(for: first)?.now?.title == "Eins")
        #expect(cache.entry(for: second)?.now?.title == "Zwei")
        #expect(other.entry(for: first)?.now == nil)
    }
}

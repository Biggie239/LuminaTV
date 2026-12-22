import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// **B11 — Logo-Antworten über die Lesereihenfolge** (B-905 PR 3, Plan §12): `channelIcons` liest über
/// die Lesefassung, die erste Quelle mit Logo gewinnt, und der Sammelleser bindet positive und
/// bestätigte negative Treffer an diese Fassung. „Lesung gescheitert" bleibt von „kein Logo" getrennt.
@MainActor
@Suite struct EPGIconReadOrderTests {
    typealias Show = ReadOrderShow

    private static func iconFeed(_ id: String, icon: String?) -> String {
        EPGReadOrderFixture.feed(channels: [EPGIconChannel(id: id, names: ["Sender \(id)"], icon: icon)])
    }

    private func reader(_ fx: EPGReadOrderFixture) async -> EPGIconBatchReader {
        let store = await fx.store(gateOpen: true)
        return EPGIconBatchReader(window: .zero, pause: { _ in }, read: { keys in
            try await store.channelIcons(keys: keys)
        })
    }

    private func key(_ fx: EPGReadOrderFixture, _ id: String) throws -> EPGIconKey {
        try fx.lookup(id).iconKey(sourceID: fx.playlist)
    }

    /// Externer Fehltreffer → nach dem ersten Abruf der externen Quelle ihr Logo, unter einer neuen
    /// Fassung. Der gemerkte Fehltreffer gehört zur alten Fassung und ist damit erkennbar überholt.
    @Test func anExternalMissTurnsIntoAnIconAfterTheFirstFetch() async throws {
        let fx = try EPGReadOrderFixture()
        try await fx.swap(fx.playlist, feed: Self.iconFeed("a", icon: nil))
        let external = try await fx.addSource(sortIndex: 0)
        let reader = await reader(fx)
        let key = try key(fx, "a")

        let miss = await reader.answer(for: key)
        #expect(miss.outcome == .none)
        #expect(miss.version != nil)

        try await fx.swap(external, feed: Self.iconFeed("a", icon: "https://logo.example/extern.png"))
        let hit = await reader.answer(for: key)
        #expect(hit.outcome == .address("https://logo.example/extern.png"))
        #expect(hit.version != miss.version, "der Fehltreffer ist an die alte Fassung gebunden")
        #expect(hit.generation == miss.generation, "der eigene Bestand hat sich nicht bewegt")
    }

    /// Vorhandenes Logo → Quelle abgeschaltet: Die Antwort ist „kein Logo" unter einer neuen Fassung.
    @Test func anIconDisappearsWhenItsSourceIsSwitchedOff() async throws {
        let fx = try EPGReadOrderFixture()
        let external = try await fx.addSource(sortIndex: 0)
        try await fx.swap(external, feed: Self.iconFeed("a", icon: "https://logo.example/extern.png"))
        let reader = await reader(fx)
        let key = try key(fx, "a")

        let before = await reader.answer(for: key)
        #expect(before.outcome == .address("https://logo.example/extern.png"))
        try await fx.setEnabled(external, false)
        let after = await reader.answer(for: key)
        #expect(after.outcome == .none)
        #expect(after.version != before.version)
    }

    /// Vorhandenes Logo → Quellen umsortiert: Eine andere Quelle gewinnt, unter einer neuen Fassung.
    @Test func reorderingLetsAnotherSourceWin() async throws {
        let fx = try EPGReadOrderFixture()
        let first = try await fx.addSource(sortIndex: 0)
        let second = try await fx.addSource(sortIndex: 1)
        try await fx.swap(first, feed: Self.iconFeed("a", icon: "https://logo.example/erste.png"))
        try await fx.swap(second, feed: Self.iconFeed("a", icon: "https://logo.example/zweite.png"))
        let reader = await reader(fx)
        let key = try key(fx, "a")

        let before = await reader.answer(for: key)
        #expect(before.outcome == .address("https://logo.example/erste.png"))
        try await fx.reorder([second, first])
        let after = await reader.answer(for: key)
        #expect(after.outcome == .address("https://logo.example/zweite.png"))
        #expect(after.version != before.version)
    }

    /// Eine gescheiterte Lesung wird nie als „kein Logo" gemerkt: Sie ist `.noAnswer` ohne Fassung.
    /// Dasselbe gilt für eine Lesung, die die Quelle des Schlüssels nicht enthält (unvollständig).
    @Test func aFailedReadIsNeverAnsweredAsNoIcon() async throws {
        let failing = EPGIconBatchReader(window: .zero, pause: { _ in }, read: { _ in
            throw EPGIconTestError.injected
        })
        let incomplete = EPGIconBatchReader(window: .zero, pause: { _ in }, read: { _ in
            EPGIconRead(addresses: [:], generations: [:], queryCount: 0, versions: [:])
        })
        let fx = try EPGReadOrderFixture()
        let key = try key(fx, "a")

        for reader in [failing, incomplete] {
            let answer = await reader.answer(for: key)
            #expect(answer.outcome == .noAnswer)
            #expect(answer.version == nil)
        }
    }

    /// Das Logo des eigenen Bestands geht vor; ohne eigenes Logo gewinnt die erste Quelle mit Logo —
    /// eine Quelle ohne Logo dazwischen wird übersprungen.
    @Test func theFirstStoreWithAnIconWins() async throws {
        let fx = try EPGReadOrderFixture()
        try await fx.swap(fx.playlist, feed: EPGReadOrderFixture.feed(channels: [
            EPGIconChannel(id: "a", names: ["Sender a"], icon: "https://logo.example/eigen.png"),
            EPGIconChannel(id: "b", names: ["Sender b"], icon: nil)
        ]))
        let noIcon = try await fx.addSource(sortIndex: 0)
        let withIcon = try await fx.addSource(sortIndex: 1)
        try await fx.swap(noIcon, feed: Self.iconFeed("b", icon: nil))
        let both = EPGReadOrderFixture.feed(channels: [
            EPGIconChannel(id: "a", names: ["Sender a"], icon: "https://logo.example/extern-a.png"),
            EPGIconChannel(id: "b", names: ["Sender b"], icon: "https://logo.example/extern-b.png")
        ])
        try await fx.swap(withIcon, feed: both)
        let store = await fx.store(gateOpen: true)
        let keys = try [key(fx, "a"), key(fx, "b")]

        let read = try await store.channelIcons(keys: keys)
        #expect(read.addresses[keys[0]] == "https://logo.example/eigen.png")
        #expect(read.addresses[keys[1]] == "https://logo.example/extern-b.png")
        #expect(read.versions[fx.playlist]?.stores.map(\.storeID) == [fx.playlist, noIcon, withIcon])
        #expect(read.generations[fx.playlist] == .some(try fx.marker(of: fx.playlist)))
    }
}

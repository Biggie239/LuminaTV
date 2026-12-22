import CoreGraphics
import Foundation
import Testing
@testable import IPTVDesignSystem

@MainActor
@Suite("PosterStageSizing — Breiten mit Netzdeckel (B-882 PR 2)")
struct PosterStageSizingTests {
    private typealias Source = PosterStageSizing.Source<String>

    private static func url(_ index: Int) -> URL {
        URL(string: "https://img.example/\(index).jpg")!
    }

    /// Zählt die Anfragen getrennt nach Netz und Nicht-Netz.
    @MainActor private final class Spy {
        var offline: [URL] = []
        var network: [URL] = []
        let sizes: [URL: CGSize]
        let offlineKnown: Set<URL>

        init(sizes: [URL: CGSize], offlineKnown: Set<URL> = []) {
            self.sizes = sizes
            self.offlineKnown = offlineKnown
        }

        func lookup(_ url: URL, _ allowNetwork: Bool) -> CGSize? {
            if allowNetwork {
                network.append(url)
                return sizes[url]
            }
            offline.append(url)
            return offlineKnown.contains(url) ? sizes[url] : nil
        }
    }

    @Test func offlinePassNeverTouchesTheNetwork() async {
        let spy = Spy(
            sizes: [Self.url(1): CGSize(width: 500, height: 750)], offlineKnown: [Self.url(1)]
        )
        let sources = (1...3).map { Source(id: "t\($0)", url: Self.url($0)) }
        let widths = await PosterStageSizing.widths(
            for: sources, allowNetwork: false, lookup: spy.lookup
        )
        #expect(widths == ["t1": 500])
        #expect(spy.network.isEmpty)
        #expect(spy.offline.count == 3)
    }

    @Test func networkChecksAreCappedAtTheBudget() async {
        let sizes = Dictionary(uniqueKeysWithValues: (1...30).map {
            (Self.url($0), CGSize(width: 600, height: 900))
        })
        let spy = Spy(sizes: sizes)
        let sources = (1...30).map { Source(id: "t\($0)", url: Self.url($0)) }
        let widths = await PosterStageSizing.widths(
            for: sources, allowNetwork: true, lookup: spy.lookup
        )
        #expect(spy.network.count == PosterStageSizing.networkBudgetPerBuild)
        #expect(spy.network.count == 24)
        #expect(widths.count == 24)
        // Alle 30 Adressen wurden vorher ohne Netz gefragt.
        #expect(spy.offline.count == 30)
    }

    @Test func failedNetworkCheckStillCostsBudget() async {
        let spy = Spy(sizes: [:])
        let sources = (1...5).map { Source(id: "t\($0)", url: Self.url($0)) }
        let widths = await PosterStageSizing.widths(
            for: sources, allowNetwork: true, networkBudget: 2, lookup: spy.lookup
        )
        #expect(widths.isEmpty)
        #expect(spy.network.count == 2)
    }

    @Test func knownOfflineAddressesDoNotSpendBudget() async {
        let urls = (1...4).map { Self.url($0) }
        let spy = Spy(
            sizes: Dictionary(uniqueKeysWithValues: urls.map { ($0, CGSize(width: 400, height: 600)) }),
            offlineKnown: Set(urls)
        )
        let sources = (1...4).map { Source(id: "t\($0)", url: Self.url($0)) }
        let widths = await PosterStageSizing.widths(
            for: sources, allowNetwork: true, networkBudget: 1, lookup: spy.lookup
        )
        #expect(widths.count == 4)
        #expect(spy.network.isEmpty)
    }

    @Test func duplicateAddressIsAskedOnlyOnce() async {
        let shared = Self.url(1)
        let spy = Spy(sizes: [shared: CGSize(width: 480, height: 720)])
        let sources = [Source(id: "a", url: shared), Source(id: "b", url: shared)]
        let widths = await PosterStageSizing.widths(
            for: sources, allowNetwork: true, lookup: spy.lookup
        )
        #expect(widths == ["a": 480, "b": 480])
        #expect(spy.network.count == 1)
        #expect(spy.offline.count == 1)
    }

    @Test func negativeBudgetBehavesLikeZero() async {
        let spy = Spy(sizes: [Self.url(1): CGSize(width: 500, height: 750)])
        let widths = await PosterStageSizing.widths(
            for: [Source(id: "a", url: Self.url(1))], allowNetwork: true, networkBudget: -3,
            lookup: spy.lookup
        )
        #expect(widths.isEmpty)
        #expect(spy.network.isEmpty)
    }
}

@Suite("PosterStageDecision.extendStage — Durchgang 2 (B-882 PR 2)")
struct PosterStageExtendTests {
    private typealias Selection = PosterStageDecision.StageSelection<String>

    @Test func relaxedStageStaysAsItIs() {
        let result = PosterStageDecision.extendStage(
            current: ["a", "b"], wasRelaxed: true,
            refreshed: Selection(ids: ["c", "d"], isRelaxed: false), limit: 6, seed: 1
        )
        #expect(result == ["a", "b"])
    }

    @Test func neverRemovesShownTitles() {
        let result = PosterStageDecision.extendStage(
            current: ["a", "b"], wasRelaxed: false,
            refreshed: Selection(ids: ["c", "d", "e"], isRelaxed: false), limit: 6, seed: 7
        )
        #expect(Array(result.prefix(2)) == ["a", "b"])
        #expect(Set(result) == ["a", "b", "c", "d", "e"])
        #expect(result.count == 5)
    }

    @Test func fillsOnlyUpToTheLimit() {
        let result = PosterStageDecision.extendStage(
            current: ["a", "b", "c", "d"], wasRelaxed: false,
            refreshed: Selection(ids: ["e", "f", "g", "h"], isRelaxed: false), limit: 6, seed: 3
        )
        #expect(result.count == 6)
        #expect(Array(result.prefix(4)) == ["a", "b", "c", "d"])
        #expect(Set(result).count == 6)
    }

    @Test func fullStageIsUntouchedAndNoDuplicates() {
        let full = ["a", "b", "c", "d", "e", "f"]
        #expect(PosterStageDecision.extendStage(
            current: full, wasRelaxed: false,
            refreshed: Selection(ids: ["a", "g"], isRelaxed: false), limit: 6, seed: 1
        ) == full)
        let dedup = PosterStageDecision.extendStage(
            current: ["a"], wasRelaxed: false,
            refreshed: Selection(ids: ["a", "b"], isRelaxed: false), limit: 6, seed: 1
        )
        #expect(dedup == ["a", "b"])
    }

    @Test func relaxedRefreshChangesNothing() {
        #expect(PosterStageDecision.extendStage(
            current: ["a"], wasRelaxed: false,
            refreshed: Selection(ids: ["b"], isRelaxed: true), limit: 6, seed: 1
        ) == ["a"])
    }

    @Test func isDeterministicForTheSameSeed() {
        let refreshed = Selection(ids: (1...10).map { "n\($0)" }, isRelaxed: false)
        let first = PosterStageDecision.extendStage(
            current: ["a"], wasRelaxed: false, refreshed: refreshed, limit: 6, seed: 42
        )
        let second = PosterStageDecision.extendStage(
            current: ["a"], wasRelaxed: false, refreshed: refreshed, limit: 6, seed: 42
        )
        #expect(first == second)
    }
}

import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-876 PR 7a (PR #680): Ein Sperr-Urteil fällt nur innerhalb der Klammer, die
/// auch die Zeilen liest, und stammt aus der Generation, die diese Klammer übergibt. Jeder
/// gesperrte Leseweg wird gegen **gemischte Generationen** geprüft.
///
/// **Die Naht:** Im Store liegen zwei Generationen. Der echte Marker steht auf A; die Naht
/// (`ChannelFetch.GenerationReader`) liefert B. Liest ein Leseweg das Urteil heimlich selbst nach
/// (mit dem echten Marker A), wendet er die Erkennung von A auf Zeilen aus B an — und das Ergebnis
/// weicht vom reinen B-Ergebnis ab.
///
/// **Das Szenario („Favorit wandert in eine neu erkannte Kategorie"):**
/// - Generation A: „Privat" ist unauffällig; `m1` steht in „Kino", `x1` ebenfalls.
/// - Generation B: „Privat" ist als Erwachsenen-Kategorie erkannt; `m1` steht jetzt dort, `x1` blieb.
@MainActor
struct GenerationLockReadTests {
    private let source = UUID()
    private let generationA = UUID()
    private let generationB = UUID()
    private let container: ModelContainer

    init() throws {
        container = try ModelContainerFactory.makeInMemoryContainer()
        let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generationA, for: kind) }
        container.mainContext.insert(meta)
    }

    /// Die Naht: immer B, egal was der Marker sagt.
    private var readsB: ChannelFetch.GenerationReader {
        let generation = generationB
        return { _, _ in generation }
    }

    private let locked = ContentLockSnapshot.enforced(ContentLockList()!)

    private func seed(kind: ChannelKind = .vod) throws {
        let context = container.mainContext
        for (generation, adult, movedGroup) in [(generationA, 0, "Kino"), (generationB, 10, "Privat")] {
            context.insert(CachedChannelGroup(
                sourceID: source, kind: kind, groupTitle: "Kino", channelCount: 10,
                generation: generation, adultChannelCount: 0
            ))
            context.insert(CachedChannelGroup(
                sourceID: source, kind: kind, groupTitle: "Privat", channelCount: 10,
                generation: generation, adultChannelCount: adult
            ))
            context.insert(CachedChannel(
                streamID: "m1", name: "Treffer m1", groupTitle: movedGroup, kind: kind,
                sourceID: source, generation: generation
            ))
            context.insert(CachedChannel(
                streamID: "x1", name: "Treffer x1", groupTitle: "Kino", kind: kind,
                sourceID: source, generation: generation
            ))
        }
        try context.save()
    }

    // MARK: - Suche

    private func search(
        reader: ChannelFetch.GenerationReader?, locks: ContentLockSnapshot? = nil,
        excludesAdult: Bool = false, m3u: Bool = false
    ) async throws -> SearchResults {
        try await CatalogSearcher.make(modelContainer: container).search(
            query: "treffer", visibleSourceIDs: [source], m3uSourceIDs: m3u ? [source] : [],
            excludesAdultGroups: excludesAdult, rawScanCap: 20_000, locks: locks ?? locked,
            generationReader: reader
        )
    }

    @Test func searchJudgesTheRowsOfTheGenerationItReads() async throws {
        try seed()
        #expect(try await search(reader: readsB).movies.map(\.streamID) == ["x1"])
        // Gegenprobe ohne Naht: Der echte Marker A kennt „Privat" nicht als erkannt — beide Zeilen.
        #expect(try await search(reader: nil).movies.map(\.streamID).sorted() == ["m1", "x1"])
    }

    @Test func searchFavoriteThatMovedIntoARecognizedCategoryIsOmitted() async throws {
        try seed()
        container.mainContext.insert(FavoriteChannel(channelStreamID: "m1", sourceID: source, kind: .vod))
        try container.mainContext.save()
        let result = try await search(reader: readsB)
        #expect(result.movies.map(\.streamID) == ["x1"])
        #expect(result.favoriteChannelIDs.isEmpty)
    }

    @Test func searchSwitchOfB838AlsoJudgesInTheBracket() async throws {
        try seed()
        // Offene Sitzung, nur der B-838-Schalter: dieselbe Klammer-Regel.
        #expect(try await search(reader: readsB, locks: .unlocked, excludesAdult: true).movies.map(\.streamID) == ["x1"])
        #expect(try await search(reader: nil, locks: .unlocked, excludesAdult: true).movies.map(\.streamID).sorted()
            == ["m1", "x1"])
    }

    @Test func searchDirectoryJudgesTheRowsOfTheGenerationItReads() async throws {
        let context = container.mainContext
        for (generation, adult, movedGroup) in [(generationA, 0, "Kino"), (generationB, 10, "Privat")] {
            context.insert(CachedChannelGroup(
                sourceID: source, kind: .series, groupTitle: "Kino", channelCount: 10, generation: generation
            ))
            context.insert(CachedChannelGroup(
                sourceID: source, kind: .series, groupTitle: "Privat", channelCount: 10,
                generation: generation, adultChannelCount: adult
            ))
            context.insert(CachedSeries(
                sourceID: source, groupTitle: movedGroup, seriesKey: "s1", displayTitle: "Treffer s1",
                generation: generation
            ))
            context.insert(CachedSeries(
                sourceID: source, groupTitle: "Kino", seriesKey: "s2", displayTitle: "Treffer s2",
                generation: generation
            ))
        }
        try context.save()
        #expect(try await search(reader: readsB, m3u: true).m3uSeries.map(\.seriesKey) == ["s2"])
        #expect(try await search(reader: nil, m3u: true).m3uSeries.map(\.seriesKey).sorted() == ["s1", "s2"])
    }

    @Test func searchWithoutLockAndWithoutSwitchReadsNoGroupRows() async throws {
        try seed()
        // Ohne greifende Sperre und ohne Schalter bleibt alles sichtbar, auch die „erkannte" Kategorie.
        #expect(try await search(reader: readsB, locks: .off).movies.map(\.streamID).sorted() == ["m1", "x1"])
        #expect(try await search(reader: readsB, locks: .unlocked).movies.map(\.streamID).sorted() == ["m1", "x1"])
    }

    // MARK: - Favoriten einer Quelle

    @Test func lockedFavoritesJudgeInTheBracketOfTheirRows() async throws {
        try seed()
        for id in ["m1", "x1"] {
            container.mainContext.insert(FavoriteChannel(channelStreamID: id, sourceID: source, kind: .vod))
        }
        try container.mainContext.save()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let inB = try await cache.lockedFavoriteChannels(
            sourceID: source, kinds: [.vod], locks: locked, generationReader: readsB
        )
        #expect(inB.map(\.streamID) == ["x1"])
        let inA = try await cache.lockedFavoriteChannels(sourceID: source, kinds: [.vod], locks: locked)
        #expect(inA.map(\.streamID).sorted() == ["m1", "x1"])
    }

    @Test func lockedFavoritesFollowTheSnapshot() async throws {
        try seed()
        container.mainContext.insert(FavoriteChannel(channelStreamID: "x1", sourceID: source, kind: .vod))
        try container.mainContext.save()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        #expect(try await cache.lockedFavoriteChannels(sourceID: source, kinds: [.vod], locks: .off).map(\.streamID) == ["x1"])
        #expect(try await cache.lockedFavoriteChannels(sourceID: source, kinds: [.vod], locks: .unlocked).count == 1)
        #expect(try await cache.lockedFavoriteChannels(sourceID: source, kinds: [.vod], locks: .lockEverything).isEmpty)
        let single = LockedChannelKey(sourceID: source, kind: .vod, streamID: "x1")
        let withSingle = ContentLockSnapshot.enforced(ContentLockList(lockedChannels: [single])!)
        #expect(try await cache.lockedFavoriteChannels(sourceID: source, kinds: [.vod], locks: withSingle).isEmpty)
    }

    @Test func aFavoriteWithOneLockedRowIsOmittedEvenIfAnotherRowIsOpen() async throws {
        let context = container.mainContext
        for group in ["Kino", "Privat"] {
            context.insert(CachedChannelGroup(
                sourceID: source, kind: .vod, groupTitle: group, channelCount: 1, generation: generationA
            ))
            context.insert(CachedChannel(
                streamID: "dup", name: "Treffer dup", groupTitle: group, kind: .vod, sourceID: source,
                generation: generationA
            ))
        }
        context.insert(FavoriteChannel(channelStreamID: "dup", sourceID: source, kind: .vod))
        try context.save()
        let key = HiddenGroupKey(sourceID: source, kind: .vod, groupTitle: "Privat")
        let snapshot = ContentLockSnapshot.enforced(ContentLockList(lockedGroups: [key])!)
        let cache = ChannelCacheRepository.make(modelContainer: container)
        #expect(try await cache.lockedFavoriteChannels(sourceID: source, kinds: [.vod], locks: snapshot).isEmpty)
    }

    @Test func lockedSeriesFavoritesJudgeInTheBracketOfTheirRows() async throws {
        let context = container.mainContext
        for (generation, adult) in [(generationA, 0), (generationB, 10)] {
            context.insert(CachedChannelGroup(
                sourceID: source, kind: .series, groupTitle: "Privat", channelCount: 10,
                generation: generation, adultChannelCount: adult
            ))
            context.insert(CachedSeries(
                sourceID: source, groupTitle: "Privat", seriesKey: "s1", displayTitle: "Treffer s1",
                generation: generation
            ))
        }
        context.insert(FavoriteChannel(
            channelStreamID: "", sourceID: source, kind: .series, seriesKey: "s1", seriesGroupTitle: "Privat"
        ))
        try context.save()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let inB = try await cache.favoriteSeriesSnapshots(
            sourceIDs: [source], locks: locked, generationReader: readsB
        )
        #expect(inB.isEmpty)
        let inA = try await cache.favoriteSeriesSnapshots(sourceIDs: [source], locks: locked)
        #expect(inA.map(\.seriesKey) == ["s1"])
        // Ohne greifende Sperre genau der bisherige Weg.
        #expect(try await cache.favoriteSeriesSnapshots(sourceIDs: [source], locks: .off).count == 1)
    }

    @Test func favoriteSnapshotsWithLocksTakeTheOldPathWithoutAnEnforcingLock() async throws {
        try seed()
        container.mainContext.insert(FavoriteChannel(channelStreamID: "x1", sourceID: source, kind: .vod))
        try container.mainContext.save()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        for snapshot in [ContentLockSnapshot.off, .unlocked] {
            let viaLocks = try await cache.favoriteChannelSnapshots(kind: .vod, sourceIDs: [source], locks: snapshot)
            let plain = try await cache.favoriteChannelSnapshots(kind: .vod, sourceIDs: [source])
            #expect(viaLocks.map(\.streamID) == plain.map(\.streamID))
        }
        #expect(try await cache.favoriteChannelSnapshots(kind: .vod, sourceIDs: [source], locks: .lockEverything).isEmpty)
    }

    // MARK: - Nachschlag

    @Test func lookupWithLocksJudgesInTheBracketOfItsRows() throws {
        try seed()
        let context = container.mainContext
        let inB = try CachedChannelLookup.channels(
            in: context, streamIDs: ["m1", "x1"],
            read: LockedRead(sourceID: source, kind: .vod, locks: locked, generationReader: readsB)
        )
        #expect(inB.map(\.streamID) == ["x1"])
        let inA = try CachedChannelLookup.channels(
            in: context, streamIDs: ["m1", "x1"], sourceID: source, kind: .vod, locks: locked
        )
        #expect(inA.map(\.streamID).sorted() == ["m1", "x1"])
        #expect(try CachedChannelLookup.channels(
            in: context, streamIDs: ["m1"], sourceID: source, kind: .vod, locks: .lockEverything
        ).isEmpty)
    }

    // MARK: - Neuzugangs-Scan

    @Test func scannerJudgesBeforeTheCapAndReportsItsGeneration() async throws {
        try seed()
        let scanner = RecentAdditionsScanner.make(modelContainer: container)
        let inB = try await scanner.recentAdditionsRead(
            kind: .vod, sourceID: source, locks: locked, generationReader: readsB
        )
        #expect(inB.generation == generationB)
        guard case .movies(let rowsB) = inB.additions else { Issue.record("Filme erwartet"); return }
        #expect(rowsB.map(\.streamID) == ["x1"])
        let inA = try await scanner.recentAdditionsRead(kind: .vod, sourceID: source, locks: locked)
        #expect(inA.generation == generationA)
        guard case .movies(let rowsA) = inA.additions else { Issue.record("Filme erwartet"); return }
        #expect(rowsA.map(\.streamID).sorted() == ["m1", "x1"])
    }

    @Test func scannerLockedRowsDoNotConsumeTheCap() async throws {
        try seed()
        let scanner = RecentAdditionsScanner.make(modelContainer: container)
        let read = try await scanner.recentAdditionsRead(
            kind: .vod, sourceID: source, limit: 1, locks: locked, generationReader: readsB
        )
        guard case .movies(let rows) = read.additions else { Issue.record("Filme erwartet"); return }
        #expect(rows.map(\.streamID) == ["x1"])
    }

    @Test func scannerWithEverythingLockedReadsNothing() async throws {
        try seed()
        let scanner = RecentAdditionsScanner.make(modelContainer: container)
        let read = try await scanner.recentAdditionsRead(kind: .vod, sourceID: source, locks: .lockEverything)
        #expect(read.additions.isEmpty)
        #expect(await scanner.scanCountForTesting == 0)
    }

    // MARK: - Zielprüfung

    @Test func resolverJudgesTitleAndRecognitionInOneBracket() async throws {
        try seed()
        let resolver = ContentLockResolver.make(modelContainer: container)
        let target = ContentLockTarget.channel(LockedChannelKey(sourceID: source, kind: .vod, streamID: "m1"))
        #expect(await resolver.verdict(for: target, snapshot: locked, generationReader: readsB) == .locked)
        #expect(await resolver.verdict(for: target, snapshot: locked, generationReader: nil) == .allowed)
        let group = ContentLockTarget.group(HiddenGroupKey(sourceID: source, kind: .vod, groupTitle: "Privat"))
        #expect(await resolver.verdict(for: group, snapshot: locked, generationReader: readsB) == .locked)
        #expect(await resolver.verdict(for: group, snapshot: locked, generationReader: nil) == .allowed)
    }
}

// MARK: - Filter

extension GenerationLockReadTests {
    @Test func filterWithoutLockOrSwitchAllowsEverythingAndLockEverythingNothing() throws {
        let context = container.mainContext
        let open = try GenerationLockFilter.make(
            LockedRead(sourceID: source, kind: .vod, locks: .off), generation: generationB, in: context
        )
        let all = try GenerationLockFilter.make(
            LockedRead(sourceID: source, kind: .vod, locks: .lockEverything), generation: generationB, in: context
        )
        #expect(open.allows(groupTitle: "Privat") && !all.allows(groupTitle: "Kino"))
        #expect(!all.allows(streamID: "x1", groupTitle: nil))
    }

    @Test func filterFoldsTheEmptyTitleIntoTheNilBucket() {
        let key = HiddenGroupKey(sourceID: source, kind: .vod, groupTitle: nil)
        let filter = GenerationLockFilter(
            sourceID: source, kind: .vod, groupRows: [],
            locks: .enforced(ContentLockList(lockedGroups: [key])!), alsoExcludesRecognizedAdult: false
        )
        #expect(!filter.allows(groupTitle: ""))
        #expect(!filter.allows(groupTitle: nil))
        #expect(filter.allows(groupTitle: "Kino"))
    }
}

import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-876 PR 7b: Die Lesewege der Startseite (Bühne, Entdecken, Serien-Favoriten, Trend, Top Shelf)
/// fällen das Sperr-Urteil in derselben Klammer wie ihre Zeilen.
///
/// **Die Naht** ist dieselbe wie in `GenerationLockReadTests`: Im Store liegen zwei Generationen, der
/// echte Marker steht auf A, die Naht liefert B. Liest ein Leseweg das Urteil heimlich selbst nach
/// (mit dem echten Marker A), wendet er die Erkennung von A auf Zeilen aus B an.
///
/// **Szenario:** Generation A: „Privat" ist unauffällig und leer, `m1` und `x1` stehen in „Kino".
/// Generation B: „Privat" ist als Erwachsenen-Kategorie erkannt; `m1` steht jetzt dort, `x1` blieb;
/// `d1` steht in B in beiden Kategorien (Dublette).
@MainActor
struct HomeLockReadTests {
    private let source = UUID()
    private let generationA = UUID()
    private let generationB = UUID()
    private let container: ModelContainer
    private let locked = ContentLockSnapshot.enforced(ContentLockList()!)

    init() throws {
        container = try ModelContainerFactory.makeInMemoryContainer()
        let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generationA, for: kind) }
        container.mainContext.insert(meta)
    }

    private var readsB: ChannelFetch.GenerationReader {
        let generation = generationB
        return { _, _ in generation }
    }

    private func read(_ kind: ChannelKind, _ locks: ContentLockSnapshot? = nil, mixed: Bool = true) -> LockedRead {
        LockedRead(
            sourceID: source, kind: kind, locks: locks ?? locked, generationReader: mixed ? readsB : nil
        )
    }

    private func seedChannels(kind: ChannelKind = .vod) throws {
        let context = container.mainContext
        for (generation, adult, movedGroup) in [(generationA, 0, "Kino"), (generationB, 10, "Privat")] {
            context.insert(CachedChannelGroup(
                sourceID: source, kind: kind, groupTitle: "Kino", channelCount: 10, generation: generation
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
        // Dublette: nur in B in beiden Kategorien.
        for group in ["Kino", "Privat"] {
            context.insert(CachedChannel(
                streamID: "d1", name: "Dublette", groupTitle: group, kind: kind,
                sourceID: source, generation: generationB
            ))
        }
        try context.save()
    }

    // MARK: - Seiten (Bühne, Entdecken)

    @Test func channelPageJudgesTheCategoryInTheBracketOfItsRows() async throws {
        try seedChannels()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        // In B ist „Privat" erkannt: leere Seite. Ein Urteil aus A (unauffällig) ließe `m1` durch.
        #expect(try await cache.lockedChannelPage(
            read: read(.vod), groupTitle: "Privat", limit: 20, offset: 0, sort: .nameAsc
        ).isEmpty)
        #expect(try await cache.lockedChannelPage(
            read: read(.vod), groupTitle: "Kino", limit: 20, offset: 0, sort: .nameAsc
        ).map(\.streamID).sorted() == ["d1", "x1"])
    }

    @Test func channelPageWithoutEnforcingLockIsThePlainPage() async throws {
        try seedChannels()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        for locks in [ContentLockSnapshot.off, .unlocked] {
            let viaLocks = try await cache.channels(
                sourceID: source, kind: .vod, groupTitle: "Kino", limit: 20, offset: 0, sort: .nameAsc, locks: locks
            )
            let plain = try await cache.channels(
                sourceID: source, kind: .vod, groupTitle: "Kino", limit: 20, offset: 0, sort: .nameAsc
            )
            #expect(viaLocks.map(\.streamID) == plain.map(\.streamID))
        }
        #expect(try await cache.channels(
            sourceID: source, kind: .vod, groupTitle: "Kino", limit: 20, sort: .nameAsc, locks: .lockEverything
        ).isEmpty)
    }

    private func seedSeries() throws {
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
                sourceID: source, groupTitle: movedGroup, seriesKey: "s1", displayTitle: "Serie s1",
                generation: generation
            ))
            context.insert(CachedSeries(
                sourceID: source, groupTitle: "Kino", seriesKey: "s2", displayTitle: "Serie s2",
                generation: generation
            ))
        }
        try context.save()
    }

    @Test func seriesPageJudgesTheCategoryInTheBracketOfItsRows() async throws {
        try seedSeries()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        #expect(try await cache.lockedSeriesPage(
            read: read(.series), groupTitle: "Privat", limit: 20, offset: 0, sort: .nameAsc
        ).isEmpty)
        #expect(try await cache.lockedSeriesPage(
            read: read(.series), groupTitle: "Kino", limit: 20, offset: 0, sort: .nameAsc
        ).map(\.seriesKey) == ["s2"])
    }

    // MARK: - Serien-Nachschlag (Favoriten, Trend)

    @Test func seriesLookupJudgesTheRowsOfTheGenerationItReads() throws {
        try seedSeries()
        let keys = [
            CachedSeriesLookup.Key(seriesKey: "s1", groupTitle: "Privat"),
            CachedSeriesLookup.Key(seriesKey: "s2", groupTitle: "Kino")
        ]
        let inB = try CachedSeriesLookup.snapshots(in: container.mainContext, keys: keys, read: read(.series))
        #expect(inB.keys.map { $0.seriesKey } == ["s2"])
        // Gegenprobe ohne Naht (Marker A): „Privat" enthält dort nichts — s1 steht in A in „Kino".
        let inA = try CachedSeriesLookup.snapshots(
            in: container.mainContext, sourceID: source,
            keys: [CachedSeriesLookup.Key(seriesKey: "s1", groupTitle: "Kino")], locks: locked
        )
        #expect(inA.keys.map { $0.seriesKey } == ["s1"])
        #expect(try CachedSeriesLookup.snapshots(
            in: container.mainContext, sourceID: source, keys: keys, locks: .lockEverything
        ).isEmpty)
    }

    // MARK: - Nachweis der Top-Shelf-Bühne

    @Test func topShelfProofJudgesInTheBracketAndRejectsDuplicatesWithALockedRow() async throws {
        try seedChannels()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let proven = try await cache.provenStreamIDs(streamIDs: ["m1", "x1", "d1", "fehlt"], read: read(.vod))
        // m1 liegt in B in der erkannten Kategorie, d1 hat dort eine gesperrte Zeile, „fehlt" gar keine.
        #expect(proven == ["x1"])
        #expect(try await cache.provenStreamIDs(streamIDs: ["x1"], read: read(.vod, .lockEverything)).isEmpty)
    }

    @Test func topShelfProofWithoutEnforcingLockReadsNothing() async throws {
        let cache = ChannelCacheRepository.make(modelContainer: container)
        // Leerer Store: ohne greifende Sperre kommt die Eingabe unverändert zurück (keine Abfrage).
        #expect(try await cache.provenStreamIDs(
            sourceID: source, kind: .vod, streamIDs: ["a", "b"], locks: .off
        ) == ["a", "b"])
        #expect(try await cache.provenStreamIDs(
            sourceID: source, kind: .vod, streamIDs: ["a"], locks: .unlocked
        ) == ["a"])
    }

    // MARK: - Sperrstand der Bühne

    @MainActor
    private func model(existingPIN: String?, offered: Bool = true) async throws -> ParentalControlModel {
        let store = InMemoryParentalControlStore()
        if let existingPIN {
            store.setPINRead(.found(try ParentalControlModelTests.record(for: existingPIN)))
        }
        let model = ParentalControlModel(
            store: store, authenticator: FakeDeviceOwnerAuthenticator(), isOffered: offered
        )
        await model.load()
        return model
    }

    @Test func topShelfLocksKnowNoOpenState() async throws {
        let noPIN = try await model(existingPIN: nil)
        #expect(noPIN.topShelfLocks == .off)
        #expect(try await model(existingPIN: "5678", offered: false).topShelfLocks == .off)

        let withPIN = try await model(existingPIN: "5678")
        guard case .enforced = withPIN.topShelfLocks else { Issue.record("gesperrt: enforced erwartet"); return }
        // Offene Sitzung: Der Sitzungsstand ist offen, die Bühne bleibt trotzdem gesperrt.
        _ = await withPIN.verify(ParentalControlModelTests.pin("5678"))
        #expect(withPIN.lockSnapshot == .unlocked)
        guard case .enforced = withPIN.topShelfLocks else { Issue.record("offene Sitzung: enforced erwartet"); return }
    }

    @Test func topShelfLocksAreEverythingWhenTheStateIsUnreadableOrNotLoaded() async throws {
        let unloaded = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: FakeDeviceOwnerAuthenticator(), isOffered: true
        )
        #expect(unloaded.topShelfLocks == .lockEverything)
        let store = InMemoryParentalControlStore()
        store.setPINRead(.unreadable)
        let unreadable = ParentalControlModel(
            store: store, authenticator: FakeDeviceOwnerAuthenticator(), isOffered: true
        )
        await unreadable.load()
        #expect(unreadable.topShelfLocks == .lockEverything)
    }

    // MARK: - Trend-Nachweis

    /// Eine Generation (A, Marker): „Privat" ist als Erwachsenen-Kategorie erkannt.
    private func seedTrendStore() throws {
        let context = container.mainContext
        for kind in [ChannelKind.vod, .series] {
            context.insert(CachedChannelGroup(
                sourceID: source, kind: kind, groupTitle: "Kino", channelCount: 5, generation: generationA
            ))
            context.insert(CachedChannelGroup(
                sourceID: source, kind: kind, groupTitle: "Privat", channelCount: 5,
                generation: generationA, adultChannelCount: 5
            ))
        }
        for (id, group) in [("m1", "Privat"), ("x1", "Kino")] {
            context.insert(CachedChannel(
                streamID: id, name: id, groupTitle: group, kind: .vod, sourceID: source, generation: generationA
            ))
        }
        for (key, group) in [("sp", "Privat"), ("sk", "Kino")] {
            context.insert(CachedSeries(
                sourceID: source, groupTitle: group, seriesKey: key, displayTitle: key, generation: generationA
            ))
        }
        try context.save()
    }

    @Test func trendResolutionsAreProvenAgainstTheCurrentGenerationAndTheLock() throws {
        try seedTrendStore()
        let context = container.mainContext

        func snapshot(_ id: String, _ group: String) -> CachedChannelSnapshot {
            CachedChannelSnapshot(
                streamID: id, name: id, groupTitle: group, kind: .vod, sourceID: source
            )
        }
        func series(_ key: String, _ group: String) -> CachedSeriesSnapshot {
            CachedSeriesSnapshot(
                sourceID: source, groupTitle: group, seriesKey: key, displayTitle: key, logoURL: nil, episodeCount: 1
            )
        }
        let input: [TrendingResolution] = [
            .movie([snapshot("m1", "Privat"), snapshot("x1", "Kino")]),
            .movie([snapshot("m1", "Privat")]),
            .movie([snapshot("weg", "Kino")]),
            .m3uSeries([series("sp", "Privat"), series("sk", "Kino")]),
            .miss
        ]
        let proven = try TrendingResolution.proven(input, in: context, sourceID: source, locks: locked)
        #expect(proven[0] == .movie([snapshot("x1", "Kino")]))
        #expect(proven[1] == .miss)
        #expect(proven[2] == .miss)
        #expect(proven[3] == .m3uSeries([series("sk", "Kino")]))
        #expect(proven[4] == .miss)
        // Ohne greifende Sperre unverändert und ohne Abfrage; „alles gesperrt" ergibt nur Fehlschläge.
        #expect(try TrendingResolution.proven(input, in: context, sourceID: source, locks: .unlocked) == input)
        #expect(try TrendingResolution.proven(input, in: context, sourceID: source, locks: .off) == input)
        #expect(try TrendingResolution.proven(input, in: context, sourceID: source, locks: .lockEverything)
            == input.map { _ in .miss })
    }
}

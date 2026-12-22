import Testing
import Foundation
import SwiftData
import IPTVModels
import IPTVSync
@testable import IPTVMetadata

/// Zählt Netzabrufe und lässt sie auf Wunsch warten oder scheitern.
private actor FakeBase: MetadataProvider {
    private(set) var calls = 0
    private(set) var running = 0
    private(set) var peak = 0
    private var failure: MetadataError?
    private var gate: [CheckedContinuation<Void, Never>] = []
    private var gated = false

    private var backdrop: String?

    func fail(with error: MetadataError?) { failure = error }
    func deliverBackdrop(_ url: String?) { backdrop = url }
    func holdRequests() { gated = true }
    func releaseRequests() {
        gated = false
        let pending = gate
        gate = []
        for waiter in pending { waiter.resume() }
    }
    /// Lässt genau die aktuell wartenden Abrufe durch, ohne die Sperre zu lösen.
    func releaseCurrentBatch() {
        let pending = gate
        gate = []
        for waiter in pending { waiter.resume() }
    }

    func metadata(for streamID: String, source: SourceSnapshot) async throws -> ItemMetadata {
        calls += 1
        running += 1
        peak = max(peak, running)
        defer { running -= 1 }
        if gated { await withCheckedContinuation { gate.append($0) } }
        if let failure { throw failure }
        return ItemMetadata(
            title: "T\(streamID)", posterURL: nil, plot: "Text \(streamID)", year: 2020,
            rating: "7.5", genre: "Drama", durationSeconds: 5400, tmdbID: 42,
            providerBackdropURL: backdrop
        )
    }
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_000_000)
    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

private func plain(_ plot: String?) -> ItemMetadata {
    ItemMetadata(
        title: nil, posterURL: nil, plot: plot, year: nil, rating: nil, genre: nil,
        durationSeconds: nil, tmdbID: nil
    )
}

private struct Rig {
    let base = FakeBase()
    let container: ModelContainer
    let cache: ProviderDetailCache
    let provider: CachedProviderDetailProvider
    let clock = TestClock()

    /// Legt die Quelle wirklich im Store an — der Cache schreibt nur für lebende Quellen.
    func makeSource() -> SourceSnapshot {
        let snapshot = SourceSnapshot(
            id: UUID(), kind: .xtream, displayName: "Test", credentialRef: UUID(), createdAt: .now
        )
        let context = ModelContext(container)
        let row = Source(kind: .xtream, displayName: "Test")
        row.id = snapshot.id
        context.insert(row)
        try? context.save()
        return snapshot
    }

    /// Löscht die Quelle samt Cache, wie die Quellenlöschung der App.
    func deleteSource(_ id: UUID) async throws {
        let context = ModelContext(container)
        try context.delete(model: Source.self, where: #Predicate { $0.id == id })
        try context.save()
        try await ChannelCacheRepository.make(modelContainer: container).removeAll(sourceID: id)
    }

    func detailRowCount(_ id: UUID) throws -> Int {
        try ModelContext(container).fetchCount(
            FetchDescriptor<CachedProviderDetail>(predicate: #Predicate { $0.sourceID == id })
        )
    }

    init(threshold: Int = 2) throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        self.container = container
        let cache = ProviderDetailCache.make(modelContainer: container)
        self.cache = cache
        let clock = clock
        let throttle = ProviderDetailThrottle(failureCooldownThreshold: threshold) { clock.now }
        provider = CachedProviderDetailProvider(base: base, cache: cache, throttle: throttle)
    }
}

@Suite struct ProviderDetailCacheTests {
    @Test func cacheHitSkipsNetwork() async throws {
        let rig = try Rig()
        let source = rig.makeSource()
        let first = try await rig.provider.metadata(for: "7", source: source)
        let second = try await rig.provider.metadata(for: "7", source: source)
        #expect(first == second)
        #expect(second.plot == "Text 7")
        #expect(await rig.base.calls == 1)
    }

    @Test func entryIsKeyedPerSourceAndStream() async throws {
        let rig = try Rig()
        let source = rig.makeSource()
        _ = try await rig.provider.metadata(for: "7", source: source)
        _ = try await rig.provider.metadata(for: "8", source: source)
        _ = try await rig.provider.metadata(for: "7", source: rig.makeSource())
        #expect(await rig.base.calls == 3)
    }

    @Test func expiredEntryIsRefetched() async throws {
        let rig = try Rig()
        let source = rig.makeSource()
        let old = Date().addingTimeInterval(-31 * 24 * 60 * 60)
        try await rig.cache.store(plain("alt"), sourceID: source.id, streamID: "7", fetchedAt: old)
        #expect(try await rig.cache.cached(sourceID: source.id, streamID: "7") == nil)
        let fresh = try await rig.provider.metadata(for: "7", source: source)
        #expect(fresh.plot == "Text 7")
        #expect(await rig.base.calls == 1)
    }

    /// Legt eine Zeile an, wie sie vor B-856 geschrieben wurde.
    private func insertLegacyRow(
        _ rig: Rig, source: SourceSnapshot, streamID: String, fetchedAt: Date = Date()
    ) throws {
        let context = ModelContext(rig.container)
        context.insert(CachedProviderDetail(
            sourceID: source.id, streamID: streamID, plot: "alt", fetchedAt: fetchedAt
        ))
        try context.save()
    }

    private var expired: Date { Date().addingTimeInterval(-31 * 24 * 60 * 60) }

    @Test func creditsSurviveTheCache() async throws {
        let rig = try Rig()
        let source = rig.makeSource()
        let stored = ItemMetadata(
            title: nil, posterURL: nil, plot: nil, year: nil, rating: nil, genre: nil,
            durationSeconds: nil, tmdbID: nil, cast: "Anna, Ben", director: "Dora"
        )
        try await rig.cache.store(stored, sourceID: source.id, streamID: "7")
        let hit = try await rig.cache.cached(sourceID: source.id, streamID: "7")
        #expect(hit?.cast == "Anna, Ben")
        #expect(hit?.director == "Dora")
    }

    @Test func legacyRowIsAskedOnceAgain() async throws {
        let rig = try Rig()
        let source = rig.makeSource()
        try insertLegacyRow(rig, source: source, streamID: "7")
        let first = try await rig.provider.metadata(for: "7", source: source)
        let second = try await rig.provider.metadata(for: "7", source: source)
        #expect(first.plot == "Text 7")
        #expect(second.plot == "Text 7")
        #expect(await rig.base.calls == 1)
    }

    @Test func legacyRowStaysTheAnswerWhenTheRefreshFails() async throws {
        let rig = try Rig()
        let source = rig.makeSource()
        try insertLegacyRow(rig, source: source, streamID: "7")
        await rig.base.fail(with: .network(.notConnectedToInternet))
        let hit = try await rig.provider.metadata(for: "7", source: source)
        #expect(hit.plot == "alt")
    }

    @Test func expiredLegacyRowStaysTheAnswerWhenTheRefreshFails() async throws {
        let rig = try Rig()
        let source = rig.makeSource()
        try insertLegacyRow(rig, source: source, streamID: "7", fetchedAt: expired)
        await rig.base.fail(with: .network(.notConnectedToInternet))
        let hit = try await rig.provider.metadata(for: "7", source: source)
        #expect(hit.plot == "alt")
        #expect(try rig.detailRowCount(source.id) == 1)
    }

    @Test func expiredLegacyRowIsReplacedOnce() async throws {
        let rig = try Rig()
        let source = rig.makeSource()
        try insertLegacyRow(rig, source: source, streamID: "7", fetchedAt: expired)
        let first = try await rig.provider.metadata(for: "7", source: source)
        let second = try await rig.provider.metadata(for: "7", source: source)
        #expect(first.plot == "Text 7")
        #expect(second.plot == "Text 7")
        #expect(await rig.base.calls == 1)
    }

    /// Eine abgelaufene Zeile mit Besetzung bleibt beim Bisherigen: Der Fehler wird gemeldet.
    @Test func expiredCurrentRowStillFailsWithoutNetwork() async throws {
        let rig = try Rig()
        let source = rig.makeSource()
        try await rig.cache.store(plain("alt"), sourceID: source.id, streamID: "7", fetchedAt: expired)
        await rig.base.fail(with: .network(.notConnectedToInternet))
        await #expect(throws: MetadataError.network(.notConnectedToInternet)) {
            _ = try await rig.provider.metadata(for: "7", source: source)
        }
    }

    /// Liefert der Anbieter nichts, wird nicht bei jedem Besuch neu gefragt.
    @Test func answerWithoutCreditsIsNotAskedAgain() async throws {
        let rig = try Rig()
        let source = rig.makeSource()
        _ = try await rig.provider.metadata(for: "7", source: source)
        _ = try await rig.provider.metadata(for: "7", source: source)
        #expect(await rig.base.calls == 1)
    }

    @Test func entryWithinTTLIsStillReturned() async throws {
        let rig = try Rig()
        let source = rig.makeSource()
        let recent = Date().addingTimeInterval(-29 * 24 * 60 * 60)
        try await rig.cache.store(plain("jung"), sourceID: source.id, streamID: "7", fetchedAt: recent)
        let hit = try await rig.provider.metadata(for: "7", source: source)
        #expect(hit.plot == "jung")
        #expect(await rig.base.calls == 0)
    }

    /// Eine vor der Regel roh gespeicherte Zeile („7.335“, „0“) zeigt beim Lesen nur
    /// die normalisierte Wertung.
    @Test(arguments: [("7.335", "7.3" as String?), ("0", nil), ("8", "8.0")])
    func aRawLegacyRatingIsNormalizedOnRead(raw: String, expected: String?) async throws {
        let rig = try Rig()
        let source = rig.makeSource()
        let legacy = ItemMetadata(
            title: nil, posterURL: nil, plot: "alt", year: nil, rating: raw, genre: nil,
            durationSeconds: nil, tmdbID: nil
        )
        try await rig.cache.store(legacy, sourceID: source.id, streamID: "7")
        #expect(try await rig.cache.cached(sourceID: source.id, streamID: "7")?.rating == expected)
    }

    @Test func storeReplacesInsteadOfDuplicating() async throws {
        let rig = try Rig()
        let id = rig.makeSource().id
        for plot in ["eins", "zwei"] {
            try await rig.cache.store(plain(plot), sourceID: id, streamID: "1")
        }
        #expect(try await rig.cache.cached(sourceID: id, streamID: "1")?.plot == "zwei")
    }

    @Test func parallelRequestsForSameStreamShareOneFetch() async throws {
        let rig = try Rig()
        let source = rig.makeSource()
        await rig.base.holdRequests()
        async let first = rig.provider.metadata(for: "7", source: source)
        async let second = rig.provider.metadata(for: "7", source: source)
        try await Task.sleep(for: .milliseconds(200))
        await rig.base.releaseRequests()
        let results = try await [first, second]
        #expect(results[0] == results[1])
        #expect(await rig.base.calls == 1)
    }

    @Test func atMostTwoConcurrentFetchesPerSource() async throws {
        let rig = try Rig()
        let source = rig.makeSource()
        await rig.base.holdRequests()
        let tasks = (1...5).map { id in
            Task { try await rig.provider.metadata(for: "\(id)", source: source) }
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(await rig.base.running == 2)
        // Wellenweise durchlassen, die Sperre bleibt bis zum Schluss.
        for _ in 0..<5 {
            await rig.base.releaseCurrentBatch()
            try await Task.sleep(for: .milliseconds(100))
        }
        await rig.base.releaseRequests()
        for task in tasks { _ = try await task.value }
        #expect(await rig.base.peak == 2)
        #expect(await rig.base.calls == 5)
    }

    @Test func failuresAreNeverCached() async throws {
        let rig = try Rig(threshold: 99)
        let source = rig.makeSource()
        await rig.base.fail(with: .network(.timedOut))
        await #expect(throws: MetadataError.network(.timedOut)) {
            try await rig.provider.metadata(for: "7", source: source)
        }
        #expect(try await rig.cache.cached(sourceID: source.id, streamID: "7") == nil)
        await rig.base.fail(with: .badResponse)
        await #expect(throws: MetadataError.badResponse) {
            try await rig.provider.metadata(for: "7", source: source)
        }
        #expect(try await rig.cache.cached(sourceID: source.id, streamID: "7") == nil)
        // Nach Entwarnung holt der nächste Aufruf wirklich frisch.
        await rig.base.fail(with: nil)
        let ok = try await rig.provider.metadata(for: "7", source: source)
        #expect(ok.plot == "Text 7")
        #expect(await rig.base.calls == 3)
    }

    @Test func twoConsecutiveNetworkFailuresStartCooldown() async throws {
        let rig = try Rig()
        let source = rig.makeSource()
        await rig.base.fail(with: .network(.timedOut))
        for stream in ["1", "2"] {
            await #expect(throws: MetadataError.self) {
                try await rig.provider.metadata(for: stream, source: source)
            }
        }
        #expect(await rig.base.calls == 2)

        // In der Pause: kein Netzzugriff mehr, auch nicht für andere Streams.
        await rig.base.fail(with: nil)
        await #expect(throws: MetadataError.network(nil)) {
            try await rig.provider.metadata(for: "3", source: source)
        }
        #expect(await rig.base.calls == 2)

        // Eine andere Quelle ist unberührt.
        _ = try await rig.provider.metadata(for: "3", source: rig.makeSource())
        #expect(await rig.base.calls == 3)

        // Nach 60 s geht es wieder.
        rig.clock.advance(61)
        let ok = try await rig.provider.metadata(for: "3", source: source)
        #expect(ok.plot == "Text 3")
        #expect(await rig.base.calls == 4)
    }

    /// Die Antwort trifft erst NACH der Quellenlöschung ein. Die Quelle wird vorher
    /// wirklich angelegt und samt Cache gelöscht; danach darf keine Zeile entstehen.
    @Test func lateResponseAfterSourceRemovalLeavesNoRow() async throws {
        let rig = try Rig()
        let source = rig.makeSource()
        let other = rig.makeSource()
        await rig.base.holdRequests()
        let pending = Task { try await rig.provider.metadata(for: "7", source: source) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(await rig.base.running == 1)

        try await rig.deleteSource(source.id)
        await rig.base.releaseRequests()
        // Der Aufrufer bekommt seine Antwort weiterhin; nur gespeichert wird nichts.
        let answer = try await pending.value
        #expect(answer.plot == "Text 7")

        #expect(try rig.detailRowCount(source.id) == 0)
        // Eine zweite Quelle bleibt vom Ganzen unberührt.
        _ = try await rig.provider.metadata(for: "7", source: other)
        #expect(try rig.detailRowCount(other.id) == 1)
    }

    @Test func successResetsFailureStreak() async throws {
        let rig = try Rig()
        let source = rig.makeSource()
        await rig.base.fail(with: .network(.timedOut))
        await #expect(throws: MetadataError.self) {
            try await rig.provider.metadata(for: "1", source: source)
        }
        await rig.base.fail(with: nil)
        _ = try await rig.provider.metadata(for: "2", source: source)
        await rig.base.fail(with: .network(.timedOut))
        await #expect(throws: MetadataError.network(.timedOut)) {
            try await rig.provider.metadata(for: "3", source: source)
        }
        // Nur ein Fehler seit dem Erfolg: keine Pause.
        await rig.base.fail(with: nil)
        _ = try await rig.provider.metadata(for: "4", source: source)
        #expect(await rig.base.calls == 4)
    }
}

/// Eigene Erweiterung nur wegen `type_body_length`; teilt die privaten Hilfen der Suite.
extension ProviderDetailCacheTests {
    // MARK: - B-889: Anbieter-Querbild

    private var backdrop: String { "https://image.tmdb.org/t/p/w1280/a.jpg" }

    /// Legt eine Zeile an, die Besetzung kennt, aber noch nie auf das Querbild geprüft wurde.
    private func insertRowWithoutBackdropCheck(
        _ rig: Rig, source: SourceSnapshot, streamID: String, fetchedAt: Date = Date()
    ) throws {
        let context = ModelContext(rig.container)
        context.insert(CachedProviderDetail(
            sourceID: source.id, streamID: streamID, plot: "alt", hasCredits: true, fetchedAt: fetchedAt
        ))
        try context.save()
    }

    @Test func theBackdropSurvivesTheCache() async throws {
        let rig = try Rig()
        let source = rig.makeSource()
        let stored = ItemMetadata(
            title: nil, posterURL: nil, plot: nil, year: nil, rating: nil, genre: nil,
            durationSeconds: nil, tmdbID: nil, providerBackdropURL: backdrop
        )
        try await rig.cache.store(stored, sourceID: source.id, streamID: "7")
        let hit = try await rig.cache.cached(sourceID: source.id, streamID: "7")
        #expect(hit?.providerBackdropURL == backdrop)
        let entry = try await rig.cache.entry(sourceID: source.id, streamID: "7")
        #expect(entry?.backdropChecked == true)
    }

    @Test func knownBackdropIgnoresAgeAndNeverUsesTheNetwork() async throws {
        let rig = try Rig()
        let source = rig.makeSource()
        let stored = ItemMetadata(
            title: nil, posterURL: nil, plot: nil, year: nil, rating: nil, genre: nil,
            durationSeconds: nil, tmdbID: nil, providerBackdropURL: backdrop
        )
        try await rig.cache.store(stored, sourceID: source.id, streamID: "7", fetchedAt: expired)
        #expect(await rig.cache.knownBackdropURL(sourceID: source.id, streamID: "7") == backdrop)
        #expect(await rig.cache.knownBackdropURL(sourceID: source.id, streamID: "8") == nil)
        #expect(await rig.cache.knownBackdropURL(sourceID: UUID(), streamID: "7") == nil)
        try await rig.cache.store(plain("ohne"), sourceID: source.id, streamID: "9")
        #expect(await rig.cache.knownBackdropURL(sourceID: source.id, streamID: "9") == nil)
        #expect(await rig.base.calls == 0)
    }

    @Test func rowWithoutBackdropCheckIsAskedExactlyOnce() async throws {
        let rig = try Rig()
        let source = rig.makeSource()
        await rig.base.deliverBackdrop(backdrop)
        try insertRowWithoutBackdropCheck(rig, source: source, streamID: "7")
        let first = try await rig.provider.metadata(for: "7", source: source)
        let second = try await rig.provider.metadata(for: "7", source: source)
        #expect(first.providerBackdropURL == backdrop)
        #expect(second.providerBackdropURL == backdrop)
        #expect(await rig.base.calls == 1)
    }

    /// Liefert der Anbieter kein Bild, wird trotzdem nur einmal nachgefragt.
    @Test func rowWithoutBackdropCheckIsNotAskedAgainEvenWithoutAnswer() async throws {
        let rig = try Rig()
        let source = rig.makeSource()
        try insertRowWithoutBackdropCheck(rig, source: source, streamID: "7")
        _ = try await rig.provider.metadata(for: "7", source: source)
        let second = try await rig.provider.metadata(for: "7", source: source)
        #expect(second.providerBackdropURL == nil)
        #expect(await rig.base.calls == 1)
        #expect(try await rig.cache.entry(sourceID: source.id, streamID: "7")?.backdropChecked == true)
    }

    @Test(arguments: [false, true])
    func rowWithoutBackdropCheckKeepsItsStateWhenTheRefreshFails(isExpired: Bool) async throws {
        let rig = try Rig()
        let source = rig.makeSource()
        try insertRowWithoutBackdropCheck(
            rig, source: source, streamID: "7", fetchedAt: isExpired ? expired : Date()
        )
        await rig.base.fail(with: .network(.notConnectedToInternet))
        let hit = try await rig.provider.metadata(for: "7", source: source)
        #expect(hit.plot == "alt")
        #expect(try await rig.cache.entry(sourceID: source.id, streamID: "7")?.backdropChecked == false)
    }

    @Test func aCompleteFreshRowCostsNoFetch() async throws {
        let rig = try Rig()
        let source = rig.makeSource()
        try await rig.cache.store(plain("jung"), sourceID: source.id, streamID: "7")
        for _ in 0..<3 { _ = try await rig.provider.metadata(for: "7", source: source) }
        #expect(await rig.base.calls == 0)
    }

    @Test func anExpiredCompleteRowStillFailsWithoutNetwork() async throws {
        let rig = try Rig()
        let source = rig.makeSource()
        let stored = ItemMetadata(
            title: nil, posterURL: nil, plot: "alt", year: nil, rating: nil, genre: nil,
            durationSeconds: nil, tmdbID: nil, providerBackdropURL: backdrop
        )
        try await rig.cache.store(stored, sourceID: source.id, streamID: "7", fetchedAt: expired)
        await rig.base.fail(with: .network(.notConnectedToInternet))
        await #expect(throws: MetadataError.network(.notConnectedToInternet)) {
            _ = try await rig.provider.metadata(for: "7", source: source)
        }
    }
}

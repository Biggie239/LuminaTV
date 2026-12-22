import Foundation
import IPTVProviders
import IPTVSync
import Testing
@testable import IPTVMetadata

@Suite struct PosterResolveProbeTests {

    @Test func aFlushEmitsCountsAndMediansWithoutInventingMissingBuckets() async throws {
        let probe = PosterResolveProbe(flushCount: 100)
        await probe.record(.enrichmentCache, milliseconds: 4)
        await probe.record(.enrichmentCache, milliseconds: 8)
        await probe.record(.network, milliseconds: 200)
        await probe.record(.miss, milliseconds: 1)

        let report = try #require(await probe.flush())
        #expect(report.counts[.enrichmentCache] == 2)
        #expect(report.counts[.network] == 1)
        #expect(report.counts[.miss] == 1)
        #expect(report.counts[.sessionCache] == nil)
        #expect(report.p50Milliseconds[.enrichmentCache] == 8)
        #expect(report.p50Milliseconds[.network] == 200)
        #expect(await probe.flush() == nil)
    }

    @Test func theLogLineNamesOnlyPresentBucketsAndNeverLooksLikeAnAddress() async {
        let report = PosterResolveReport(
            counts: [.sessionCache: 3, .network: 1],
            p50Milliseconds: [.network: 180]
        )
        #expect(report.logMessage.hasPrefix("poster-resolve "))
        #expect(report.logMessage.contains("pass=0"))
        #expect(report.logMessage.contains("sessionCache=3"))
        #expect(report.logMessage.contains("network=1"))
        #expect(report.logMessage.contains("networkP50=180"))
        #expect(!report.logMessage.contains("http"))
        #expect(!report.logMessage.contains("/"))
        #expect(!report.logMessage.contains("enrichmentCache="))
        #expect(!report.logMessage.contains("singleFlight="))
    }

    @Test func aSingleFlightWaiterIsNotClassifiedAsNetwork() {
        #expect(PosterResolveJoin.source(didWait: false, cancelled: false) == nil)
        #expect(PosterResolveJoin.source(didWait: true, cancelled: true) == .cancelled)
        let waiter = PosterResolveJoin.source(didWait: true, cancelled: false)
        #expect(waiter == .singleFlight)
        #expect(waiter != .network)
    }

    @Test func aWaiterThatTakesOverStillReportsItsWait() {
        let waiterThatAlsoWorked = PosterResolveJoin.source(didWait: true, cancelled: false)
        #expect(waiterThatAlsoWorked == .singleFlight)
    }

    @Test func aCacheHitIsRecordedAsEnrichmentCache() async throws {
        let probe = PosterResolveProbe(flushCount: 100)
        let (enrichment, _) = try TMDBStoreFixture.makeStore()
        let key = try #require(TitleSearchKey.make(title: "Film", mediaType: .movie, year: nil))
        try await enrichment.store(
            TMDBLoaderBed.details(1, poster: "https://image.tmdb.org/t/p/w500/p.jpg", year: 2020), searchKey: key
        )

        let router = TMDBRoutedTransport()
        let loader = CardArtworkLoader(
            store: enrichment, makeAccess: { TMDBLoaderBed.access(router) }, resolveProbe: probe
        )
        let url = await loader.posterURL(title: "Film", mediaType: .movie)
        #expect(url == "https://image.tmdb.org/t/p/w500/p.jpg")

        let report = try #require(await probe.flush())
        #expect(report.counts[.enrichmentCache] == 1)
        #expect(report.counts[.network] == nil)
        #expect(router.urls.isEmpty)
    }

    @Test func aNetworkMissIsRecordedAsNetworkNotAsMemoMiss() async throws {
        let probe = PosterResolveProbe(flushCount: 100)
        let router = TMDBRoutedTransport()
        router.respond("/3/search/movie", json: TMDBLoaderBed.emptySearch)
        let (store, _) = try TMDBStoreFixture.makeStore()
        let loader = CardArtworkLoader(store: store, makeAccess: { TMDBLoaderBed.access(router) }, resolveProbe: probe)

        let first = await loader.posterURL(title: "Unbekannt", mediaType: .movie)
        #expect(first == nil)
        let afterNetwork = try #require(await probe.flush())
        #expect(afterNetwork.counts[.network] == 1)
        #expect(afterNetwork.counts[.miss] == nil)
        // Zwei lokale Miss-Lesungen: Erst-Check und Post-Slot-Check. Den internen Read des Lookups
        // misst niemand mehr einzeln (`TMDBLookup` hat keinen Messhaken); seine
        // Zeit liegt vor der ersten Anfrage und fällt in keinen der Netz-Eimer.
        #expect(afterNetwork.logMessage.contains("enrichmentCacheMiss=2"))
        // Dekodieren nach dem Roundtrip hat seinen eigenen Eimer.
        #expect(afterNetwork.counts[.networkTail] == 1)

        let second = await loader.posterURL(title: "Unbekannt", mediaType: .movie)
        #expect(second == nil)
        let afterMemo = try #require(await probe.flush())
        #expect(afterMemo.counts[.miss] == 1)
        #expect(afterMemo.counts[.network] == nil)
    }

    /// Früher „aFullLookupRecordsEveryRequestAsNetwork" (vier Abrufe für ein Szenenbild). Mehrere Anfragen
    /// gibt es bei TMDB nur noch hinter einer zurückgewiesenen Kennung (Direktabruf, dann Suche): Jede
    /// zählt als `network`, und der `networkTail` beginnt am **spätesten** Ende — nicht an dem der
    /// zuletzt gemeldeten.
    @Test func aLookupWithARejectedIDRecordsEveryRequestAsNetwork() async throws {
        let probe = PosterResolveProbe(flushCount: 100)
        let router = TMDBLoaderBed.movieRouter(169, "The Matrix")
        router.respond("/3/movie/424242", status: 404, json: "{}")
        let (store, _) = try TMDBStoreFixture.makeStore()
        let loader = CardArtworkLoader(store: store, makeAccess: { TMDBLoaderBed.access(router) }, resolveProbe: probe)
        let identity = try #require(EnrichmentIdentity(title: "The Matrix", mediaType: .movie, providerTMDBID: 424_242))

        let backdrop = await loader.backdropURL(identity)

        #expect(backdrop == TMDBLoaderBed.backdropURL(169))
        #expect(router.paths == ["/3/movie/424242", "/3/search/movie"])
        let report = try #require(await probe.flush())
        #expect(report.counts[.network] == 2)
        #expect(report.counts[.networkTail] == 1)
    }

    /// Weggescrollt ist ein Abbruch, kein Cache-Befund: Ein bereits abgebrochener
    /// Task meldet genau EIN `.cancelled` — und verunreinigt weder Cache-Eimer noch Drossel.
    @Test func aCancelledTaskRecordsOneCancellationNotACacheOutcome() async throws {
        let probe = PosterResolveProbe(flushCount: 100)
        let router = TMDBRoutedTransport()
        router.respond("/3/search/movie", json: TMDBLoaderBed.emptySearch)
        let (store, _) = try TMDBStoreFixture.makeStore()
        let loader = CardArtworkLoader(store: store, makeAccess: { TMDBLoaderBed.access(router) }, resolveProbe: probe)

        // Erst der Abbruch, dann der Aufruf: Der Schlaf endet mit der Cancellation, danach
        // betritt der Loader den Pfad garantiert als abgebrochener Task — kein Rennen.
        let task = Task { () -> String? in
            try? await Task.sleep(for: .seconds(10))
            return await loader.posterURL(title: "Weggescrollt", mediaType: .movie)
        }
        task.cancel()
        let url = await task.value
        #expect(url == nil)

        let report = try #require(await probe.flush())
        #expect(report.counts[.cancelled] == 1)
        #expect(report.counts[.enrichmentCacheMiss] == nil)
        #expect(report.counts[.enrichmentCache] == nil)
        #expect(report.counts[.network] == nil)
    }

    @Test func aLateSampleStaysWithTheRotatedPass() async throws {
        let probe = PosterResolveProbe(flushCount: 100)
        let generation = await probe.currentGeneration
        await probe.record(.network, milliseconds: 120, generation: generation)
        let previous = await probe.rotate()
        await probe.record(.cancelled, milliseconds: 8, generation: generation)
        await probe.record(.sessionCache, milliseconds: 0)

        let previousReport = try #require(await probe.flush(generation: previous))
        #expect(previousReport.counts[.network] == 1)
        #expect(previousReport.counts[.cancelled] == 1)
        #expect(previousReport.counts[.sessionCache] == nil)
        #expect(previousReport.logMessage.contains("pass=\(previous)"))

        let currentReport = try #require(await probe.flush())
        let currentGeneration = await probe.currentGeneration
        #expect(currentReport.counts[.sessionCache] == 1)
        #expect(currentReport.counts[.network] == nil)
        #expect(currentReport.generation == currentGeneration)
        #expect(currentReport.logMessage.contains("pass=\(currentReport.generation)"))
    }

    @Test func aSampleAfterThePassWasFlushedIsDropped() async throws {
        let probe = PosterResolveProbe(flushCount: 100)
        let generation = await probe.currentGeneration
        await probe.record(.network, milliseconds: 10, generation: generation)
        let previous = await probe.rotate()
        _ = try #require(await probe.flush(generation: previous))
        await probe.record(.cancelled, milliseconds: 99, generation: generation)
        #expect(await probe.flush(generation: previous) == nil)
        #expect(await probe.flush() == nil)
    }

    @Test func aLaterFlushOfAnOlderPassDoesNotReopenANewerSealedPass() async throws {
        let probe = PosterResolveProbe(flushCount: 100)
        let first = await probe.currentGeneration
        _ = await probe.rotate()
        let second = await probe.currentGeneration
        await probe.record(.network, milliseconds: 10, generation: second)
        _ = await probe.rotate()
        _ = try #require(await probe.flush(generation: second))
        _ = await probe.flush(generation: first)
        await probe.record(.cancelled, milliseconds: 99, generation: second)
        #expect(await probe.flush(generation: second) == nil)

        await probe.reset()
        await probe.record(.network, milliseconds: 3)
        let afterReset = try #require(await probe.flush())
        #expect(afterReset.counts[.network] == 1)
    }

    /// Die Schwellen-Zeile ist ein kumulativer Zwischenstand: Sie verwirft die
    /// Rohdauern NICHT — der Durchgangs-Flush trägt das Perzentil über ALLE Proben, nicht nur
    /// über den Rest seit der letzten Zeile.
    @Test func aSnapshotAtTheThresholdKeepsThePassWideDurations() async throws {
        let probe = PosterResolveProbe(flushCount: 2)
        await probe.record(.network, milliseconds: 10)
        await probe.record(.network, milliseconds: 20)
        await probe.record(.network, milliseconds: 30)

        let report = try #require(await probe.flush())
        #expect(report.counts[.network] == 3)
        #expect(report.p50Milliseconds[.network] == 20)
        #expect(await probe.flush() == nil)
    }

    @Test func flushingTheCurrentPassStillAcceptsMoreSamples() async throws {
        let probe = PosterResolveProbe(flushCount: 100)
        await probe.record(.network, milliseconds: 10)
        _ = try #require(await probe.flush())
        await probe.record(.network, milliseconds: 20)
        let second = try #require(await probe.flush())
        #expect(second.counts[.network] == 1)
        #expect(second.generation == 0)
    }

    @Test func anUnsealedOlderPassStillAcceptsLateSamples() async throws {
        let probe = PosterResolveProbe(flushCount: 100)
        let first = await probe.currentGeneration
        await probe.record(.network, milliseconds: 10, generation: first)
        _ = await probe.rotate()
        _ = await probe.rotate()
        await probe.record(.cancelled, milliseconds: 1, generation: first)

        let firstReport = try #require(await probe.flush(generation: first))
        #expect(firstReport.counts[.network] == 1)
        #expect(firstReport.counts[.cancelled] == 1)
    }

    @Test func aPostThrottleCacheHitDoesNotIncludeTheSlotWait() async throws {
        let probe = PosterResolveProbe(flushCount: 100)
        let (enrichment, _) = try TMDBStoreFixture.makeStore()
        let (gateStream, gateContinuation) = AsyncStream<Void>.makeStream()
        let router = TMDBRoutedTransport()
        router.route("/3/search/movie") { _ in
            var iterator = gateStream.makeAsyncIterator()
            _ = await iterator.next()
            return TMDBTransport.Response(statusCode: 200, data: Data(TMDBLoaderBed.emptySearch.utf8))
        }
        let loader = CardArtworkLoader(
            store: enrichment, makeAccess: { TMDBLoaderBed.access(router) }, maxConcurrentLookups: 1, resolveProbe: probe
        )

        let first = Task { await loader.posterURL(title: "Blocker", mediaType: .movie) }
        while router.urls.count < 1 {
            try await Task.sleep(for: .milliseconds(10))
        }
        let second = Task { await loader.posterURL(title: "Film", mediaType: .movie) }
        try await Task.sleep(for: .milliseconds(80))

        let key = try #require(TitleSearchKey.make(title: "Film", mediaType: .movie, year: nil))
        try await enrichment.store(
            TMDBLoaderBed.details(1, poster: "https://image.tmdb.org/t/p/w500/p.jpg", year: 2020), searchKey: key
        )
        gateContinuation.finish()
        _ = await first.value
        let cached = await second.value
        #expect(cached == "https://image.tmdb.org/t/p/w500/p.jpg")

        let report = try #require(await probe.flush())
        #expect(report.counts[.throttle] == 1)
        #expect(report.counts[.enrichmentCache] == 1)
        let cacheP50 = try #require(report.p50Milliseconds[.enrichmentCache])
        let throttleP50 = try #require(report.p50Milliseconds[.throttle])
        #expect(throttleP50 >= 50)
        #expect(cacheP50 < 40)
    }
}

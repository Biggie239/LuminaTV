import Foundation
import IPTVSync
import Testing
@testable import IPTVMetadata

/// B-714: Der Produktionsdefault ist 6 gleichzeitige Nachschläge. Eigene Datei, damit
/// `CardArtworkLoaderTests` unter dem Längen-Gate bleibt.
@Suite struct CardArtworkLoaderDefaultLimitTests {
    /// Hält beliebig viele Aufrufer, bis `open()` alle auf einmal durchlässt.
    /// Ein `AsyncStream` reicht hier nicht: der hat nur einen Abnehmer, dieser Test
    /// blockiert sechs Suchen gleichzeitig im Netzpfad.
    private actor ReleaseGate {
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var isOpen = false

        func wait() async {
            if isOpen { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func open() {
            isOpen = true
            let pending = waiters
            waiters.removeAll()
            for waiter in pending { waiter.resume() }
        }
    }

    @Test func defaultLimitAllowsSixConcurrentLookups() async throws {
        let gate = ReleaseGate()
        let router = TMDBRoutedTransport()
        router.route("/3/search/movie") { _ in
            await gate.wait()
            return TMDBTransport.Response(
                statusCode: 200, data: Data(TMDBLoaderBed.search(TMDBLoaderBed.searchHit(603, "The Matrix")).utf8)
            )
        }
        // Kein explizites Limit — der Default ist der Gegenstand.
        let (store, _) = try TMDBStoreFixture.makeStore()
        let loader = CardArtworkLoader(store: store, makeAccess: { TMDBLoaderBed.access(router) })

        let inflight = (1...6).map { index in
            Task { await loader.posterURL(title: "Titel \(index)", mediaType: .movie) }
        }

        let sixReached = await waitUntil("sechs Suchen im Netzpfad") {
            router.urls.count >= 6
        }
        #expect(sixReached)
        #expect(router.urls.count == 6)
        #expect(await loader.pendingWaiterCountForTesting == 0)

        let seventh = Task { await loader.posterURL(title: "Titel 7", mediaType: .movie) }
        let seventhQueued = await waitUntil("siebte Suche steht an der Drossel") {
            await loader.pendingWaiterCountForTesting >= 1
        }
        #expect(seventhQueued)
        #expect(router.urls.count == 6)
        #expect(await loader.pendingWaiterCountForTesting == 1)

        // Auch nach fehlgeschlagenen Erwartungen: sonst bleiben die Suchen am Tor.
        await gate.open()
        for task in inflight { _ = await task.value }
        _ = await seventh.value
        #expect(router.urls.count == 7)
        #expect(await loader.pendingWaiterCountForTesting == 0)
    }

    /// Begrenztes Warten statt offener Schleife oder festem Schlaf: Bei Rückschritt
    /// des Defaults oder langsamer Maschine endet der Test mit einer Aussage,
    /// nicht im Suite-Wächter.
    private func waitUntil(
        _ expectation: String,
        timeout: Duration = .seconds(2),
        condition: () async -> Bool
    ) async -> Bool {
        let started = ContinuousClock.now
        while await !condition() {
            if started.duration(to: .now) > timeout {
                Issue.record("Zeit abgelaufen: \(expectation)")
                return false
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }
}

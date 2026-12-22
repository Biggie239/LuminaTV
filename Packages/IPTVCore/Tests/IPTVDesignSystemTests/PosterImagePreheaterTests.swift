import CoreGraphics
import Foundation
import Testing
@testable import IPTVDesignSystem

@Suite struct PosterImagePreheaterTests {
    static let validPNG = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    )!

    @MainActor
    @Test func successfulPrefetchIsSynchronouslyAvailableToTheViewCache() async throws {
        let url = try #require(URL(string: "https://example.com/prefetch-\(UUID()).png"))
        let loader = PosterImagePreheater { _ in Self.validPNG }

        let result = await loader.prefetch(
            url: url,
            targetSize: CGSize(width: 100, height: 150),
            displayScale: 2
        )

        #expect(result == .loaded(fromDisk: false))
        #expect(PosterImageCache.shared.image(
            for: url,
            targetSize: CGSize(width: 100, height: 150),
            displayScale: 2
        ) != nil)
    }

    @MainActor
    @Test func concurrentRequestsForTheSameImageShareOneByteLoad() async throws {
        let counter = ByteLoadCounter(data: Self.validPNG)
        let url = try #require(URL(string: "https://example.com/single-flight-\(UUID()).png"))
        let loader = PosterImagePreheater { url in try await counter.load(url) }

        async let first = loader.prefetch(
            url: url, targetSize: CGSize(width: 100, height: 150), displayScale: 2
        )
        async let second = loader.prefetch(
            url: url, targetSize: CGSize(width: 100, height: 150), displayScale: 2
        )

        #expect(await [first, second] == [.loaded(fromDisk: false), .loaded(fromDisk: false)])
        #expect(await counter.count == 1)
    }

    @MainActor
    @Test func terminalFailureIsMemoizedForTheImmediatePresentation() async throws {
        let counter = ByteLoadCounter(error: URLError(.notConnectedToInternet))
        let url = try #require(URL(string: "https://example.com/failure-\(UUID()).png"))
        let loader = PosterImagePreheater(failureLifetime: .seconds(30)) { url in
            try await counter.load(url)
        }

        let first = await loader.prefetch(
            url: url, targetSize: CGSize(width: 100, height: 150), displayScale: 2
        )
        let second = await loader.prefetch(
            url: url, targetSize: CGSize(width: 100, height: 150), displayScale: 2
        )

        #expect(first == .terminalFailure(.transient))
        #expect(second == .terminalFailure(.transient))
        #expect(await counter.count == 1)
    }

    @MainActor
    @Test func concurrentSizesForTheSameAddressShareOneDownload() async throws {
        let counter = ByteLoadCounter(data: Self.validPNG)
        let url = try #require(URL(string: "https://example.com/shared-bytes-\(UUID()).png"))
        let loader = PosterImagePreheater { url in try await counter.load(url) }

        async let card = loader.prefetch(
            url: url, targetSize: CGSize(width: 100, height: 150), displayScale: 2
        )
        async let hero = loader.prefetch(
            url: url, targetSize: CGSize(width: 1_000, height: 600), displayScale: 2
        )

        #expect(await [card, hero] == [.loaded(fromDisk: false), .loaded(fromDisk: false)])
        #expect(await counter.count == 1)
    }

    @MainActor
    @Test func lifecycleCancellationIsNotRememberedAsAnImageFailure() async throws {
        let counter = ByteLoadCounter(data: Self.validPNG, delay: .milliseconds(40))
        let url = try #require(URL(string: "https://example.com/cancelled-\(UUID()).png"))
        let loader = PosterImagePreheater { url in try await counter.load(url) }

        let cancelledLoad = Task {
            await loader.prefetch(
                url: url, targetSize: CGSize(width: 100, height: 150), displayScale: 2
            )
        }
        await Task.yield()
        cancelledLoad.cancel()

        #expect(await cancelledLoad.value == .cancelled)
        #expect(await loader.prefetch(
            url: url, targetSize: CGSize(width: 100, height: 150), displayScale: 2
        ) == .loaded(fromDisk: false))
        #expect(await counter.count >= 1)
    }

    @MainActor
    @Test func aCancelledFlightIsNotHandedToTheNextRequester() async throws {
        let counter = ByteLoadCounter(data: Self.validPNG, delay: .milliseconds(40))
        let url = try #require(URL(string: "https://example.com/abandoned-\(UUID()).png"))
        let loader = PosterImagePreheater { url in try await counter.load(url) }

        let cancelledLoad = Task {
            await loader.prefetch(
                url: url, targetSize: CGSize(width: 100, height: 150), displayScale: 2
            )
        }
        await Task.yield()
        // Der Abbruch trägt den Flug erst nachgelagert aus. Genau in diesem Fenster fragt der
        // nächste Aufrufer dieselbe Adresse an — er darf keinen fremden Abbruch erben.
        cancelledLoad.cancel()
        let second = await loader.prefetch(
            url: url, targetSize: CGSize(width: 100, height: 150), displayScale: 2
        )

        // Der abgebrochene Flug erreicht den Lader je nach Ablaufreihenfolge gar nicht mehr —
        // deshalb zählt hier nicht die Anzahl der Abrufe, sondern wessen Abbruch wem gehört.
        #expect(second == .loaded(fromDisk: false))
        #expect(await cancelledLoad.value == .cancelled)
    }

    @MainActor
    @Test func terminalFailureSuppressesImmediateRetryAtAnotherSize() async throws {
        let counter = ByteLoadCounter(error: URLError(.cannotConnectToHost))
        let url = try #require(URL(string: "https://example.com/failed-all-sizes-\(UUID()).png"))
        let loader = PosterImagePreheater(failureLifetime: .seconds(30)) { url in
            try await counter.load(url)
        }

        #expect(await loader.prefetch(
            url: url, targetSize: CGSize(width: 100, height: 150), displayScale: 2
        ) == .terminalFailure(.transient))
        #expect(await loader.prefetch(
            url: url, targetSize: CGSize(width: 1_000, height: 600), displayScale: 2
        ) == .terminalFailure(.transient))
        #expect(await counter.count == 1)
    }

    @MainActor
    @Test func hangingByteLoadTimesOutAsARememberedFailure() async throws {
        let counter = ByteLoadCounter(data: Self.validPNG, delay: .seconds(30))
        let url = try #require(URL(string: "https://example.com/timeout-\(UUID()).png"))
        let loader = PosterImagePreheater(
            failureLifetime: .seconds(30),
            byteLoadTimeout: .milliseconds(40)
        ) { url in
            try await counter.load(url)
        }

        let first = await loader.prefetch(
            url: url, targetSize: CGSize(width: 100, height: 150), displayScale: 2
        )
        let second = await loader.prefetch(
            url: url, targetSize: CGSize(width: 100, height: 150), displayScale: 2
        )

        #expect(first == .terminalFailure(.transient))
        #expect(second == .terminalFailure(.transient))
        #expect(await counter.count == 1)
    }

    @MainActor
    @Test func timedOutByteLoadReleasesItsSlotForAnotherImage() async throws {
        let hanging = ByteLoadCounter(data: Self.validPNG, delay: .seconds(30))
        let ready = ByteLoadCounter(data: Self.validPNG)
        let hangURL = try #require(URL(string: "https://example.com/slot-hang-\(UUID()).png"))
        let readyURL = try #require(URL(string: "https://example.com/slot-ready-\(UUID()).png"))
        let loader = PosterImagePreheater(byteLoadTimeout: .milliseconds(40)) { url in
            if url == hangURL {
                try await hanging.load(url)
            } else {
                try await ready.load(url)
            }
        }

        #expect(await loader.prefetch(
            url: hangURL, targetSize: CGSize(width: 100, height: 150), displayScale: 2
        ) == .terminalFailure(.transient))
        #expect(await loader.prefetch(
            url: readyURL, targetSize: CGSize(width: 100, height: 150), displayScale: 2
        ) == .loaded(fromDisk: false))
        #expect(await hanging.count == 1)
        #expect(await ready.count == 1)
    }

    @MainActor
    @Test func cancelledQueuedFlightDoesNotOccupyASlot() async throws {
        let parked = ParkedByteLoader(data: Self.validPNG)
        let ready = ByteLoadCounter(data: Self.validPNG)
        let hangURL = try #require(URL(string: "https://example.com/held-\(UUID()).png"))
        let queued = try #require(URL(string: "https://example.com/queued-\(UUID()).png"))
        let next = try #require(URL(string: "https://example.com/next-\(UUID()).png"))
        let loader = PosterImagePreheater(
            byteLoadTimeout: .seconds(30),
            byteLoadLimit: 1
        ) { url in
            if url == hangURL {
                try await parked.load()
            } else {
                try await ready.load(url)
            }
        }

        let heldLoad = Task {
            await loader.prefetch(
                url: hangURL, targetSize: CGSize(width: 100, height: 150), displayScale: 2
            )
        }
        try await Task.sleep(for: .milliseconds(20))
        #expect(await parked.started == 1)

        let queuedLoad = Task {
            await loader.prefetch(
                url: queued, targetSize: CGSize(width: 100, height: 150), displayScale: 2
            )
        }
        try await Task.sleep(for: .milliseconds(20))
        queuedLoad.cancel()
        try await Task.sleep(for: .milliseconds(40))
        #expect(await ready.count == 0)

        await parked.release()
        #expect(await heldLoad.value == .loaded(fromDisk: false))
        #expect(await queuedLoad.value == .cancelled)
        #expect(await ready.count == 0)
        #expect(await loader.prefetch(
            url: next, targetSize: CGSize(width: 100, height: 150), displayScale: 2
        ) == .loaded(fromDisk: false))
        #expect(await parked.started == 1)
        #expect(await ready.count == 1)
    }

    @MainActor
    @Test func cancellingAQueuedFlightAtReleaseTimeKeepsTheSlotAccountable() async throws {
        let parked = ParkedByteLoader(data: Self.validPNG)
        let hangURL = try #require(URL(string: "https://example.com/gate-held-\(UUID()).png"))
        let queued = try #require(URL(string: "https://example.com/gate-queued-\(UUID()).png"))
        let next = try #require(URL(string: "https://example.com/gate-next-\(UUID()).png"))
        let loader = PosterImagePreheater(byteLoadTimeout: .seconds(30), byteLoadLimit: 1) { url in
            guard url == hangURL else { return Self.validPNG }
            return try await parked.load()
        }

        let heldLoad = Task {
            await loader.prefetch(
                url: hangURL, targetSize: CGSize(width: 100, height: 150), displayScale: 2
            )
        }
        try await Task.sleep(for: .milliseconds(20))
        let queuedLoad = Task {
            await loader.prefetch(
                url: queued, targetSize: CGSize(width: 100, height: 150), displayScale: 2
            )
        }
        try await Task.sleep(for: .milliseconds(20))
        // Freigabe und Abbruch praktisch gleichzeitig: Ob der Wartende den Platz noch erbt, hängt
        // an der Reihenfolge — er muss danach aber genau einmal zur Verfügung stehen.
        await parked.release()
        queuedLoad.cancel()

        #expect(await heldLoad.value == .loaded(fromDisk: false))
        _ = await queuedLoad.value
        #expect(await loader.prefetch(
            url: next, targetSize: CGSize(width: 100, height: 150), displayScale: 2
        ) == .loaded(fromDisk: false))
    }

    @MainActor
    @Test func noMoreThanSixDistinctByteLoadsRunAtOnce() async {
        let counter = ConcurrentByteLoadCounter(data: Self.validPNG)
        let loader = PosterImagePreheater { url in try await counter.load(url) }

        await withTaskGroup(of: PosterImagePrefetchResult.self) { group in
            for index in 0..<8 {
                let url = URL(string: "https://example.com/limited-\(index)-\(UUID()).png")!
                group.addTask {
                    await loader.prefetch(
                        url: url, targetSize: CGSize(width: 100, height: 150), displayScale: 2
                    )
                }
            }
            for await result in group { #expect(result == .loaded(fromDisk: false)) }
        }

        #expect(await counter.maximumConcurrentLoads == 6)
    }
}

/// Geteilt mit `PosterImagePreheaterDiskTests` — derselbe Typ, nur zwei Dateien.
actor ByteLoadCounter {
    private(set) var count = 0
    private let data: Data?
    private let error: (any Error)?
    private let delay: Duration?

    init(data: Data, delay: Duration? = nil) {
        self.data = data
        error = nil
        self.delay = delay
    }

    init(error: any Error) {
        data = nil
        self.error = error
        delay = nil
    }

    func load(_ url: URL) async throws -> Data {
        count += 1
        if let delay { try await Task.sleep(for: delay) }
        await Task.yield()
        if let error { throw error }
        return data ?? Data()
    }
}

private actor ParkedByteLoader {
    private(set) var started = 0
    private var parked: CheckedContinuation<Void, any Error>?
    private let data: Data

    init(data: Data) { self.data = data }

    func load() async throws -> Data {
        started += 1
        try await withCheckedThrowingContinuation { parked = $0 }
        return data
    }

    func release() {
        parked?.resume()
        parked = nil
    }
}

private actor ConcurrentByteLoadCounter {
    private(set) var maximumConcurrentLoads = 0
    private var activeLoads = 0
    private let data: Data

    init(data: Data) { self.data = data }

    func load(_ url: URL) async throws -> Data {
        activeLoads += 1
        maximumConcurrentLoads = max(maximumConcurrentLoads, activeLoads)
        try await Task.sleep(for: .milliseconds(40))
        activeLoads -= 1
        return data
    }
}

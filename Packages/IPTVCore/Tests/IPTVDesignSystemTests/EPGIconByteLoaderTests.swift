import Foundation
import Testing
@testable import IPTVDesignSystem

/// B-904 PR 2: der gehärtete Lader der EPG-Icons (Grenzliste §5 Nr. 11–14, Nachtrag A6).
@Suite struct EPGIconByteLoaderTests {
    @Test(arguments: [
        "file:///etc/passwd", "https://epg.example/a.png?token=1", "https://epg.example/a.png#x",
        "https://nutzer:pw@epg.example/a.png", "ftp://epg.example/a.png",
        "https://epg.example/" + String(repeating: "a", count: 600) + ".png",
    ])
    func anUncleanAddressNeverReachesTheTransport(_ raw: String) async throws {
        let net = IconTestNet()
        let loader = EPGIconByteLoader(transport: { try await net.load($0) })
        let url = try #require(URL(string: raw))
        await #expect(throws: EPGIconByteLoader.Failure.uncleanAddress) { try await loader.load(url) }
        #expect(await net.total == 0)
    }

    @Test func aCleanAddressIsLoaded() async throws {
        let net = IconTestNet()
        let url = try #require(URL(string: "https://epg.example/\(UUID()).png"))
        await net.set(url, IconFixture.smallLogo)
        let loader = EPGIconByteLoader(transport: { try await net.load($0) })
        #expect(try await loader.load(url) == IconFixture.smallLogo)
    }

    // MARK: Platte nur nach erfolgreichem Entpacken

    @Test func onlyDecodableBytesReachTheDisk() async throws {
        let disk = PosterDiskStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("icon-load-\(UUID())"))
        let net = IconTestNet()
        let good = try #require(URL(string: "https://epg.example/gut-\(UUID()).png"))
        let broken = try #require(URL(string: "https://epg.example/kaputt-\(UUID()).png"))
        await net.set(good, IconFixture.smallLogo)
        // Lesbarer, zulässiger Bildkopf, aber abgeschnittener Inhalt.
        await net.set(broken, IconFixture.smallLogo.prefix(40))
        let loader = EPGIconByteLoader(transport: { try await net.load($0) }, diskStore: disk)

        _ = try await loader.load(good)
        _ = try? await loader.load(broken)
        #expect(await disk.data(for: good) == IconFixture.smallLogo)
        #expect(await disk.data(for: broken) == nil)
    }

    // MARK: Quellabmessungen

    @Test func anOversizedImageIsRejectedBeforeDecoding() async throws {
        let net = IconTestNet()
        let url = try #require(URL(string: "https://epg.example/\(UUID()).png"))
        let side = EPGIconByteLoader.maxSourcePixelSide + 1
        let oversized: Data = try #require(ChannelLogoTestImages.png(width: side, height: 4, fill: TestRGB(0, 0, 0), coverage: 1))
        await net.set(url, oversized)
        let loader = EPGIconByteLoader(transport: { try await net.load($0) })
        await #expect(throws: EPGIconByteLoader.Failure.oversizedImage) { try await loader.load(url) }
    }

    @Test func theSideLimitIsInclusive() throws {
        let side = EPGIconByteLoader.maxSourcePixelSide
        let atLimit = try #require(ChannelLogoTestImages.png(width: 4, height: side, fill: TestRGB(0, 0, 0), coverage: 1))
        let beyond = try #require(ChannelLogoTestImages.png(width: 4, height: side + 1, fill: TestRGB(0, 0, 0), coverage: 1))
        #expect(EPGIconByteLoader.hasAcceptableDimensions(atLimit))
        #expect(!EPGIconByteLoader.hasAcceptableDimensions(beyond))
    }

    @Test func bytesWithoutReadableDimensionsAreRejected() {
        #expect(!EPGIconByteLoader.hasAcceptableDimensions(Data("<html>404</html>".utf8)))
        #expect(!EPGIconByteLoader.hasAcceptableDimensions(Data()))
    }

    // MARK: Deckel (Nr. 12)

    @Test func theCapStopsAtTheFirstByteBeyondIt() async {
        let pulled = IconPullCounter()
        await #expect(throws: EPGIconByteLoader.Failure.tooLarge) {
            try await EPGIconSessionTransport.collect(
                IconCountingBytes(total: 1_000, pulled: pulled), expectedLength: -1, limit: 10
            )
        }
        #expect(await pulled.count == 11)
    }

    @Test func exactlyTheCapPasses() async throws {
        let pulled = IconPullCounter()
        let data = try await EPGIconSessionTransport.collect(
            IconCountingBytes(total: 10, pulled: pulled), expectedLength: 10, limit: 10
        )
        #expect(data.count == 10)
    }

    @Test func anAnnouncedOversizeIsNeverRead() async {
        let pulled = IconPullCounter()
        await #expect(throws: EPGIconByteLoader.Failure.tooLarge) {
            try await EPGIconSessionTransport.collect(
                IconCountingBytes(total: 20, pulled: pulled), expectedLength: 11, limit: 10
            )
        }
        #expect(await pulled.count == 0)
    }

    @Test func theCapIsFourMegabytes() {
        #expect(EPGIconByteLoader.maxBytes == 4 * 1024 * 1024)
    }

    // MARK: Antwortstatus

    @Test(arguments: [200, 204, 299])
    func successfulStatusesPass(_ status: Int) throws {
        try EPGIconSessionTransport.check(try Self.response(status))
    }

    /// Auch der Rumpf einer nicht verfolgten Weiterleitung ist nie das Bild.
    @Test(arguments: [301, 302, 304, 404, 500])
    func otherStatusesAreRejected(_ status: Int) throws {
        let response = try Self.response(status)
        #expect(throws: EPGIconByteLoader.Failure.badStatus) { try EPGIconSessionTransport.check(response) }
    }

    @Test func aNonHTTPResponseIsRejected() throws {
        let url = try #require(URL(string: "https://epg.example/a.png"))
        let response = URLResponse(url: url, mimeType: "image/png", expectedContentLength: 1, textEncodingName: nil)
        #expect(throws: EPGIconByteLoader.Failure.badStatus) { try EPGIconSessionTransport.check(response) }
    }

    static func response(_ status: Int) throws -> HTTPURLResponse {
        let url = try #require(URL(string: "https://epg.example/a.png"))
        return try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
    }

    // MARK: Weiterleitung (Nr. 14)

    @Test(arguments: [
        "file:///etc/passwd", "https://epg.example/a.png?token=1", "https://nutzer:pw@epg.example/a.png",
        "https://epg.example/a.png#x",
    ])
    func aRedirectToAnUncleanTargetIsNotFollowed(_ raw: String) throws {
        let request = URLRequest(url: try #require(URL(string: raw)))
        #expect(EPGIconRedirectGuard.allowed(request) == nil)
    }

    @Test func aRedirectToACleanTargetIsFollowed() throws {
        let request = URLRequest(url: try #require(URL(string: "https://cdn.example/logo.png")))
        #expect(EPGIconRedirectGuard.allowed(request) == request)
    }

    @Test func theDelegatePassesTheDecisionOn() throws {
        let guardDelegate = EPGIconRedirectGuard()
        let session = URLSession(configuration: .ephemeral)
        let source = try #require(URL(string: "https://epg.example/a.png"))
        let task = session.dataTask(with: source)
        let response = try Self.response(302)
        let decided = DecisionBox()
        guardDelegate.urlSession(
            session, task: task, willPerformHTTPRedirection: response,
            newRequest: URLRequest(url: try #require(URL(string: "file:///etc/passwd")))
        ) { decided.set($0) }
        #expect(decided.wasCalled)
        #expect(decided.request == nil)
        task.cancel()
        session.invalidateAndCancel()
    }

    final class DecisionBox: @unchecked Sendable {
        private let lock = NSLock()
        private var called = false
        private var value: URLRequest?
        func set(_ request: URLRequest?) { lock.withLock { called = true; value = request } }
        var wasCalled: Bool { lock.withLock { called } }
        var request: URLRequest? { lock.withLock { value } }
    }

    // MARK: Cookies und Cache (Nr. 13)

    @Test func theSessionIsEphemeralWithoutCookiesCacheOrCredentials() {
        let configuration = EPGIconSessionTransport.hardenedConfiguration()
        #expect(configuration.httpCookieStorage == nil)
        #expect(!configuration.httpShouldSetCookies)
        #expect(configuration.httpCookieAcceptPolicy == .never)
        #expect(configuration.urlCache == nil)
        #expect(configuration.urlCredentialStorage == nil)
    }
}

/// Zählt, wie viele Bytes gezogen wurden.
struct IconCountingBytes: AsyncSequence {
    typealias Element = UInt8
    let total: Int
    let pulled: IconPullCounter

    func makeAsyncIterator() -> IconCountingIterator {
        IconCountingIterator(remaining: total, pulled: pulled)
    }
}

struct IconCountingIterator: AsyncIteratorProtocol {
    var remaining: Int
    let pulled: IconPullCounter

    mutating func next() async -> UInt8? {
        guard remaining > 0 else { return nil }
        remaining -= 1
        await pulled.increment()
        return 0xFF
    }
}

actor IconPullCounter {
    private(set) var count = 0
    func increment() { count += 1 }
}

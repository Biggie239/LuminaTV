import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import IPTVDesignSystem

/// B-882: Größenprüfung mit Sitzungs-Merkliste; Platte und Netz sind injiziert.
@Suite("PosterImagePreheater — Quellgröße (B-882)")
struct PosterImagePreheaterSourceSizeTests {
    private actor Counter {
        private(set) var calls = 0
        let data: Data
        init(data: Data) { self.data = data }
        func load() -> Data { calls += 1; return data }
    }

    private static func png(width: Int, height: Int) -> Data {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let image = context.makeImage()!
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return output as Data
    }

    private static func url(_ name: String) -> URL {
        URL(string: "https://example.com/\(name)-\(UUID()).png")!
    }

    @MainActor
    @Test func networkResultIsRememberedAndSecondCallNeedsNoNetwork() async {
        let counter = Counter(data: Self.png(width: 500, height: 750))
        let loader = PosterImagePreheater { _ in await counter.load() }
        let url = Self.url("gross")

        let first = await loader.sourcePixelSize(for: url, allowNetwork: true)
        let second = await loader.sourcePixelSize(for: url, allowNetwork: false)

        #expect(first == CGSize(width: 500, height: 750))
        #expect(second == first)
        #expect(await counter.calls == 1)
    }

    @MainActor
    @Test func tooSmallSizeIsRememberedToo() async {
        let counter = Counter(data: Self.png(width: 200, height: 300))
        let loader = PosterImagePreheater { _ in await counter.load() }
        let url = Self.url("klein")

        let first = await loader.sourcePixelSize(for: url, allowNetwork: true)
        let second = await loader.sourcePixelSize(for: url, allowNetwork: true)

        #expect(first?.width == 200)
        #expect(second?.width == 200)
        #expect(await counter.calls == 1)
        #expect(PosterStageDecision.eligibility(sourcePixelWidth: Int(first?.width ?? 0)) == .tooSmall)
    }

    @MainActor
    @Test func withoutNetworkPermissionNothingIsLoaded() async {
        let counter = Counter(data: Self.png(width: 500, height: 750))
        let loader = PosterImagePreheater { _ in await counter.load() }

        let size = await loader.sourcePixelSize(for: Self.url("kein-netz"), allowNetwork: false)

        #expect(size == nil)
        #expect(await counter.calls == 0)
    }

    @MainActor
    @Test func diskHeaderIsReadWithoutNetwork() async throws {
        let root = URL.temporaryDirectory.appending(path: "b882-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PosterDiskStore(root: root)
        let url = Self.url("platte")
        await store.store(Self.png(width: 640, height: 960), for: url)
        let counter = Counter(data: Data())
        let loader = PosterImagePreheater(byteLoader: { _ in await counter.load() }, diskStore: store)

        let size = await loader.sourcePixelSize(for: url, allowNetwork: false)

        #expect(size == CGSize(width: 640, height: 960))
        #expect(await counter.calls == 0)
    }

    @MainActor
    @Test func undecodableBytesGiveNilAndAreNotAskedAgain() async {
        let counter = Counter(data: Data("keine Grafik".utf8))
        let loader = PosterImagePreheater(failureLifetime: .seconds(30)) { _ in await counter.load() }
        let url = Self.url("kaputt")

        #expect(await loader.sourcePixelSize(for: url, allowNetwork: true) == nil)
        #expect(await loader.sourcePixelSize(for: url, allowNetwork: true) == nil)
        #expect(await counter.calls == 1)
    }
}

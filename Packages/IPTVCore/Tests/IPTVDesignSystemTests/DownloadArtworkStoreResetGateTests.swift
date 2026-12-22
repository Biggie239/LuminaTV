import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import IPTVModels
@testable import IPTVDesignSystem

/// Der Download-Bildspeicher schreibt in genau das Verzeichnis, das der Reset löscht (B-728).
///
/// Still verzichten, wie `PosterDiskStore`: Ein werfender Bild-Cache wäre eine
/// Vertragsänderung ohne Nutzen.
@Suite struct DownloadArtworkStoreResetGateTests {
    private static func samplePNG() -> Data {
        let context = CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.4, green: 0.2, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let image = context.makeImage()!
        let target = NSMutableData()
        let destination = CGImageDestinationCreateWithData(
            target, UTType.png.identifier as CFString, 1, nil
        )!
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return target as Data
    }

    private func makeRoot() -> URL {
        URL.temporaryDirectory.appending(path: "artwork-reset-\(UUID().uuidString)")
    }

    @Test func storeWritesNothingWhileAResetIsRunning() async {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DownloadArtworkStore(root: root, loadBytes: { _ in Self.samplePNG() })
        let gate = ActivityQuiesce()
        gate.engage()
        let rowID = UUID()

        await ActivityQuiesce.$current.withValue(gate) {
            await store.storeIfMissing(
                rowID: rowID, from: URL(string: "https://image.example/nach-dem-reset.png")!
            )
            #expect(await store.imageURL(rowID: rowID) == nil)
        }
    }

    @Test func theSameCallWritesWhenNoResetIsRunning() async {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DownloadArtworkStore(root: root, loadBytes: { _ in Self.samplePNG() })
        let rowID = UUID()

        await ActivityQuiesce.$current.withValue(ActivityQuiesce()) {
            await store.storeIfMissing(
                rowID: rowID, from: URL(string: "https://image.example/vor-dem-reset.png")!
            )
            #expect(await store.imageURL(rowID: rowID) != nil)
        }
    }
}

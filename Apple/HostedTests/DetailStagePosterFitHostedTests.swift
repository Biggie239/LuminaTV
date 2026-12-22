import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
import IPTVModels
@testable import IPTVPlayer_iOS

#if DEBUG
extension DetailStageMeasureHostedTests {
    // MARK: - Randlos bei leicht abweichendem Format (B-1011)

    /// Einfarbiges Plakat in der gewünschten Größe als lokale Datei.
    static func posterFile(_ size: CGSize) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "format-\(UUID().uuidString).png")
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        try UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            UIColor(white: 0.36, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }.write(to: url)
        return url
    }

    /// 5:7 und 0,63:1 stehen randlos, 3:4 und 5:9 bleiben ganz zu sehen; auf dem iPad gilt dasselbe im Plakatfeld.
    @Test(arguments: [
        (CGSize(width: 500, height: 700), true), (CGSize(width: 500, height: 790), true),
        (CGSize(width: 600, height: 800), false), (CGSize(width: 500, height: 900), false)
    ], [CGFloat(393), 820])
    func aSlightlyDifferentFormatStandsEdgeToEdge(poster: (size: CGSize, fills: Bool), width: CGFloat) async throws {
        let metrics = stage(.split, CGSize(width: width, height: width == 393 ? 790 : 1_180))
        let url = try Self.posterFile(poster.size)
        defer { try? FileManager.default.removeItem(at: url) }
        var item = posterOnly
        item.posterURLString = url.absoluteString
        let isLoaded: ([String: CGRect]) -> Bool = { $0["detail.fitted"] != nil }
        let result = await render(width: width, height: metrics.headHeight + 300, settle: 75, until: isLoaded) {
            head(metrics: metrics, item: item)
        }
        let fitted = try #require(result.frames["detail.fitted"])
        let area = width == 393 ? CGSize(width: 393, height: 393 * 1.5) : try #require(result.frames["detail.poster"]).size
        let isFull = approx(fitted.width, area.width, result.pixel) && approx(fitted.height, area.height, result.pixel)
        #expect(isFull == poster.fills, "\(poster.size): \(fitted) in \(area)")
        #expect((result.frames["detail.backdrop"] == nil) == poster.fills)
        #expect(fitted.width <= area.width + result.pixel && fitted.height <= area.height + result.pixel, "nie über die Fläche")
    }
}
#endif

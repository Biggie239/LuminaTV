import CoreGraphics
import Foundation
import Testing
@testable import IPTVDesignSystem

/// B-823: Formatfüllende Bilder (`.fill`) brauchen auf BEIDEN Achsen die
/// Gerätepixel der Fläche. Die längste-Kante-Regel der Poster reicht dafür nicht.
@Suite("PosterFillDecode")
@MainActor
struct PosterFillDecodeTests {
    private func png(_ width: Int, _ height: Int) throws -> Data {
        try #require(PosterImageCacheTests.makePNGData(width: width, height: height))
    }

    @Test("16:9-Quelle in hochformatiger Hero-Fläche erreicht beide Achsen")
    func wideSourceInTallHeroReachesBothAxes() throws {
        // 393 × 546 pt @3x
        let fill = CGSize(width: 1179, height: 1638)
        let decoded = try #require(
            decodePosterImage(data: try png(3200, 1800), maxPixelSize: 1638, fillPixels: fill)
        )
        #expect(decoded.cgImage.height >= 1638)
        #expect(decoded.cgImage.width >= 1179)
        #expect(decoded.sourcePixelSize == CGSize(width: 3200, height: 1800))
    }

    @Test("Gegenprobe: ohne Fill bleibt die Kante bei maxPixelSize (Höhe zu klein)")
    func withoutFillBehaviourIsUnchanged() throws {
        let decoded = try #require(decodePosterImage(data: try png(3200, 1800), maxPixelSize: 1638))
        #expect(max(decoded.cgImage.width, decoded.cgImage.height) == 1638)
        #expect(decoded.cgImage.height < 1638)
        #expect(decoded.sourcePixelSize == nil)
    }

    @Test("2:3-Foto im 66-pt-Kreis @3x erreicht beide Achsen")
    func portraitCastPhotoReachesBothAxes() throws {
        let fill = CGSize(width: 198, height: 198)
        let decoded = try #require(
            decodePosterImage(data: try png(1000, 1500), maxPixelSize: 198, fillPixels: fill)
        )
        #expect(decoded.cgImage.width >= 198)
        #expect(decoded.cgImage.height >= 198)
        #expect(max(decoded.cgImage.width, decoded.cgImage.height) <= 300)
    }

    @Test("Die Decode-Kante überschreitet nie die Quelle")
    func edgeNeverExceedsSource() {
        let edge = posterFillDecodeEdge(
            source: CGSize(width: 400, height: 225), fillPixels: CGSize(width: 1179, height: 1638)
        )
        #expect(edge == 400)
    }

    @Test("Der Cache bedient Fill nur mit bekannten Quellabmessungen und ausreichender Kante")
    func cacheJudgesFillRequestsBySurface() throws {
        let url = URL(string: "https://image.example/fill-\(UUID().uuidString).jpg")!
        let small = CGSize(width: 1179, height: 1638)
        let decoded = try #require(
            decodePosterImage(data: try png(3200, 1800), maxPixelSize: 1, fillPixels: small)
        )
        PosterImageCache.shared.store(
            decoded.cgImage, for: url, requestedPixelSize: 1638,
            sourcePixelSize: decoded.sourcePixelSize
        )
        #expect(PosterImageCache.shared.image(for: url, fillPixels: small) != nil)
        // Fenstervergrößerung: größere Fläche -> höhere Qualität nötig -> Miss.
        #expect(PosterImageCache.shared.image(for: url, fillPixels: CGSize(width: 2000, height: 2400)) == nil)
    }

    @Test("Ohne Quellabmessungen (Nicht-Fill-Eintrag) ist eine Fill-Anfrage ein Miss, bis sie nachgetragen sind")
    func entryWithoutSourceIsAMissForFill() throws {
        let url = URL(string: "https://image.example/nofill-\(UUID().uuidString).jpg")!
        let fill = CGSize(width: 600, height: 400)
        let decoded = try #require(decodePosterImage(data: try png(1200, 800), maxPixelSize: 1200))
        PosterImageCache.shared.store(decoded.cgImage, for: url, requestedPixelSize: 1200)
        #expect(PosterImageCache.shared.image(for: url, minimumPixelSize: 1200) != nil)
        #expect(PosterImageCache.shared.image(for: url, fillPixels: fill) == nil)
        // Fill-Dekodierung derselben Adresse trägt die Quelle nach, ohne das größere Bild zu verlieren.
        let again = try #require(decodePosterImage(data: try png(1200, 800), maxPixelSize: 600, fillPixels: fill))
        PosterImageCache.shared.store(
            again.cgImage, for: url, requestedPixelSize: 600, sourcePixelSize: again.sourcePixelSize
        )
        #expect(PosterImageCache.shared.image(for: url, fillPixels: fill) != nil)
        #expect(PosterImageCache.shared.image(for: url, minimumPixelSize: 1200) != nil)
    }

    /// Eine Querkarte (491 × 276 pt) mit 2,4:1-Szenenbild braucht gefüllt rund
    /// 662 × 276 Pixel. Das Vorwärmen muss **denselben Auftrag** bestellen wie die Karte
    /// (`fillsTarget`), sonst reicht der Eintrag nicht und die Karte dekodiert erneut.
    @Test("Vorwärmen mit fillsTarget liefert, was die gefüllte Karte braucht; die Kante allein nicht")
    func fillPrefetchSatisfiesTheFilledCard() async throws {
        let data = try png(1600, 670)
        let card = CGSize(width: 491, height: 276)
        let filledURL = URL(string: "https://image.example/wide-fill-\(UUID().uuidString).jpg")!
        let edgeURL = URL(string: "https://image.example/wide-edge-\(UUID().uuidString).jpg")!
        let loader = PosterImagePreheater { _ in data }

        _ = await loader.prefetch(url: filledURL, targetSize: card, displayScale: 1, fillsTarget: true)
        _ = await loader.prefetch(url: edgeURL, targetSize: card, displayScale: 1)

        // Gefüllt vorgewärmt: Die Karte findet beim Zeichnen einen ausreichenden Treffer.
        let hit = try #require(PosterImageCache.shared.image(for: filledURL, fillPixels: card))
        #expect(hit.height >= 276)
        // Breiter als die Karte selbst (491): Das Füllen verlangt die Höhe, das Bild ist 2,4:1.
        #expect(hit.width > 650)
        // Nur die längste Kante vorgewärmt (491 × 205): für die Fläche zu klein beziehungsweise ohne
        // Quellabmessungen — die Karte müsste erneut dekodieren.
        #expect(PosterImageCache.shared.image(for: edgeURL, fillPixels: card) == nil)
    }
}

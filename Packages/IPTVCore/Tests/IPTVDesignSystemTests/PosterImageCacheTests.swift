import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// B-455: Dekodierung, Speicherkosten und Cache-Regeln sind die aus dem Bildpfad extrahierbare,
/// reine Logik. Netz-Laden und Animation hängen am SwiftUI-View-Lebenszyklus und bleiben hier
/// bewusst außen vor. Dazu kommt der Speicher-Deckel-Aspekt:
/// `NSCache.countLimit` allein begrenzt nur die ANZAHL, nicht die Größe der Einträge.
@Suite("PosterImageCache")
struct PosterImageCacheTests {
    /// Minimales, valides 1x1-PNG (transparent) — reicht, um den ImageIO-Dekodierpfad ohne
    /// Fixture-Datei zu prüfen.
    private static let validPNGBase64 =
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="

    @Test("Gültige Bild-Bytes dekodieren zu einem CGImage")
    func decodesValidImageData() throws {
        let data = try #require(Data(base64Encoded: Self.validPNGBase64))
        let decoded = decodePosterImage(data: data)
        #expect(decoded != nil)
        #expect(decoded?.cgImage.width == 1)
        #expect(decoded?.cgImage.height == 1)
    }

    @Test("Kaputte/keine Bild-Bytes liefern nil statt zu crashen")
    func rejectsGarbageData() {
        let garbage = Data([0x00, 0x01, 0x02, 0x03, 0x04])
        #expect(decodePosterImage(data: garbage) == nil)
    }

    @Test("Leere Bytes liefern nil")
    func rejectsEmptyData() {
        #expect(decodePosterImage(data: Data()) == nil)
    }

    @Test("Downsampling begrenzt die längere Bildkante auf maxPixelSize")
    func downsamplesToMaxPixelSize() throws {
        let data = try #require(Self.makePNGData(width: 400, height: 600))
        let decoded = try #require(decodePosterImage(data: data, maxPixelSize: 100))
        #expect(max(decoded.cgImage.width, decoded.cgImage.height) <= 100)
        #expect(decoded.cgImage.width > 0)
        #expect(decoded.cgImage.height > 0)
    }

    @Test("Ohne maxPixelSize bleibt die Originalgröße erhalten")
    func keepsOriginalSizeWithoutMaxPixelSize() throws {
        let data = try #require(Self.makePNGData(width: 40, height: 60))
        let decoded = try #require(decodePosterImage(data: data))
        #expect(decoded.cgImage.width == 40)
        #expect(decoded.cgImage.height == 60)
    }

    @Test("Speicherkosten skalieren mit der Pixelfläche")
    func memoryCostScalesWithPixelArea() {
        #expect(decodedImageMemoryCost(width: 100, height: 100) == 100 * 100 * 4)
        #expect(decodedImageMemoryCost(width: 500, height: 750) == 500 * 750 * 4)
        #expect(decodedImageMemoryCost(width: 0, height: 100) == 0)
    }

    @Test("Ein realistisches TMDB-w500-Poster bleibt klar unter dem Cache-Deckel")
    func realisticPosterCostFitsWellUnderTheCacheLimit() {
        // TMDB liefert `w500` als ~500×750 px (siehe TMDBModels.swift) — ohne Downsampling wäre
        // das ~1,5 MB pro Bild; der Cache-Deckel (siehe unten) muss ein Vielfaches davon fassen,
        // sonst würde bereits eine Handvoll Karten ihn sprengen.
        let fullResCost = decodedImageMemoryCost(width: 500, height: 750)
        #expect(fullResCost < PosterImageCache.totalCostLimitBytes)
    }

    @MainActor
    @Test("PosterImageCache setzt einen echten Speicher-Deckel, nicht nur eine Stückzahl")
    func cacheHasATotalCostLimit() {
        #if DEBUG
        let limit = PosterImageCache.shared.totalCostLimitForTesting
        #expect(limit > 0)
        // Der tatsächlich gesetzte Deckel, nicht nur „irgendeiner" — sonst bliebe eine spätere
        // Absenkung unbemerkt.
        #expect(limit == PosterImageCache.totalCostLimitBytes)
        // Deutlich weniger als die ~600 MB, die 400 volldekodierte w500-Poster ohne Deckel belegt
        // hätten — bestätigt, dass hier tatsächlich gedeckelt wird.
        #expect(limit <= 256 * 1024 * 1024)
        #endif
    }

    /// B-786: Der Speicher-Deckel nützt nichts, wenn die Stückzahl vorher bindet. Zehn
    /// Startseiten-Reihen bringen allein 200 Plakate mit; die Grenze muss deutlich darüber liegen
    /// und zum Speicher-Deckel passen.
    @MainActor
    @Test("Die Stückzahl-Grenze wird nicht selbst zur bindenden Grenze")
    func countLimitDoesNotBindBeforeTheMemoryLimit() {
        #if DEBUG
        let countLimit = PosterImageCache.shared.countLimitForTesting
        #expect(countLimit == PosterImageCache.countLimit)
        #expect(countLimit > 200)

        // Kernaussage: Bei realistischer Plakatgröße auf iPhone/iPad (312×468 px @3x) muss der
        // SPEICHER zuerst greifen, nicht die Stückzahl — sonst wäre der angehobene Deckel wirkungslos.
        let posterCost = decodedImageMemoryCost(width: 312, height: 468)
        #expect(countLimit * posterCost > PosterImageCache.totalCostLimitBytes)
        #endif
    }

    /// B-786: Die zehn Reihen, die der neue Kategorien-Deckel im schlimmsten Fall erzeugt, müssen
    /// in den Speicher-Deckel passen — sonst verdrängt sich das Vorladen aus B-775 selbst.
    @Test("Zehn Poster-Reihen passen auf dem iPad in den Speicher-Deckel")
    func tenPosterRailsFitIntoTheMemoryLimit() {
        // B-898 R2: Plakat in der Reihe nach `GridMetrics` (iPad 820 pt @2x), nicht mehr 312×468.
        let size = GridMetrics(windowWidth: 820).posterRailCardSize
        let posterCost = decodedImageMemoryCost(
            width: Int((size.width * 2).rounded(.up)), height: Int((size.height * 2).rounded(.up))
        )
        let railCardCount = 20
        let railCount = 10

        #expect(posterCost * railCardCount * railCount < PosterImageCache.totalCostLimitBytes)
    }

    /// B-898 R2: Auf dem iPhone mit 440 pt passen sechs Reihen zu je 20 Plakaten samt der
    /// Bühnen-Reserve in den Deckel; für zehn Reihen deckelt das Vorladen (`PosterCacheBudget`).
    @Test("Sechs Poster-Reihen passen auf dem grössten iPhone samt Bühnen-Reserve in den Deckel")
    func sixPosterRailsFitOnTheLargestPhone() {
        let size = GridMetrics(windowWidth: 440).posterRailCardSize
        let posterCost = decodedImageMemoryCost(
            width: Int((size.width * 3).rounded(.up)), height: Int((size.height * 3).rounded(.up))
        )

        #expect(posterCost * 20 * 6 + PosterCacheBudget.stageReserveBytes < PosterImageCache.totalCostLimitBytes)
    }

    @MainActor
    @Test("Eine kleinere Fassung ersetzt kein bereits größeres Bild derselben Adresse")
    func smallerImageDoesNotReplaceLargerCachedVersion() throws {
        let url = try #require(URL(string: "https://example.com/poster-\(UUID().uuidString).jpg"))
        let larger = try #require(Self.makeCGImage(width: 300, height: 450))
        let smaller = try #require(Self.makeCGImage(width: 100, height: 150))

        PosterImageCache.shared.store(larger, for: url)
        PosterImageCache.shared.store(smaller, for: url)

        let cached = try #require(PosterImageCache.shared.image(for: url))
        #expect(cached.width == larger.width)
        #expect(cached.height == larger.height)
    }

    @MainActor
    @Test("Eine zu kleine Fassung gilt für eine größere Anforderung als Cache-Miss")
    func imageBelowMinimumPixelSizeIsACacheMiss() throws {
        let url = try #require(URL(string: "https://example.com/poster-\(UUID().uuidString).jpg"))
        let image = try #require(Self.makeCGImage(width: 100, height: 150))
        PosterImageCache.shared.store(image, for: url)

        #expect(PosterImageCache.shared.image(for: url, minimumPixelSize: 151) == nil)
        #expect(PosterImageCache.shared.image(for: url, minimumPixelSize: 150) != nil)
    }

    @MainActor
    @Test("Anzeigegröße und Display-Skalierung bestimmen die nötige Cache-Auflösung")
    func displayRequirementControlsCacheHit() throws {
        let url = try #require(URL(string: "https://example.com/poster-\(UUID().uuidString).jpg"))
        let image = try #require(Self.makeCGImage(width: 100, height: 150))
        PosterImageCache.shared.store(image, for: url)

        #expect(PosterImageCache.shared.image(
            for: url,
            targetSize: CGSize(width: 50, height: 75),
            displayScale: 2
        ) != nil)
        #expect(PosterImageCache.shared.image(
            for: url,
            targetSize: CGSize(width: 80, height: 100),
            displayScale: 2
        ) == nil)
    }

    @MainActor
    @Test("Die bestmögliche Quellfassung wird nach einem größeren Ladeversuch wiederverwendet")
    func bestAvailableSourceImageAvoidsRepeatedReloads() throws {
        let url = try #require(URL(string: "https://example.com/poster-\(UUID().uuidString).jpg"))
        let sourceImage = try #require(Self.makeCGImage(width: 100, height: 150))

        PosterImageCache.shared.store(sourceImage, for: url, requestedPixelSize: 300)

        #expect(PosterImageCache.shared.image(for: url, minimumPixelSize: 300) != nil)
    }

    @MainActor
    @Test("Eine kleine Cache-Fassung bleibt während des Qualitäts-Upgrades sichtbar")
    func cachedFallbackRemainsVisibleDuringQualityUpgrade() throws {
        let url = try #require(URL(string: "https://example.com/poster-\(UUID().uuidString).jpg"))
        let fallback = try #require(Self.makeCGImage(width: 100, height: 150))
        PosterImageCache.shared.store(fallback, for: url)

        var renderedImage = false
        var renderedPlaceholder = false
        let view = CachedPosterImage(
            url: url,
            targetSize: CGSize(width: 400, height: 600),
            content: { image in
                renderedImage = true
                return image
            },
            placeholder: {
                renderedPlaceholder = true
                return EmptyView()
            }
        )

        _ = view.body

        #expect(renderedImage)
        #expect(!renderedPlaceholder)
    }

    /// Erzeugt eine echte, valide PNG-Bytefolge in beliebiger Größe (reine Testhilfe, kein
    /// Produktionscode) — über CoreGraphics/ImageIO, damit `decodePosterImage` denselben Pfad wie
    /// im echten Betrieb durchläuft.
    static func makePNGData(width: Int, height: Int) -> Data? {
        guard let cgImage = makeCGImage(width: width, height: height) else { return nil }

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    private static func makeCGImage(width: Int, height: Int) -> CGImage? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

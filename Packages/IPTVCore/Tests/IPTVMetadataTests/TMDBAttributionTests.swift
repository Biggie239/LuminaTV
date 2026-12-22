import CoreImage
import Foundation
import Testing
@testable import IPTVMetadata

/// Der Quellenhinweis auf TMDB (B-902 PR 7): feste Adresse, QR-Code mit derselben Nutzlast.
@Suite struct TMDBAttributionTests {
    @Test func theAddressIsExactlyTheTMDBHomepage() {
        #expect(TMDBAttribution.urlString == "https://www.themoviedb.org")
        #expect(TMDBAttribution.url.absoluteString == "https://www.themoviedb.org")
        #expect(TMDBAttribution.url.scheme == "https")
        #expect(TMDBAttribution.url.host() == "www.themoviedb.org")
        #expect(TMDBAttribution.url.path().isEmpty)
        #expect(TMDBAttribution.url.query() == nil && TMDBAttribution.url.fragment() == nil)
    }

    @Test func theDisplayedAddressIsTheHostWithoutSchemeAndWWW() {
        #expect(TMDBAttribution.displayAddress == "themoviedb.org")
        #expect(TMDBAttribution.url.host() == "www." + TMDBAttribution.displayAddress)
    }

    /// Der QR-Inhalt passt zur Adresse: Der Code wird mit dem Core-Image-Leser wieder gelesen.
    @Test func theQRCodeCarriesExactlyTheAddress() throws {
        let image = try #require(TMDBAttribution.qrCode)
        let detector = try #require(CIDetector(
            ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
        ))

        let messages = detector.features(in: CIImage(cgImage: image))
            .compactMap { ($0 as? CIQRCodeFeature)?.messageString }

        #expect(messages == ["https://www.themoviedb.org"])
    }

    /// Einmal erzeugt: Jeder Zugriff liefert dasselbe Bild, kein neuer Render.
    @Test func theQRCodeIsGeneratedOnceAndSharp() throws {
        let first = try #require(TMDBAttribution.qrCode)
        let second = try #require(TMDBAttribution.qrCode)

        #expect(first === second)
        #expect(first.width == first.height)
        #expect(first.width % Int(TMDBAttribution.modulePixels) == 0, "Ganzzahlige Module — keine Unschärfe.")
    }
}

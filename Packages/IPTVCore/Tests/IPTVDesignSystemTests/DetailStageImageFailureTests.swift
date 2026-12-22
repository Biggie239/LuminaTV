import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// PR #755: Ein Ladefehler der großen Bildversion (`w780`) darf die Adresse der Bildkette
/// (`w500`, die auch die Karten abfragen) nicht sperren. Der Detailkopf versucht stattdessen die Originaladresse.
@Suite("DetailStageMetrics — Fehler der großen Bildversion (B-898 R5a)")
struct DetailStageImageFailureTests {
    private static let w500 = "https://image.tmdb.org/t/p/w500/abc.jpg"
    private static let w780 = "https://image.tmdb.org/t/p/w780/abc.jpg"
    private let metrics = DetailStageMetrics(arrangement: .poster, windowWidth: 393, visibleHeight: 2_000)

    @Test func aFailureOfTheEnlargedVariantIsNotReportedToTheChainButRetriesTheOriginal() throws {
        let request = try #require(metrics.imageRequest(scene: nil, poster: Self.w500))
        #expect(request.urlString == Self.w780)
        #expect(request.failureAction == .retryWithOriginal(Self.w500), "kein Eintrag im gemeinsamen Speicher")
    }

    @Test func afterTheEnlargedVariantFailedTheDetailRequestsTheOriginalAndReportsItsFailureUnderThatAddress() throws {
        let request = try #require(metrics.imageRequest(scene: nil, poster: Self.w500, enlargedFailed: [Self.w500]))
        #expect(request.urlString == Self.w500 && request.originalURLString == Self.w500)
        #expect(request.failureAction == .report(Self.w500), "scheitert auch das Original, ist es wirklich tot")
    }

    @Test func otherAddressesAreReportedAsBefore() throws {
        let provider = "https://anbieter.example/cover.jpg"
        let request = try #require(metrics.imageRequest(scene: nil, poster: provider))
        #expect(request.failureAction == .report(provider))
        let scene = try #require(DetailStageMetrics(arrangement: .scene, windowWidth: 393, visibleHeight: 852)
            .imageRequest(scene: "https://image.tmdb.org/t/p/w1280/s.jpg", poster: nil))
        #expect(scene.failureAction == .report("https://image.tmdb.org/t/p/w1280/s.jpg"))
    }

    @Test func aFailureOfOneCoverDoesNotChangeTheRequestOfAnother() throws {
        let other = "https://image.tmdb.org/t/p/w500/other.jpg"
        let request = try #require(metrics.imageRequest(scene: nil, poster: other, enlargedFailed: [Self.w500]))
        #expect(request.urlString.contains("/w780/"))
    }
}

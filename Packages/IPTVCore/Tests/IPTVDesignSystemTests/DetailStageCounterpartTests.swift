import CoreGraphics
import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// Das Gegenbild des Detailkopfs unter „Automatisch“ (B-898 R3b, Plan 3.5, Fassung 2 Punkt 4).
@Suite("DetailStageMetrics — Gegenadresse für das Vorwärmen (B-898 R3b)")
struct DetailStageCounterpartTests {
    private static let scene = "https://image.tmdb.org/t/p/w1280/szene.jpg"
    private static let poster = "https://image.tmdb.org/t/p/w500/plakat.jpg"
    private static let largePoster = "https://image.tmdb.org/t/p/w780/plakat.jpg"

    private func metrics(_ arrangement: DetailStageMetrics.Arrangement, width: CGFloat = 820) -> DetailStageMetrics {
        DetailStageMetrics(arrangement: arrangement, windowWidth: width, visibleHeight: 1_180, topInset: 24)
    }

    /// Im Szenenbild-Kopf (breites Fenster) braucht das Drehen das Plakat — und zwar in der Größe, die der
    /// Kopf bestellt (`w780`), nicht die der Karten (`w500`).
    @Test func theSceneHeadWarmsThePosterInTheSizeTheHeadOrders() {
        let head = metrics(.scene, width: 1_180)
        #expect(head.counterpartImageURLString(scene: Self.scene, poster: Self.poster) == Self.largePoster)
        // Dieselbe Adresse, die der Kopf nach dem Drehen tatsächlich bestellt.
        let rotated = metrics(.split)
        #expect(rotated.imageRequest(scene: Self.scene, poster: Self.poster)?.urlString == Self.largePoster)
    }

    /// Im Plakat-Kopf (hohes Fenster) braucht das Drehen das Szenenbild.
    @Test func thePosterAndSplitHeadsWarmTheScene() {
        for arrangement in [DetailStageMetrics.Arrangement.poster, .split] {
            let head = metrics(arrangement)
            #expect(head.counterpartImageURLString(scene: Self.scene, poster: Self.poster) == Self.scene)
        }
    }

    @Test func withoutACounterpartNothingIsWarmed() {
        // Kein Szenenbild: Der Szenenbild-Kopf zeigt ohnehin dasselbe Plakat, also nichts Neues.
        #expect(metrics(.split).counterpartImageURLString(scene: nil, poster: Self.poster) == nil)
        // Kein Plakat: Der Szenenbild-Kopf hat kein Gegenbild.
        #expect(metrics(.scene, width: 1_180).counterpartImageURLString(scene: Self.scene, poster: nil) == nil)
        // Gar nichts.
        #expect(metrics(.scene, width: 1_180).counterpartImageURLString(scene: nil, poster: nil) == nil)
    }

    /// Ist die große Variante schon gescheitert, wird die Adresse der Kette bestellt — also auch nur diese gewärmt.
    @Test func aFailedLargeVariantWarmsTheOriginalAddress() {
        let head = metrics(.scene, width: 1_180)
        #expect(
            head.counterpartImageURLString(scene: Self.scene, poster: Self.poster, enlargedFailed: [Self.poster])
                == Self.poster
        )
    }

    @Test func aSceneThatIsTheSameAddressAsThePosterHasNoCounterpart() {
        // Ein Anbieter-Cover wird nicht vergrößert (`detailPosterURL` lässt fremde Adressen unberührt).
        let provider = "https://anbieter.example/cover.jpg"
        let head = metrics(.scene, width: 1_180)
        #expect(head.counterpartImageURLString(scene: provider, poster: provider) == nil)
    }

    /// Start und Detail lesen denselben aufgelösten Stil: Aus „Automatisch“ folgt im breiten Fenster das
    /// Szenenbild, im hohen das Plakat — der Detailkopf entscheidet danach die Anordnung selbst.
    @Test func theDetailArrangementFollowsTheResolvedStyle() {
        func arrangement(_ shape: WindowShape, width: CGFloat, height: CGFloat) -> DetailStageMetrics.Arrangement {
            let context = ArtworkPresentation.Context(offersAutomatic: true, defaultsToAutomatic: true, windowShape: shape)
            return DetailStageMetrics(
                arrangement: DetailStageMetrics.arrangement(for: ArtworkPresentation.style(raw: "automatic", context: context, offered: true)),
                windowWidth: width, visibleHeight: height, topInset: 24
            ).arrangement
        }
        #expect(arrangement(.wide, width: 1_180, height: 820) == .scene)
        #expect(arrangement(.tall, width: 820, height: 1_180) == .split)
        // Ohne Angebot zählt „automatic“ wie „nie gewählt“ (Plakat).
        let fixed = DetailStageMetrics(
            arrangement: DetailStageMetrics.arrangement(for: ArtworkPresentation.style(raw: "automatic", context: .fixed, offered: true)),
            windowWidth: 393, visibleHeight: 852, topInset: 59
        ).arrangement
        #expect(fixed == .poster)
    }
}

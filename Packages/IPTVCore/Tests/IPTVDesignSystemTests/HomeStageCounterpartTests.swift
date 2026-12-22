import CoreGraphics
import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// Das Gegenbild einer Start-Bühnenfolie unter „Automatisch“ (B-898 R3b, Plan 3.5, Fassung 2 Punkt 4).
@Suite("HomeStageMetrics — Gegenadresse für das Vorwärmen (B-898 R3b)")
struct HomeStageCounterpartTests {
    private static let poster = "https://image.tmdb.org/t/p/w500/plakat.jpg"
    private static let scene = "https://image.tmdb.org/t/p/w1280/szene.jpg"

    private func item(poster: String? = poster, backdrop: String? = scene) -> CatalogItem {
        CatalogItem(
            title: "Titel", year: "2026", genre: "Drama", kind: .film,
            gradientTop: .gray, gradientBottom: .black,
            posterURLString: poster, backdropURLString: backdrop
        )
    }

    private func metrics(_ arrangement: HomeStageMetrics.Arrangement, width: CGFloat = 820) -> HomeStageMetrics {
        HomeStageMetrics(arrangement: arrangement, windowWidth: width, visibleHeight: 1_180, topInset: 24)
    }

    /// Hochkant gezeichnet (Plakat, zweigeteilt): Das Drehen braucht das Szenenbild.
    @Test func thePosterAndSplitStagesWarmTheScene() {
        for arrangement in [HomeStageMetrics.Arrangement.poster, .split] {
            #expect(metrics(arrangement).counterpartImageURLString(for: item()) == Self.scene)
        }
    }

    /// Quer gezeichnet (Szenenbild): Das Drehen braucht das Plakat — und zwar die Adresse, die der andere
    /// Aufbau tatsächlich bestellt.
    @Test func theSceneStageWarmsThePosterTheOtherArrangementOrders() {
        let stage = metrics(.scene, width: 1_180)
        let counterpart = stage.counterpartImageURLString(for: item())
        #expect(counterpart == Self.poster)
        #expect(metrics(.split).imageRequest(for: item())?.urlString == counterpart)
    }

    @Test func withoutADistinctCounterpartNothingIsWarmed() {
        // Kein Szenenbild: Der Szenenbild-Aufbau zeigt ohnehin das eingepasste Plakat.
        #expect(metrics(.split).counterpartImageURLString(for: item(backdrop: nil)) == nil)
        // Kein Plakat: Die Szene hat kein Gegenstück.
        #expect(metrics(.scene, width: 1_180).counterpartImageURLString(for: item(poster: nil)) == nil)
        // Eine endgültig tote Szenenbild-Adresse wird nicht gewärmt.
        #expect(metrics(.split).counterpartImageURLString(for: item(), isUnavailable: { $0 == Self.scene }) == nil)
    }
}

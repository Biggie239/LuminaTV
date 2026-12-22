import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
import IPTVMetadata
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-909 PR 3 (Plan 10, 17 Punkt 2): Messtest der Wertungsreihe am gerenderten Kopf. **Die Maße werden bei jedem
/// Zustandswechsel aus den tatsächlichen Angaben und der Reservierung berechnet** — genau wie
/// `DetailStageMetrics.forDetail` im Screen — und nicht vorgefertigt: Ein Fehler in der Reservierung (etwa ein
/// Hauptlauf, der wieder aufgespannt wird) ließe sich mit festen Maßen nicht finden.
extension DetailStageMeasureHostedTests {
    private func stageMetrics(
        arrangement: DetailStageMetrics.Arrangement = .scene, width: CGFloat, typeSize: DynamicTypeSize,
        content: Case, reservation: DetailHeadReservation
    ) -> DetailStageMetrics {
        DetailStageMetrics(
            arrangement: arrangement, windowWidth: width, visibleHeight: 2_000, topInset: 24, dynamicTypeSize: typeSize,
            reservesMetaRow: reservation.reservesMeta(hasMeta: content.meta.hasAny),
            reservesRatingRow: reservation.reservesRatings(hasRatings: !content.ratings.isEmpty)
        )
    }

    struct Shot {
        let frames: [String: CGRect]
        let pixel: CGFloat
        let metrics: DetailStageMetrics
    }

    private func renderState(
        width: CGFloat, typeSize: DynamicTypeSize, content: Case, reservation: DetailHeadReservation
    ) async -> Shot {
        let metrics = stageMetrics(width: width, typeSize: typeSize, content: content, reservation: reservation)
        let result = await render(width: width, height: metrics.headHeight + 500, typeSize: typeSize) {
            head(metrics: metrics, item: withScene, content: content)
        }
        return Shot(frames: result.frames, pixel: result.pixel, metrics: metrics)
    }

    private func chipRatings(_ external: ExternalRatings, base: DetailRatingComposer.Base? = nil) -> [DetailRating] {
        DetailRatingComposer.chips(base: base, external: external, locale: Locale(identifier: "de")).map(DetailRating.init)
    }

    /// Steht schon eine Wertung da, ändern die eintreffenden Kapseln nichts an Knopfreihe, erstem Abschnitt und
    /// Reihenhöhe — auch bei vier Kapseln in 375 Breite und den größten Schriften (die Reihe scrollt, sie wächst nicht).
    @Test(arguments: [DynamicTypeSize.large, .accessibility3, .accessibility5])
    func fourCapsulesArrivingNextToAnExistingRatingDoNotMoveTheHead(typeSize: DynamicTypeSize) async throws {
        var reservation = DetailHeadReservation()
        reservation.settle(reservation.begin(owner: "A"))
        reservation = reservation.showing(isHeld: false, awaitsRatings: true)   // Hauptlauf fertig, Wertung steht aus
        let today = Case(ratings: [DetailRating(id: "rating", value: "7.6", source: "TMDB", logo: "TMDBLogo")])
        var four = Case()
        four.ratings = chipRatings(
            ExternalRatings(imdb: .init(value: 7.8, votes: 1_200_000), rottenTomatoes: 93, metacritic: 74, letterboxd: 3.8)
        )
        #expect(four.ratings.count == 4)
        let before = await renderState(width: 375, typeSize: typeSize, content: today, reservation: reservation)
        let after = await renderState(width: 375, typeSize: typeSize, content: four, reservation: reservation)
        #expect(before.metrics.ratingRowHeight == after.metrics.ratingRowHeight)
        for key in ["detail.actions", "detail.firstSection", "detail.text", "detail.meta", "detail.ratings"] {
            guard let first = before.frames[key], let second = after.frames[key] else {
                Issue.record("\(typeSize): Marke \(key) fehlt: \(before.frames.keys.sorted()) / \(after.frames.keys.sorted())")
                continue
            }
            #expect(approx(first.minY, second.minY, after.pixel) && approx(first.height, second.height, after.pixel)
                && approx(first.minX, second.minX, after.pixel) && approx(first.width, second.width, after.pixel),
                "\(typeSize) \(key) springt: \(first) → \(second)")
        }
    }

    /// Ohne jede Wertung: Die Übergabe verändert bei vorhandener Meta-Zeile nichts; mit dem Ende des Wertungsversuchs
    /// rückt **einmal** der Titel nach — um genau die Höhe der Reihe samt Abstand. Der Knopf steht immer still.
    @Test(arguments: [DynamicTypeSize.large, .accessibility3])
    func withoutAnyRatingOnlyTheTitleMovesOnceWhenTheRatingsAttemptEnds(typeSize: DynamicTypeSize) async throws {
        let bare = Case(ratings: [])
        var reservation = DetailHeadReservation()
        let main = reservation.begin(owner: "A")
        let running = await renderState(width: 393, typeSize: typeSize, content: bare, reservation: reservation)
        reservation.settle(main)
        let handedOver = await renderState(
            width: 393, typeSize: typeSize, content: bare, reservation: reservation.showing(isHeld: false, awaitsRatings: true)
        )
        let settled = await renderState(width: 393, typeSize: typeSize, content: bare, reservation: reservation)

        // Übergabe: Knopfreihe, Wertungsreihe und erster Abschnitt stehen still.
        for key in ["detail.actions", "detail.ratings", "detail.firstSection"] {
            guard let first = running.frames[key], let second = handedOver.frames[key] else {
                Issue.record("\(typeSize): Marke \(key) fehlt bei der Übergabe")
                continue
            }
            #expect(approx(first.minY, second.minY, handedOver.pixel) && approx(first.height, second.height, handedOver.pixel),
                "\(typeSize) \(key) bewegt sich bei der Übergabe: \(first) → \(second)")
        }
        #expect(handedOver.frames["detail.ratings"] != nil, "während des Wertungsversuchs bleibt die Reihe reserviert")
        // Ende des Wertungsversuchs: Die leere Reihe entfällt, der Titelblock rückt um Reihe plus Abstand nach unten.
        #expect(settled.frames["detail.ratings"] == nil)
        guard let reserved = handedOver.frames["detail.text"], let moved = settled.frames["detail.text"],
              let before = handedOver.frames["detail.actions"], let after = settled.frames["detail.actions"] else {
            Issue.record("\(typeSize): Titel oder Knopfreihe fehlt")
            return
        }
        let expected = handedOver.metrics.ratingRowHeight + handedOver.metrics.headerBlocks
        #expect(approx(moved.minY - reserved.minY, expected, settled.pixel),
            "\(typeSize): rückt um \(moved.minY - reserved.minY) statt \(expected)")
        #expect(approx(before.minY, after.minY, settled.pixel), "\(typeSize): der Knopf bewegt sich")
    }

    /// Die feste Reihenhöhe darf bei den größten Schriften keine abgeschnittene Kapsel verbergen.
    /// Die längste Kapsel — auch im Wort-Rückfall (Asset fehlt: Stern und Quellenname) — steht in ihrer vollen
    /// Eigengröße in der Reihe (nicht gestaucht) und liegt senkrecht innerhalb der Reihe; waagerecht beginnt sie an
    /// der Randlinie, der Rest ist per Scrollen erreichbar.
    @Test(arguments: [true, false])
    func theLongestCapsuleIsCompleteAtAX5AlsoInTheWordFallback(withLogo: Bool) async throws {
        let typeSize = DynamicTypeSize.accessibility5
        let longest = DetailRating(
            id: "longest", value: "8,7 · 2,3 Mio. Stimmen", source: "Rotten Tomatoes",
            logo: withLogo ? DetailRatingComposer.Logo.imdb : "FehlendesLogoAsset"
        )
        let short = DetailRating(id: "short", value: "93", source: "RT", logo: nil)
        let content = Case(ratings: [short, longest])
        let metrics = stageMetrics(
            width: 375, typeSize: typeSize, content: content, reservation: DetailHeadReservation()
        )
        let shot = await render(width: 375, height: metrics.headHeight + 500, typeSize: typeSize) {
            head(metrics: metrics, item: withScene, content: content)
        }
        let ideal = await render(width: 4_000, height: 400, typeSize: typeSize) {
            RatingCapsule(value: longest.value, source: longest.source, logo: longest.logo)
                .fixedSize()
                .designMeasured("ideal")
        }
        let row = try #require(shot.frames["detail.ratings"], "Reihe fehlt: \(shot.frames.keys.sorted())")
        let capsule = try #require(shot.frames["detail.rating.longest"], "Kapsel fehlt: \(shot.frames.keys.sorted())")
        let natural = try #require(ideal.frames["ideal"])
        #expect(approx(capsule.width, natural.width, shot.pixel), "gestaucht: \(capsule.width) statt \(natural.width)")
        #expect(approx(capsule.height, natural.height, shot.pixel), "abgeschnitten: \(capsule.height) statt \(natural.height)")
        #expect(capsule.minY >= row.minY - shot.pixel && capsule.maxY <= row.maxY + shot.pixel, "senkrecht außerhalb der Reihe")
        #expect(capsule.minX >= row.minX - shot.pixel, "beginnt links außerhalb der Reihe")
    }
}
#endif

import CoreGraphics
import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// Welcher Aufbau gilt auf iPhone und iPad, und was trägt die Bühne? (B-898 R3b, Plan 3.3, 3.4, 7.1)
@Suite("HomeStageMetrics.arrangement — Aufbau nach Fensterbreite und -form (B-898 R3b)")
struct HomeStageArrangementTests {
    private typealias Arrangement = HomeStageMetrics.Arrangement
    private static let shapes: [WindowShape] = [.tall, .wide]
    /// An den Schwellen 519/520 und 779/780 sowie typische Geräte.
    private static let widths: [CGFloat] = [320, 393, 519, 520, 521, 779, 780, 820, 1_024, 1_180]

    private func arrangement(
        _ style: ArtworkPresentationStyle, _ width: CGFloat, _ shape: WindowShape
    ) -> Arrangement {
        HomeStageMetrics.arrangement(
            style: style, windowWidth: width, windowShape: shape, isPlainPhone: false
        )
    }

    // MARK: Tabelle 3.3

    @Test func sceneIsAlwaysSceneWhateverTheWindowIs() {
        for width in Self.widths {
            for shape in Self.shapes {
                #expect(arrangement(.backdrop, width, shape) == .scene)
            }
        }
    }

    @Test func posterBelow520IsPosterWhenTallAndSceneWhenWide() {
        for width in [CGFloat(320), 393, 519] {
            #expect(arrangement(.poster, width, .tall) == .poster, "\(width)")
            #expect(arrangement(.poster, width, .wide) == .scene, "\(width)")
        }
    }

    @Test func posterFrom520IsSplitAndNeverDependsOnTheShape() {
        for width in [CGFloat(520), 521, 779, 780, 820, 1_180] {
            for shape in Self.shapes {
                #expect(arrangement(.poster, width, shape) == .split, "\(width)")
            }
        }
    }

    @Test func theThresholdsSitBetween519And520() {
        #expect(arrangement(.poster, 519, .tall) == .poster)
        #expect(arrangement(.poster, 520, .tall) == .split)
        // Zweite Schwelle (779/780): kein Wechsel des Aufbaus, nur der Rasterklasse.
        #expect(arrangement(.poster, 779, .tall) == arrangement(.poster, 780, .tall))
    }

    /// Ein quadratisches Fenster zählt als hoch (`WindowShape`), in jeder Breite.
    @Test func aSquareWindowCountsAsTall() {
        for width in [CGFloat(400), 800] {
            #expect(arrangement(.poster, width, WindowShape(width: width, height: width)) == (width < 520 ? .poster : .split))
        }
    }

    /// Eine Fläche mit „Automatisch“ löst vorher zu einem Stil auf; im breiten Fenster ist das Szenenbild,
    /// im hohen das Plakat — daraus folgt im iPad-Hochformat zweigeteilt, im Querformat Szenenbild.
    @Test func automaticOnTheIPadGivesSplitTallAndSceneWide() {
        let context = ArtworkPresentation.Context(offersAutomatic: true, defaultsToAutomatic: true, windowShape: .tall)
        var wide = context
        wide.windowShape = .wide
        let tallStyle = ArtworkPresentation.style(raw: nil, context: context, offered: true)
        let wideStyle = ArtworkPresentation.style(raw: nil, context: wide, offered: true)
        #expect(arrangement(tallStyle, 820, .tall) == .split)
        #expect(arrangement(wideStyle, 1_180, .wide) == .scene)
        // Schmales iPad-Fenster hochkant: volles Plakat; schmal und quer: Szenenbild.
        #expect(arrangement(tallStyle, 400, .tall) == .poster)
        #expect(arrangement(wideStyle, 400, .wide) == .scene)
    }

    // MARK: Geräteklasse

    private func plainPhone(_ style: ArtworkPresentationStyle, _ width: CGFloat, _ shape: WindowShape) -> Arrangement {
        HomeStageMetrics.arrangement(
            style: style, windowWidth: width, windowShape: shape, isPlainPhone: true
        )
    }

    /// Normales iPhone: Max quer (breite Größenklasse, 932 × 430) bleibt beim Szenenbild, hochkant ist es das volle
    /// Plakat — jede Breite. Die Zweiteilung gibt es dort nie.
    @Test func aPlainPhoneKeepsItsEarlierResult() {
        for width in [CGFloat(393), 440, 520, 932] {
            #expect(plainPhone(.poster, width, .wide) == .scene, "Breite \(width) quer")
            #expect(plainPhone(.poster, width, .tall) == .poster, "Breite \(width) hoch")
            #expect(plainPhone(.backdrop, width, .tall) == .scene)
            #expect(plainPhone(.backdrop, width, .wide) == .scene)
        }
    }

    /// Duo aufgeklappt (breit genug, hoch oder quadratisch) und iPad: zweigeteilt. Beides ist kein normales iPhone.
    @Test func anOpenDuoAndAPadAreSplit() {
        let duo = ArtworkPresentation.Context.forDevice(isPad: false, isDuo: true, windowShape: .tall)
        #expect(!duo.isPlainPhone)
        #expect(HomeStageMetrics.arrangement(
            style: .poster, windowWidth: 626, windowShape: duo.windowShape, isPlainPhone: duo.isPlainPhone
        ) == .split)
        let pad = ArtworkPresentation.Context.forDevice(isPad: true, isDuo: false, windowShape: .tall)
        #expect(!pad.isPlainPhone)
        let phone = ArtworkPresentation.Context.forDevice(isPad: false, isDuo: false, windowShape: .tall)
        #expect(phone.isPlainPhone)
    }

    /// Der Plan eines normalen iPhones folgt demselben Ergebnis: Max quer baut nach der Szenenbild-Regel, hochkant
    /// nach der Plakat-Regel — wie vor R3b, der Plan wechselt nur mit der Fensterform.
    @Test func thePlanOfAPlainPhoneMatchesItsEarlierBehaviour() {
        func plan(_ shape: WindowShape) -> HomeStageBuildPlan {
            let context = ArtworkPresentation.Context.forDevice(isPad: false, isDuo: false, windowShape: shape)
            return HomeStageBuildPlan.resolve(raw: "poster", context: context, windowWidth: 932)
        }
        #expect(plan(.wide) == HomeStageBuildPlan(titleRule: .scene, loadsBackdrops: true, carriesProviderPlot: false))
        #expect(plan(.tall) == HomeStageBuildPlan(titleRule: .poster, loadsBackdrops: false, carriesProviderPlot: false))
    }
}

@Suite("HomeStageBuildPlan — was die Bühne trägt, unabhängig vom Zeichnen (B-898 R3b)")
struct HomeStageBuildPlanTests {
    private typealias Arrangement = HomeStageMetrics.Arrangement
    private static let arrangements: [Arrangement] = [.scene, .poster, .split]

    @Test func automaticHasTheSamePlanForEveryDrawnArrangement() {
        let plans = Self.arrangements.map { HomeStageBuildPlan.make(choice: .automatic, arrangement: $0) }
        #expect(Set(plans.map(\.titleRule.hashValue)).count == 1)
        for plan in plans {
            #expect(plan == HomeStageBuildPlan(titleRule: .scene, loadsBackdrops: true, carriesProviderPlot: false))
        }
    }

    /// **Die Invariante, die das Drehen trägt:** Unter „Automatisch“ ändert die Fensterform den Plan nie.
    /// Gerechnet über die ganze Kette — Stil, Aufbau, Plan — für jede Breite und Form.
    @Test func automaticNeverChangesThePlanWhenTheWindowShapeChanges() {
        for width in [CGFloat(320), 393, 519, 520, 820, 1_024, 1_180] {
            func plan(_ shape: WindowShape) -> HomeStageBuildPlan {
                let context = ArtworkPresentation.Context(
                    offersAutomatic: true, defaultsToAutomatic: true, windowShape: shape
                )
                let style = ArtworkPresentation.style(raw: "automatic", context: context, offered: true)
                let arrangement = HomeStageMetrics.arrangement(
                    style: style, windowWidth: width, windowShape: shape,
                    isPlainPhone: context.isPlainPhone
                )
                return HomeStageBuildPlan.make(
                    choice: ArtworkPresentation.choice(raw: "automatic", context: context, offered: true),
                    arrangement: arrangement
                )
            }
            #expect(plan(.tall) == plan(.wide), "Breite \(width)")
        }
    }

    @Test func fixedSceneAndPosterKeepTodaysTable() {
        let scene = HomeStageBuildPlan.make(choice: .backdrop, arrangement: .scene)
        #expect(scene == HomeStageBuildPlan(titleRule: .scene, loadsBackdrops: true, carriesProviderPlot: false))
        let poster = HomeStageBuildPlan.make(choice: .poster, arrangement: .poster)
        #expect(poster == HomeStageBuildPlan(titleRule: .poster, loadsBackdrops: false, carriesProviderPlot: false))
        let split = HomeStageBuildPlan.make(choice: .poster, arrangement: .split)
        // B-974: Die Beschreibung steht auf iPhone und iPad nur noch auf der Detailseite.
        #expect(split == poster)
        // Plakat in einem schmalen, breiten Fenster: gezeichnet wird das Szenenbild, gewählt nach dessen Regel.
        let narrowWide = HomeStageBuildPlan.make(choice: .poster, arrangement: .scene)
        #expect(narrowWide == scene)
    }

    @Test func loadingBackdropsAlwaysFollowsTheSceneTitleRule() {
        for choice in ArtworkPresentationChoice.allCases {
            for arrangement in Self.arrangements {
                let plan = HomeStageBuildPlan.make(choice: choice, arrangement: arrangement)
                #expect(plan.loadsBackdrops == (plan.titleRule == .scene))
                #expect(plan.usesPosterTitleRule == (plan.titleRule == .poster))
            }
        }
    }

    /// Apple TV (Fassung 2, Punkt 1): Die Bühne trägt die Beschreibung in **beiden** Darstellungen.
    @Test func tvCarriesTheDescriptionInBothPresentations() {
        let poster = HomeStageBuildPlan.tv(style: .poster)
        let scene = HomeStageBuildPlan.tv(style: .backdrop)
        #expect(poster.carriesProviderPlot)
        #expect(scene.carriesProviderPlot)
        #expect(poster.titleRule == .poster)
        #expect(!poster.loadsBackdrops)
        #expect(scene.titleRule == .scene)
        #expect(scene.loadsBackdrops)
    }

    @Test func tvStageVariantDependsOnTheStyleOnly() {
        #expect(PosterStageDecision.tvStageVariant(style: .poster) == .programmheftSplit)
        #expect(PosterStageDecision.tvStageVariant(style: .backdrop) == .backdropCaption)
    }
}

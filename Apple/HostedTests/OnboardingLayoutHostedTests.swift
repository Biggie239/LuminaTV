import CoreGraphics
import Testing
@testable import IPTVPlayer_iOS

/// B-898 R10a-8 (Hosted): Maße der Onboarding-Seiten auf iPhone und iPad. Reine Rechnung ohne Ansicht:
/// `scale(fitting:)` und die der Illustration zugewiesene Höhe. Soll: Die Box der Illustration ist
/// exakt so hoch wie die gezeichnete Grafik — bei breiten **und** bei schmalen Fenstern.
@Suite struct OnboardingLayoutHostedTests {
    private let tolerance: CGFloat = 0.001

    // MARK: scale(fitting:)

    @Test func nullUndNegativeMasseGebenNull() {
        #expect(OnboardingLayout.scale(fitting: CGSize(width: 0, height: 500)) == 0)
        #expect(OnboardingLayout.scale(fitting: CGSize(width: 300, height: 0)) == 0)
        #expect(OnboardingLayout.scale(fitting: CGSize(width: -10, height: 500)) == 0)
        #expect(OnboardingLayout.scale(fitting: CGSize(width: 300, height: -1)) == 0)
    }

    @Test func breitenbegrenztSplitViewSchmal() {
        let scale = OnboardingLayout.scale(fitting: CGSize(width: 280, height: 694))
        #expect(abs(scale - 280 / 360) < tolerance)
    }

    @Test func hoehenbegrenztQuerformat() {
        let scale = OnboardingLayout.scale(fitting: CGSize(width: 560, height: 200))
        #expect(abs(scale - 200 / 430) < tolerance)
    }

    @Test func obergrenzeMaxScale() {
        let scale = OnboardingLayout.scale(fitting: CGSize(width: 560, height: 1000))
        #expect(scale == OnboardingLayout.maxScale)
        #expect(scale == 1.5)
    }

    // MARK: Zugewiesene Illustrationshöhe

    /// Der Befund: Schmal und hoch (iPad Split View, Duo zugeklappt) reservierte das Layout bis zu
    /// 645 pt, die Grafik war aber nur rund 334 pt hoch. Die Box muss so hoch sein wie die Grafik.
    @Test func hoheSchmaleFensterBekommenBreitenbegrenzteHoehe() {
        let height = OnboardingLayout.illustrationHeight(width: 280, freeHeight: 694)
        #expect(abs(height - 430 * (280.0 / 360.0)) < tolerance)
        #expect(height < 645)
    }

    @Test func hoehenbegrenzteFensterBekommenFreieHoehe() {
        let height = OnboardingLayout.illustrationHeight(width: 560, freeHeight: 200)
        #expect(abs(height - 200) < tolerance)
    }

    @Test func breiteUndHoheDeckelnBeiMaxScale() {
        let height = OnboardingLayout.illustrationHeight(width: 560, freeHeight: 1000)
        #expect(abs(height - 430 * 1.5) < tolerance)
    }

    @Test func nullMasseGebenKeineHoehe() {
        #expect(OnboardingLayout.illustrationHeight(width: 0, freeHeight: 500) == 0)
        #expect(OnboardingLayout.illustrationHeight(width: 300, freeHeight: 0) == 0)
        #expect(OnboardingLayout.illustrationHeight(width: -5, freeHeight: -5) == 0)
    }

    /// Box und gezeichnete Grafik (`OnboardingFittedIllustration` rechnet `scale(fitting:)` gegen die
    /// zugewiesene Box) ergeben dieselbe Skalierung — in jedem Fenster, nie ein Spalt.
    @Test(arguments: [
        CGSize(width: 280, height: 694), CGSize(width: 342, height: 700), CGSize(width: 560, height: 200),
        CGSize(width: 560, height: 1000), CGSize(width: 390, height: 560)
    ])
    func boxUndGrafikPassenZusammen(window: CGSize) {
        let box = OnboardingLayout.illustrationHeight(width: window.width, freeHeight: window.height)
        let drawn = OnboardingLayout.designHeight
            * OnboardingLayout.scale(fitting: CGSize(width: window.width, height: box))
        #expect(abs(drawn - box) < tolerance)
    }

    // MARK: Mindesthöhe (unter 120 pt keine Illustration)

    @Test func mindesthoeheIstEinhundertzwanzigBeiNormalerBreite() {
        #expect(OnboardingLayout.minimumIllustrationHeight(width: 342) == 120)
        let stage = OnboardingLayout.minimumStageHeight(width: 342, textHeight: 200)
        #expect(stage == 120 + OnboardingLayout.stageGap + 200)
    }

    @Test func mindesthoeheFolgtDerBreiteBeiSehrSchmalerSpalte() {
        // Bei 60 pt Breite erlaubt die Breite allein nur 430 * (60 / 360) ≈ 71,7 pt.
        let minimum = OnboardingLayout.minimumIllustrationHeight(width: 60)
        #expect(abs(minimum - 430 * (60.0 / 360.0)) < tolerance)
        #expect(minimum < 120)
    }
}

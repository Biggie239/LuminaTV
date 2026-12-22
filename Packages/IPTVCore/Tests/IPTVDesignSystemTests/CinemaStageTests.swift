import SwiftUI
import Testing
import UIKit
@testable import IPTVDesignSystem

/// Kinobühne (Nutzerentscheide 2026-12-21): Auf iPhone, iPad und Apple TV sehen Szenenbild und Plakat in Hell und Dunkel gleich aus —
/// dunkle Bühne, heller Text, gleiche Höhe; nur der Fuß läuft in den Boden der Seite.
@Suite("Kinobühne — Szenenbild und Plakat gleich")
struct CinemaStageTests {
    private static let phones: [(width: CGFloat, visible: CGFloat)] = [(375, 667), (393, 769), (402, 791), (440, 868)]

    @Test("Plakat- und Szenenbild-Bühne sind gleich hoch, der Infoblock steht gleich", arguments: [
        DynamicTypeSize.large, .xxxLarge, .accessibility3
    ])
    func posterAndSceneShareTheStageHeight(size: DynamicTypeSize) {
        for phone in Self.phones {
            let scene = HomeStageMetrics(
                arrangement: .scene, windowWidth: phone.width, visibleHeight: phone.visible, topInset: 59, dynamicTypeSize: size
            )
            let poster = HomeStageMetrics(
                arrangement: .poster, windowWidth: phone.width, visibleHeight: phone.visible, topInset: 59, dynamicTypeSize: size
            )
            #expect(poster.stageHeight == scene.stageHeight, "\(phone.width) \(size)")
            #expect(poster.infoTop == scene.infoTop, "\(phone.width) \(size)")
            #expect(poster.overlaysPoster && poster.titleOverlap == 0)
        }
    }

    @Test("Das Plakat bleibt unbeschnitten: volle Breite × 1,5, eingepasst nur, wenn es höher als die Bühne wäre")
    func thePosterKeepsItsFullShape() {
        for phone in Self.phones {
            let poster = HomeStageMetrics(arrangement: .poster, windowWidth: phone.width, visibleHeight: phone.visible)
            let full = poster.drawnWidth * HomeStageMetrics.posterAspect
            #expect(poster.imageHeight == min(full, poster.stageHeight))
            #expect(poster.isImageLimited == (full > poster.stageHeight + 0.5))
        }
    }

    @Test("iPad: Text und Knopf stehen im Plakat- und im Szenenbild-Aufbau an derselben Stelle, das Plakat rechts", arguments: [
        CGSize(width: 744, height: 1_133), CGSize(width: 834, height: 1_194), CGSize(width: 1_194, height: 834),
        CGSize(width: 1_032, height: 1_376), CGSize(width: 1_376, height: 1_032)
    ])
    func wideWindowsShareTheArrangement(window: CGSize) {
        let scene = HomeStageMetrics(arrangement: .scene, windowWidth: window.width, visibleHeight: window.height, topInset: 32)
        let split = HomeStageMetrics(arrangement: .split, windowWidth: window.width, visibleHeight: window.height, topInset: 32)
        #expect(split.arrangement == .split)
        #expect(split.stageHeight == scene.stageHeight && split.infoTop == scene.infoTop)
        #expect(split.textBlockWidth == scene.textBlockWidth && split.actionRowWidth == scene.actionRowWidth)
        let posterTrailing = split.splitPosterLeading + split.splitPosterSize.width
        #expect(abs(posterTrailing - (split.contentLeading + split.grid.contentWidth)) < 0.001, "rechts bündig")
        #expect(split.contentLeading + split.textBlockWidth < split.splitPosterLeading, "Text läuft nie unter das Plakat")
    }

    @Test("iPad quer: Die Bühne füllt das Fenster samt unterem Rand, in beiden Darstellungen gleich", arguments: [
        CGSize(width: 1_194, height: 834), CGSize(width: 1_210, height: 834), CGSize(width: 1_376, height: 1_032)
    ])
    func landscapeFillsTheWindow(window: CGSize) {
        for arrangement in [HomeStageMetrics.Arrangement.scene, .split] {
            let metrics = HomeStageMetrics(
                arrangement: arrangement, windowWidth: window.width, visibleHeight: window.height - 20, topInset: 98, bottomInset: 20
            )
            #expect(metrics.fillsWindow && metrics.stageHeight == window.height, "\(arrangement)")
            #expect(metrics.footInset == CGFloat(76))
            #expect(metrics.infoTop + metrics.infoBlockHeight == window.height - metrics.footInset)
            #expect(metrics.infoTop >= 98 + HomeStageMetrics.wordmarkBand, "unter der Wortmarke")
            guard arrangement == .split else { continue }
            #expect(abs(metrics.splitTopClearance + metrics.splitPosterSize.height - (window.height - metrics.footInset)) < 0.001)
            #expect(metrics.splitTopClearance >= 98 + HomeStageMetrics.wordmarkBand - 0.001)
            #expect(metrics.contentLeading + metrics.textBlockWidth < metrics.splitPosterLeading)
        }
    }

    @Test("Bildschirmfüllend nur im breiten Querfenster, in das der Infoblock passt")
    func onlyRoomyLandscapeWindowsAreFilled() {
        func fills(_ width: CGFloat, _ height: CGFloat, _ arrangement: HomeStageMetrics.Arrangement = .scene) -> Bool {
            HomeStageMetrics(arrangement: arrangement, windowWidth: width, visibleHeight: height, topInset: 98).fillsWindow
        }
        #expect(!fills(834, 1_194) && !fills(834, 1_194, .split), "iPad hoch bleibt")
        #expect(!fills(393, 769) && !fills(393, 300), "iPhone bleibt")
        #expect(!fills(1_194, 380), "zu flach für den Infoblock")
        #expect(!fills(1_194, 0), "ungemessen")
    }

    @Test("Bedienungshilfe-Schrift im Querfenster: beide Darstellungen füllen es nach derselben Platzgrenze, Text und Knopf stehen gleich", arguments: [
        DynamicTypeSize.accessibility1, .accessibility3, .accessibility5
    ])
    func accessibilityTypeKeepsBothArrangementsTogether(size: DynamicTypeSize) {
        func stage(_ arrangement: HomeStageMetrics.Arrangement, height: CGFloat) -> HomeStageMetrics {
            HomeStageMetrics(
                arrangement: arrangement, windowWidth: 1_376, visibleHeight: height, topInset: 98, dynamicTypeSize: size
            )
        }
        // Platzgrenze: Wortmarke, Infoblock und Fuß passen genau.
        let probe = stage(.scene, height: 1_300)
        let limit = 98 + HomeStageMetrics.wordmarkBand + probe.infoBlockHeight + probe.footInset
        #expect(probe.fillsWindow)
        for height in [limit, 1_300] {
            let scene = stage(.scene, height: height), split = stage(.split, height: height)
            #expect(scene.fillsWindow && split.fillsWindow && split.arrangement == .split, "\(size) \(height)")
            #expect(split.stageHeight == scene.stageHeight && split.infoTop == scene.infoTop)
            #expect(split.textBlockWidth == scene.textBlockWidth && split.actionRowWidth == scene.actionRowWidth)
            #expect(split.contentLeading + split.textBlockWidth < split.splitPosterLeading, "Text läuft nie unter das Plakat")
        }
        let flatScene = stage(.scene, height: limit - 1), flatPoster = stage(.split, height: limit - 1)
        #expect(!flatScene.fillsWindow && !flatPoster.fillsWindow && flatPoster.arrangement == .poster, "zu flach: Rückfall")
        for metrics in [probe, flatScene, flatPoster] {
            #expect(metrics.actionRowWidth <= metrics.textBlockWidth, "Knopf im Infoblock")
        }
    }

    @Test("Statusleiste: hell, bis der gezeichnete Übergang in die Seite sie erreicht")
    func theStatusBarFollowsTheDrawnTransition() {
        let filled = HomeStageMetrics(arrangement: .scene, windowWidth: 1_210, visibleHeight: 834, topInset: 98)
        let phone = HomeStageMetrics(arrangement: .scene, windowWidth: 393, visibleHeight: 769, topInset: 59)
        #expect(filled.fillsWindow && !phone.fillsWindow)
        for metrics in [filled, phone] {
            #expect(metrics.isUnderStatusBar(stageBottom: metrics.stageHeight))
            #expect(!metrics.isUnderStatusBar(stageBottom: -100))
        }
        // Bildschirmfüllend ist die Bühne bis zur Unterkante dunkel, der Übergang liegt darunter.
        #expect(filled.isUnderStatusBar(stageBottom: 40))
        #expect(!filled.isUnderStatusBar(stageBottom: -filled.grid.stageToFirstSection))
        // Sonst liegt er in den untersten 80 Punkten der Bühne.
        #expect(phone.isUnderStatusBar(stageBottom: HomeStageMetrics.pageFootBand))
        #expect(!phone.isUnderStatusBar(stageBottom: 40))
    }

    @Test("Jeder Aufbau zeichnet dunkel; auch das breite Szenenbild trägt den dunklen Grund")
    func everyArrangementIsDark() throws {
        #expect(HomeStageMetrics.stageScheme == .dark)
        let wide = HomeStageMetrics(arrangement: .scene, windowWidth: 820, visibleHeight: 1_100, topInset: 24)
        let scrim = try #require(wide.sceneScrim)
        #expect(abs(scrim.fade(coverage: 0.72).coverage(at: wide.infoTop / wide.imageHeight) - 0.72) < 1e-9)
    }

    @Test("Apple TV: dunkler Grund ab der Textoberkante, am Fuß ganz der dunkle Bühnenboden", arguments: [false, true])
    func theTVStageCarriesTheSameScrim(increasedContrast: Bool) {
        let tv = TVHomeStageMetrics(
            arrangement: .scene, screen: CGSize(width: 1_920, height: 1_080), safeTop: 60, safeBottom: 60, contentLeading: 80
        )
        let coverage = ImageFade.stageScrimCoverage(increasedContrast: increasedContrast)
        let scrim = tv.sceneScrim.fade(coverage: coverage)
        #expect(scrim.coverage(at: 0) == 0)
        #expect(abs(scrim.coverage(at: tv.textTop / tv.stageHeight) - coverage) < 1e-9)
        #expect(tv.sceneFade().coverage(at: 1) == 1)
    }

    @Test("Dunkler Grund: oben frei, an der Textoberkante voll, Plakat endet ganz im Boden", arguments: [false, true])
    func scrimCoversTheInfoBlock(increasedContrast: Bool) throws {
        let coverage = ImageFade.stageScrimCoverage(increasedContrast: increasedContrast)
        let scene = HomeStageMetrics(arrangement: .scene, windowWidth: 393, visibleHeight: 769, topInset: 59)
        let scrim = try #require(scene.sceneScrim).fade(coverage: coverage)
        let textTop = scene.infoTop / scene.imageHeight
        #expect(scrim.coverage(at: 0) == 0)
        #expect(scrim.coverage(at: (scene.infoTop - HomeStageMetrics.scrimRunUp) / scene.imageHeight) == 0)
        #expect(abs(scrim.coverage(at: textTop) - coverage) < 1e-9)
        #expect(scrim.coverage(at: 1) > coverage && scrim.coverage(at: 1) < 1, "zum Fuß dichter")
        let values = (0...200).map { scrim.coverage(at: CGFloat($0) / 200) }
        #expect(zip(values.dropFirst(), values).allSatisfy { $0 >= $1 - 1e-12 }, "monoton")

        let poster = HomeStageMetrics(arrangement: .poster, windowWidth: 393, visibleHeight: 769, topInset: 59)
        let posterFade = try #require(poster.fade(scheme: .dark, increasedContrast: increasedContrast))
        let posterTextTop = min(poster.infoTop / poster.imageHeight, 1)
        #expect(posterFade.coverage(at: posterTextTop) >= coverage - 1e-9)
        #expect(posterFade.coverage(at: 1) == 1, "keine Kante am Plakatfuß")
    }

    /// Der Plakatfuß läuft ohne Knick in den einfarbigen Bühnenboden — die Deckung wird zum Fuß hin flach,
    /// statt mit gleichbleibender Steigung auf 100 % zu stoßen; an der Textoberkante gilt weiter die volle Leseregel.
    @Test("Plakatfuß: zweite S-Kurve bis 100 %, flach am Bildfuß", arguments: [false, true])
    func posterFootFlattensIntoTheFloor(increasedContrast: Bool) throws {
        for phone in Self.phones {
            let poster = HomeStageMetrics(arrangement: .poster, windowWidth: phone.width, visibleHeight: phone.visible)
            let fade = try #require(poster.fade(scheme: .light, increasedContrast: increasedContrast))
            let height = poster.imageHeight
            let coverage = ImageFade.stageScrimCoverage(increasedContrast: increasedContrast)
            if poster.infoTop < height - 1 {
                #expect(abs(fade.coverage(at: poster.infoTop / height) - coverage) < 1e-9, "\(phone.width)")
            }
            let lastStep = fade.coverage(at: 1) - fade.coverage(at: (height - 1) / height)
            #expect(fade.coverage(at: 1) == 1)
            #expect(lastStep < 0.0005, "Steigung am Bildfuß \(lastStep) bei \(phone.width)")
            let values = (0...400).map { fade.coverage(at: CGFloat($0) / 400) }
            #expect(zip(values.dropFirst(), values).allSatisfy { $0 >= $1 - 1e-12 }, "monoton")
        }
    }

    @Test("Fuß der Bühne: darüber unberührt, am Fuß ganz Seitenboden")
    func pageFootEndsInThePageFloor() {
        for (arrangement, width) in [(HomeStageMetrics.Arrangement.scene, CGFloat(393)), (.poster, 393), (.split, 820)] {
            let metrics = HomeStageMetrics(arrangement: arrangement, windowWidth: width, visibleHeight: 1_100)
            let foot = metrics.pageFoot()
            let bandTop = (metrics.stageHeight - HomeStageMetrics.pageFootBand) / metrics.stageHeight
            #expect(foot.coverage(at: bandTop) == 0)
            #expect(foot.coverage(at: 1) == 1)
        }
    }

    @Test("Heller Text bleibt auch auf einem rein weißen Bild lesbar (≥ 4,5:1)")
    func lightTextOnTheScrimIsReadableOnAWhiteImage() {
        let floor = Self.rgb(DesignTokens.background(for: .dark))
        let text = Self.rgb(DesignTokens.primaryText(for: .dark))
        for increasedContrast in [false, true] {
            let cover = ImageFade.stageScrimCoverage(increasedContrast: increasedContrast)
            let ground = floor.map { $0 * cover + 1 * (1 - cover) }
            #expect(Self.ratio(text, ground) >= 4.5, "Deckung \(cover)")
        }
    }

    private static func rgb(_ color: Color) -> [Double] {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: nil)
        return [red, green, blue].map(Double.init)
    }

    private static func ratio(_ first: [Double], _ second: [Double]) -> Double {
        func luminance(_ rgb: [Double]) -> Double {
            let lin = rgb.map { $0 <= 0.03928 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * lin[0] + 0.7152 * lin[1] + 0.0722 * lin[2]
        }
        let a = luminance(first), b = luminance(second)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

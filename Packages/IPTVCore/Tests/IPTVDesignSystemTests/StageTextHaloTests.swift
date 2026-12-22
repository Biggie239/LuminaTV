import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// B-998: Auf einem gezeichneten Szenenbild trägt die Schrift einen Lichthof, und nur ein Fußband läuft in den Boden.
@Suite("Leinwand — Lichthof und Fußband (B-998)")
struct StageTextHaloTests {
    @Test("Fußband: oberhalb unberührt, im Band als S-Kurve, am Fuß voll", arguments: [CGFloat(1_080), 713, 491])
    func footBandLeavesTheImageFree(height: CGFloat) {
        let fade = ImageFade(imageHeight: height, footBand: 64)
        let bandTop = (height - 64) / height
        #expect(fade.coverage(at: 0) == 0)
        #expect(fade.coverage(at: bandTop) == 0, "das Bild bleibt bis zum Band unberührt")
        #expect(abs(fade.coverage(at: bandTop + (1 - bandTop) / 2) - 0.5) < 1e-9)
        #expect(fade.coverage(at: 1) == 1)
        #expect(fade.coverage(at: 1 - 1 / height) > 0.99, "ein Punkt über dem Fuß ist schon fast Boden: keine Kante")
        let values = (0...200).map { fade.coverage(at: CGFloat($0) / 200) }
        #expect(zip(values.dropFirst(), values).allSatisfy { $0 >= $1 - 1e-12 }, "monoton")
    }

    @Test("Fußband höher als das Bild: beginnt oben, endet voll")
    func footBandTallerThanTheImage() {
        let fade = ImageFade(imageHeight: 40, footBand: 64)
        #expect(fade.coverage(at: 0) == 0)
        #expect(fade.coverage(at: 1) == 1)
    }

    @Test("Apple TV: Das Band ist genau der Fußabstand unter der Knopfreihe")
    func tvBandsAreTheBottomInset() {
        let home = TVHomeStageMetrics(
            arrangement: .scene, screen: CGSize(width: 1_920, height: 1_080), safeTop: 60, safeBottom: 60, contentLeading: 80
        )
        let homeFade = home.sceneFade()
        #expect(homeFade.textBlockHeight == home.bottomInset)
        #expect(homeFade.coverage(at: (home.stageHeight - home.bottomInset) / home.stageHeight) == 0)
        #expect(homeFade.coverage(at: home.textTop / home.stageHeight) == 0, "kein Schleier hinter dem Text")
        let detail = TVDetailStageMetrics(
            arrangement: .scene, screen: CGSize(width: 1_920, height: 1_080), safeTop: 60, safeBottom: 60, contentLeading: 80,
            rows: TVDetailStageMetrics.Rows(meta: true, ratings: true, description: true)
        )
        #expect(detail.sceneFade().textBlockHeight == detail.bottomInset)
        #expect(detail.sceneFade().coverage(at: detail.textTop / detail.stageHeight) == 0)
    }

    @Test("Lichthof: drei Lagen, innen voll, außen weit; Apple TV größer")
    func haloLayers() {
        for layers in [TextHalo.touch, TextHalo.tv] {
            #expect(layers.count == 3)
            #expect(zip(layers.dropFirst(), layers).allSatisfy { $0.radius > $1.radius }, "von innen nach außen weiter")
            #expect(layers.allSatisfy { $0.opacity > 0 && $0.opacity <= 1 })
            #expect(layers.first?.opacity == 1)
        }
        #expect(zip(TextHalo.tv, TextHalo.touch).allSatisfy { $0.radius > $1.radius })
    }

    @Test("Auf dem Bild steht Sekundärtext in Text primär, sonst bleibt er sekundär", arguments: [ColorScheme.light, .dark])
    func stageSecondaryText(scheme: ColorScheme) {
        #expect(DesignTokens.stageSecondaryText(for: scheme, onImage: true) == DesignTokens.primaryText(for: scheme))
        #expect(DesignTokens.stageSecondaryText(for: scheme, onImage: false) == DesignTokens.secondaryText(for: scheme))
    }

    @Test("Szenenbild-Meldung: unlesbare Adresse zeigt nie ein Bild, nur die passende Adresse zählt")
    func shownSceneMatch() throws {
        let urlA = try #require(URL(string: "https://example.invalid/a.jpg"))
        let shown = ShownScene(url: urlA, instance: UUID())
        #expect(ShownScene.isShowing(shown, requested: "https://example.invalid/a.jpg"))
        #expect(!ShownScene.isShowing(shown, requested: "https://example.invalid/b.jpg"))
        #expect(!ShownScene.isShowing(nil, requested: "https://example.invalid/a.jpg"))
        #expect(!ShownScene.isShowing(nil, requested: "https://["), "unlesbar und leer darf nicht gleich sein")
    }

    @Test("Szenenbild-Meldung: alte Instanz löscht nie die Meldung einer neueren, auch nach A → B → A")
    func shownSceneDisappear() throws {
        let urlA = try #require(URL(string: "https://example.invalid/a.jpg"))
        let urlB = try #require(URL(string: "https://example.invalid/b.jpg"))
        let firstA = UUID(), instanceB = UUID(), secondA = UUID()
        let showsB = ShownScene(url: urlB, instance: instanceB)
        #expect(ShownScene.afterDisappear(of: firstA, current: showsB) == showsB, "A → B: A verschwindet spät")
        let showsSecondA = ShownScene(url: urlA, instance: secondA)
        #expect(ShownScene.afterDisappear(of: firstA, current: showsSecondA) == showsSecondA, "A → B → A")
        #expect(ShownScene.afterDisappear(of: instanceB, current: showsSecondA) == showsSecondA)
        #expect(ShownScene.afterDisappear(of: secondA, current: showsSecondA) == nil, "eigene Meldung fällt weg")
    }
}

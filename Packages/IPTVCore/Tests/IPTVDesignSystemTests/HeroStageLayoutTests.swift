import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// B-839: Die Bühne trägt Bild und Beschriftung getrennt. Ihre Höhe ist eine strukturelle
/// Garantie (B-427) und darf nur von Plattform-Form und Textgröße abhängen, nie vom Inhalt der
/// gerade gezeigten Folie. Die Rechnung ist rein und deshalb ohne Rendering prüfbar.
@Suite("HeroStageLayout — Bühnenhöhen (B-839)")
struct HeroStageLayoutTests {
    private static let allSizes: [DynamicTypeSize] = DynamicTypeSize.allCases

    @Test("iPhone: Bild 460, Beschriftung 80, Bühne 540 bei normaler Textgröße")
    func iPhoneMasse() {
        let layout = HeroStageLayout.fixedImage(form: .compact, dynamicTypeSize: .large)
        #expect(layout.imageHeight == 460)
        #expect(layout.captionHeight == 80)
        #expect(layout.stageHeight == 540)
    }

    @Test("iPad: Bild 520, Beschriftung 92, Bühne 612 bei normaler Textgröße")
    func iPadMasse() {
        let layout = HeroStageLayout.fixedImage(form: .regular, dynamicTypeSize: .large)
        #expect(layout.imageHeight == 520)
        #expect(layout.captionHeight == 92)
        #expect(layout.stageHeight == 612)
    }

    @Test("Das Bild wächst mit der Textgröße nie — nur die Beschriftung")
    func bildBleibtBeiGrossenTextgroessen() {
        for form in [HeroStageLayout.Form.compact, .regular] {
            let reference = HeroStageLayout.fixedImage(form: form, dynamicTypeSize: .large).imageHeight
            for size in Self.allSizes {
                #expect(HeroStageLayout.fixedImage(form: form, dynamicTypeSize: size).imageHeight == reference)
            }
        }
    }

    @Test("Die Beschriftung wird mit größerer Schrift nie niedriger")
    func beschriftungWaechstMonoton() {
        for form in [HeroStageLayout.Form.compact, .regular] {
            let heights = Self.allSizes.map { HeroStageLayout.captionHeight(form: form, dynamicTypeSize: $0) }
            #expect(heights == heights.sorted())
            // Kleine Textgrößen verkleinern die Bühne nicht unter das Normalmaß.
            #expect(HeroStageLayout.captionHeight(form: form, dynamicTypeSize: .xSmall)
                == HeroStageLayout.captionHeight(form: form, dynamicTypeSize: .large))
        }
    }
}

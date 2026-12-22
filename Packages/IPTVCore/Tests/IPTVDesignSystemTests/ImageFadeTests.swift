import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// B-898 R1: Leseregel für Text auf dem Bildauslauf (Plan 5.2). Der Test rechnet den Kontrast im
/// ungünstigsten Fall nach: ein rein weißes Testbild im dunklen Modus, ein rein schwarzes im hellen.
@Suite("Leinwand — Leseregel Bildauslauf (ImageFade)")
struct ImageFadeTests {
    /// Größter Textblock (zweizeiliger Titel samt Meta) und Bildhöhe eines iPhone-Szenenbilds.
    private static let imageHeight: CGFloat = 491
    private static let blockHeight: CGFloat = 140

    private static func fade(_ scheme: ColorScheme, increasedContrast: Bool = false) -> ImageFade {
        ImageFade(imageHeight: imageHeight, textBlockHeight: blockHeight, scheme: scheme, increasedContrast: increasedContrast)
    }

    @Test("Mindestdeckung an der Textoberkante: 76 % dunkel, 85 % hell, 90 % mit „Kontrast erhöhen“")
    func coverageAtTextTop() {
        #expect(ImageFade.coverageAtTextTop(scheme: .dark, increasedContrast: false) == 0.76)
        #expect(ImageFade.coverageAtTextTop(scheme: .light, increasedContrast: false) == 0.85)
        #expect(ImageFade.coverageAtTextTop(scheme: .dark, increasedContrast: true) == 0.90)
        #expect(ImageFade.coverageAtTextTop(scheme: .light, increasedContrast: true) == 0.90)
    }

    @Test("Der Auslauf liegt an der Textoberkante auf der Mindestdeckung und an der Bildunterkante bei 100 %")
    func stopsFollowTheRule() {
        for scheme in [ColorScheme.dark, .light] {
            let fade = Self.fade(scheme)
            let textTop = (Self.imageHeight - Self.blockHeight) / Self.imageHeight
            #expect(abs(fade.coverage(at: textTop) - ImageFade.coverageAtTextTop(scheme: scheme, increasedContrast: false)) < 1e-9)
            #expect(fade.coverage(at: 1) == 1)
            // Oberhalb des Textblocks läuft der Auslauf über eine weitere Blockhöhe auf 0 aus.
            let fadeStart = (Self.imageHeight - 2 * Self.blockHeight) / Self.imageHeight
            #expect(fade.coverage(at: fadeStart) == 0)
            #expect(fade.coverage(at: 0) == 0, "oberer Bildteil bleibt unberührt")
            // Dazwischen wächst die Deckung gleichmäßig und nie rückwärts.
            var previous = 0.0
            for step in 0...100 {
                let value = fade.coverage(at: CGFloat(step) / 100)
                #expect(value >= previous - 1e-12, "monoton bei \(step) %")
                previous = value
            }
        }
    }

    @Test("Textblock höher als das halbe Bild: der Auslauf beginnt am Bildanfang, Regel bleibt erfüllt")
    func tallBlockStartsAtTop() {
        let fade = ImageFade(imageHeight: 300, textBlockHeight: 200, scheme: .dark)
        #expect(fade.coverage(at: 0) == 0)
        #expect(abs(fade.coverage(at: (300 - 200) / 300) - 0.76) < 1e-9)
        #expect(fade.coverage(at: 1) == 1)
    }

    /// Weißes Testbild im dunklen Modus: ungünstigster Fall. Harte Grenze ist der Textkontrast
    /// (Sekundärtext ≥ 4,5:1, Primärtext ≥ 7:1); die Planwerte aus 5.2 stehen im Test darunter.
    @Test("Weißes Testbild, dunkel: Sekundärtext ≥ 4,5:1 und Primärtext ≥ 7:1 an der Textoberkante")
    func whiteImageDark() {
        let ratios = Self.ratiosAtTextTop(scheme: .dark, image: ContrastRGB(red: 1, green: 1, blue: 1), increasedContrast: false)
        #expect(ratios.secondary >= 4.5, "Sekundär \(ratios.secondary)")
        #expect(ratios.primary >= 7.0, "Primär \(ratios.primary)")
    }

    /// Plan 5.2 nennt für den dunklen Modus „Sekundärtext 5,0:1 und Primärtext 7,4:1“. Mit 75 % Deckung
    /// wurden das knapp verfehlt (7,33:1 und 4,96:1); die Deckung ist deshalb auf 76 % angehoben.
    @Test("Planwerte 5.2 (dunkel, weißes Bild): Primärtext ≥ 7,4:1 und Sekundärtext ≥ 5,0:1")
    func whiteImageDarkPlanValues() {
        let ratios = Self.ratiosAtTextTop(scheme: .dark, image: ContrastRGB(red: 1, green: 1, blue: 1), increasedContrast: false)
        #expect(ratios.primary >= 7.4, "Primär \(ratios.primary)")
        #expect(ratios.secondary >= 5.0, "Sekundär \(ratios.secondary)")
    }

    /// Schwarzes Testbild im hellen Modus: dieselbe Rechnung gespiegelt; dort gelten die normalen
    /// Textgrenzen (Plan nennt für Hell keine Zahl — 4,5:1 sekundär, 7:1 primär).
    @Test("Schwarzes Testbild, hell: Sekundärtext ≥ 4,5:1 und Primärtext ≥ 7:1 an der Textoberkante")
    func blackImageLight() {
        let ratios = Self.ratiosAtTextTop(scheme: .light, image: ContrastRGB(red: 0, green: 0, blue: 0), increasedContrast: false)
        #expect(ratios.secondary >= 4.5, "Sekundär \(ratios.secondary)")
        #expect(ratios.primary >= 7.0, "Primär \(ratios.primary)")
    }

    @Test("Bei „Kontrast erhöhen“ (90 %) ist der Kontrast in beiden ungünstigsten Fällen nicht schlechter")
    func increasedContrastIsNotWorse() {
        let cases: [(ColorScheme, ContrastRGB)] = [
            (.dark, ContrastRGB(red: 1, green: 1, blue: 1)),
            (.light, ContrastRGB(red: 0, green: 0, blue: 0))
        ]
        for (scheme, image) in cases {
            let normal = Self.ratiosAtTextTop(scheme: scheme, image: image, increasedContrast: false)
            let increased = Self.ratiosAtTextTop(scheme: scheme, image: image, increasedContrast: true)
            #expect(increased.primary >= normal.primary)
            #expect(increased.secondary >= normal.secondary)
        }
    }

    @Test("Innerhalb des Textblocks sinkt der Kontrast nirgends unter den Wert an der Oberkante")
    func contrastDoesNotDropInsideTheBlock() {
        for (scheme, image) in [(ColorScheme.dark, ContrastRGB(red: 1, green: 1, blue: 1)), (.light, ContrastRGB(red: 0, green: 0, blue: 0))] {
            let fade = Self.fade(scheme)
            let textTop = (Self.imageHeight - Self.blockHeight) / Self.imageHeight
            let atTop = Self.secondaryRatio(scheme: scheme, image: image, coverage: fade.coverage(at: textTop))
            for step in 0...20 {
                let location = textTop + (1 - textTop) * CGFloat(step) / 20
                let ratio = Self.secondaryRatio(scheme: scheme, image: image, coverage: fade.coverage(at: location))
                #expect(ratio >= atTop - 1e-9, "\(scheme) bei \(location)")
            }
        }
    }

    // MARK: - Plakat (B-992)

    /// S-Kurve: Leseregel an der Oberkante des Titelblocks, voll am Fuß, nie rückwärts, kein Knick.
    @Test("Plakat-Auslauf: Leseregel am Titelblock, weich und kurz", arguments: [
        (CGFloat(660), CGFloat(56)), (589.5, 56), (540, 52), (249, 24), (120, 12)
    ])
    func posterFade(height: CGFloat, overlap: CGFloat) {
        #expect(ImageFade.posterTitleOverlap(imageHeight: height) == overlap)
        for scheme in [ColorScheme.dark, .light] {
            for contrast in [false, true] {
                let fade = ImageFade(posterHeight: height, titleOverlap: overlap, scheme: scheme, increasedContrast: contrast)
                let required = ImageFade.coverageAtTextTop(scheme: scheme, increasedContrast: contrast)
                let textTop = (height - overlap) / height
                #expect(abs(fade.coverage(at: textTop) - required) < 1e-9)
                #expect(fade.coverage(at: textTop - 1.75 * overlap / height) < 1e-9)
                for step in 0...200 {
                    let location = textTop + (1 - textTop) * CGFloat(step) / 200
                    #expect(fade.coverage(at: location) >= required - 1e-9, "Deckung im ganzen Titelblock bei \(location)")
                }
                #expect(fade.coverage(at: 1) == 1)
                let values = (0...400).map { fade.coverage(at: CGFloat($0) / 400) }
                let steps = zip(values.dropFirst(), values).map { $0 - $1 }
                #expect(steps.allSatisfy { $0 >= -1e-12 }, "monoton")
                let bends = zip(steps.dropFirst(), steps).map { abs($0 - $1) }
                #expect((bends.max() ?? 1) < (steps.max() ?? 0) * 0.35, "kein sichtbarer Knick")
            }
        }
    }

    /// Knappes Leistenband: Auch bei 0 und 4 pt Überlappung bleibt der Auslauf monoton und ab dem Titel gedeckt.
    @Test("Plakat-Auslauf ohne oder mit winziger Überlappung", arguments: [CGFloat(0), 4])
    func posterFadeWithHardlyAnyOverlap(overlap: CGFloat) {
        for scheme in [ColorScheme.dark, .light] {
            let fade = ImageFade(posterHeight: 120, titleOverlap: overlap, scheme: scheme)
            let values = (0...1_000).map { fade.coverage(at: CGFloat($0) / 1_000) }
            #expect(zip(values.dropFirst(), values).allSatisfy { $0 >= $1 - 1e-12 })
            let required = ImageFade.coverageAtTextTop(scheme: scheme, increasedContrast: false)
            #expect(fade.coverage(at: (120 - overlap) / 120) >= required - 1e-9)
            #expect(fade.coverage(at: 1) == 1)
        }
    }

    @Test("Der Titelblock rückt nie in das Band für Statusleiste und Knöpfe")
    func posterOverlapRespectsTheClearance() {
        #expect(ImageFade.posterTitleOverlap(imageHeight: 120, clearance: 115) == 4)
        #expect(ImageFade.posterTitleOverlap(imageHeight: 100, clearance: 118) == 0)
    }

    // MARK: - Rechnung

    private static func secondaryRatio(scheme: ColorScheme, image: ContrastRGB, coverage: Double) -> Double {
        let floor = ContrastRGB(DesignTokens.background(for: scheme))
        let blended = image.blended(floor, alpha: coverage)
        return ContrastRGB.contrast(ContrastRGB(DesignTokens.secondaryText(for: scheme)), blended)
    }

    private static func ratiosAtTextTop(
        scheme: ColorScheme, image: ContrastRGB, increasedContrast: Bool
    ) -> (primary: Double, secondary: Double) {
        let fade = fade(scheme, increasedContrast: increasedContrast)
        let textTop = (imageHeight - blockHeight) / imageHeight
        let coverage = fade.coverage(at: textTop)
        let floor = ContrastRGB(DesignTokens.background(for: scheme))
        let blended = image.blended(floor, alpha: coverage)
        return (
            ContrastRGB.contrast(ContrastRGB(DesignTokens.primaryText(for: scheme)), blended),
            ContrastRGB.contrast(ContrastRGB(DesignTokens.secondaryText(for: scheme)), blended)
        )
    }
}

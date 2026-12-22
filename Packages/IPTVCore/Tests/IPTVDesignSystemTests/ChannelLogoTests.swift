import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import IPTVDesignSystem

/// B-900: Helligkeitsklasse, Anzeigegröße, Kachelton und Ladeweg der Senderlogos.
@Suite struct ChannelLogoToneTests {
    /// Vorgemischtes RGBA-Abbild: `opaque` Pixel in Farbe `rgb`, Rest durchsichtig.
    static func bytes(total: Int, opaque: Int, rgb: TestRGB, alpha: UInt8 = 255) -> [UInt8] {
        var out: [UInt8] = []
        for index in 0..<total {
            if index < opaque {
                let scale = Double(alpha) / 255
                out += [UInt8(Double(rgb.red) * scale), UInt8(Double(rgb.green) * scale),
                        UInt8(Double(rgb.blue) * scale), alpha]
            } else {
                out += [0, 0, 0, 0]
            }
        }
        return out
    }

    @Test func whiteOnClearIsLight() {
        #expect(ChannelLogoTone.classify(premultipliedRGBA: Self.bytes(total: 100, opaque: 40, rgb: TestRGB(255, 255, 255))) == .lightOnClear)
    }

    @Test func blackOnClearIsDark() {
        #expect(ChannelLogoTone.classify(premultipliedRGBA: Self.bytes(total: 100, opaque: 40, rgb: TestRGB(10, 10, 10))) == .darkOnClear)
    }

    @Test func colouredOnClearIsNeutral() {
        #expect(ChannelLogoTone.classify(premultipliedRGBA: Self.bytes(total: 100, opaque: 40, rgb: TestRGB(230, 120, 30))) == .neutral)
    }

    @Test func opaqueWhiteIsNeutral() {
        // Deckend: bringt den eigenen Hintergrund mit, die Kachel scheint nicht durch.
        #expect(ChannelLogoTone.classify(premultipliedRGBA: Self.bytes(total: 100, opaque: 100, rgb: TestRGB(255, 255, 255))) == .neutral)
    }

    @Test func justBelowClearShareIsNeutral() {
        #expect(ChannelLogoTone.classify(premultipliedRGBA: Self.bytes(total: 100, opaque: 86, rgb: TestRGB(255, 255, 255))) == .neutral)
        #expect(ChannelLogoTone.classify(premultipliedRGBA: Self.bytes(total: 100, opaque: 85, rgb: TestRGB(255, 255, 255))) == .lightOnClear)
    }

    @Test func semiTransparentWhiteStaysLight() {
        // Vorgemischt: halbdurchsichtiges Weiß muss als Weiß erkannt werden, nicht als Grau.
        #expect(ChannelLogoTone.classify(premultipliedRGBA: Self.bytes(total: 100, opaque: 40, rgb: TestRGB(255, 255, 255), alpha: 128)) == .lightOnClear)
    }

    @Test func mixedWhiteAndColourIsNeutral() {
        var bytes = Self.bytes(total: 100, opaque: 30, rgb: TestRGB(255, 255, 255))
        let colour = Self.bytes(total: 10, opaque: 10, rgb: TestRGB(200, 30, 30))
        bytes.replaceSubrange(120..<160, with: colour)
        #expect(ChannelLogoTone.classify(premultipliedRGBA: bytes) == .neutral)
    }

    @Test func emptyIsNeutral() {
        #expect(ChannelLogoTone.classify(premultipliedRGBA: []) == .neutral)
        #expect(ChannelLogoTone.classify(premultipliedRGBA: Self.bytes(total: 100, opaque: 0, rgb: TestRGB(0, 0, 0))) == .neutral)
    }

    @Test func classifiesARealCGImage() throws {
        let image = try #require(ChannelLogoTestImages.image(width: 100, height: 41, fill: TestRGB(255, 255, 255), coverage: 0.5))
        #expect(ChannelLogoTone.classify(image) == .lightOnClear)
    }

    @Test func plateAppearsOnlyWhereTheLogoWouldVanish() {
        #expect(ChannelLogoTone.lightOnClear.plate(for: .light) == DesignTokens.channelLogoContrastGround(for: .light))
        #expect(ChannelLogoTone.lightOnClear.plate(for: .dark) == nil)
        #expect(ChannelLogoTone.darkOnClear.plate(for: .dark) == DesignTokens.channelLogoContrastGround(for: .dark))
        #expect(ChannelLogoTone.darkOnClear.plate(for: .light) == nil)
        #expect(ChannelLogoTone.neutral.plate(for: .light) == nil)
        #expect(ChannelLogoTone.neutral.plate(for: .dark) == nil)
    }

    @Test func contrastGroundsAreTheDecidedColours() {
        // Nutzerentscheid 2026-11-18: warmes Tiefbraun hell, helle erhöhte Fläche dunkel.
        #expect(DesignTokens.channelLogoContrastGround(for: .light) == DesignTokens.primaryText(for: .light))
        #expect(DesignTokens.channelLogoContrastGround(for: .dark) == DesignTokens.elevatedBackground(for: .light))
    }

    @Test func plateConstantsMatchTheDesignTokens() {
        #expect(ChannelLogoTone.lightLogoGround == Self.channels(DesignTokens.channelLogoContrastGround(for: .light)))
        #expect(ChannelLogoTone.darkLogoGround == Self.channels(DesignTokens.channelLogoContrastGround(for: .dark)))
    }

    static func channels(_ color: Color) -> [Double] {
        let resolved = UIColor(color)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return [Double(red), Double(green), Double(blue)].map { ($0 * 255).rounded() / 255 }
    }
}

/// F1 (Fassung 2, Nutzerentscheid 2026-11-28): Das Plättchen steht, wo das Logo darauf nach dem
/// Zusammensetzen besser zu sehen ist als auf dem Boden.
@Suite struct ChannelLogoCompositeContrastTests {
    /// Weiß bzw. Schwarz auf durchsichtigem Grund, 40 % der Pixel gedeckt, mit Deckkraft `alpha`.
    static func tone(_ rgb: UInt8, alpha: UInt8) -> ChannelLogoTone {
        ChannelLogoTone.classify(premultipliedRGBA:
            ChannelLogoToneTests.bytes(total: 100, opaque: 40, rgb: TestRGB(rgb, rgb, rgb), alpha: alpha))
    }

    static func contrast(_ rgb: Double, alpha: UInt8, ground: [Double]) -> Double {
        ChannelLogoTone.compositeContrast(color: [rgb, rgb, rgb], alpha: Double(alpha) / 255, ground: ground)
    }

    static let alphas: [UInt8] = [255, 200, 128, 100, 84, 60, 40, 33, 32]

    /// (a) Jedes Muster mit Plättchen ist darauf kontrastreicher als auf dem Boden.
    @Test(arguments: [255, 200, 128, 100, 84, 60, 40, 33, 32] as [UInt8])
    func everyPatternWithAPlateIsBetterOnThePlateThanOnTheFloor(alpha: UInt8) {
        #expect(Self.tone(255, alpha: alpha) == .lightOnClear)
        #expect(Self.contrast(1, alpha: alpha, ground: ChannelLogoTone.lightLogoGround)
            > Self.contrast(1, alpha: alpha, ground: ChannelLogoTone.lightModeFloor))
        #expect(Self.tone(10, alpha: alpha) == .darkOnClear)
        let black = 10.0 / 255
        #expect(Self.contrast(black, alpha: alpha, ground: ChannelLogoTone.darkLogoGround)
            > Self.contrast(black, alpha: alpha, ground: ChannelLogoTone.darkModeFloor))
    }

    /// (b) Ab den Grenzen 84 (hell) bzw. 111 (dunkel) von 255 erreicht das Logo auf dem Plättchen 3:1.
    @Test func fromTheBoundariesOnThePlateReachesThreeToOne() {
        #expect(Self.contrast(1, alpha: 84, ground: ChannelLogoTone.lightLogoGround) >= 3)
        #expect(Self.contrast(1, alpha: 83, ground: ChannelLogoTone.lightLogoGround) < 3)
        let black = 10.0 / 255
        #expect(Self.contrast(black, alpha: 111, ground: ChannelLogoTone.darkLogoGround) >= 3)
        #expect(Self.contrast(black, alpha: 110, ground: ChannelLogoTone.darkLogoGround) < 3)
        for alpha in stride(from: 111, through: 255, by: 1) {
            let value = UInt8(alpha)
            #expect(Self.contrast(1, alpha: value, ground: ChannelLogoTone.lightLogoGround) >= 3, "hell \(alpha)")
            #expect(Self.contrast(black, alpha: value, ground: ChannelLogoTone.darkLogoGround) >= 3, "dunkel \(alpha)")
        }
    }

    /// (c) Darunter sind die erreichten Werte eine bekannte, dokumentierte Grenze.
    @Test func belowTheBoundariesTheReachedValuesAreTheDocumentedLimit() {
        let black = 10.0 / 255
        // Deckkraft 40: Weiß 1,62:1 und Schwarz 1,42:1 auf dem Plättchen (frei auf dem Boden: rund 1,1:1).
        #expect(abs(Self.contrast(1, alpha: 40, ground: ChannelLogoTone.lightLogoGround) - 1.62) < 0.01)
        #expect(abs(Self.contrast(black, alpha: 40, ground: ChannelLogoTone.darkLogoGround) - 1.42) < 0.01)
        // Deckkraft 32 (unterste Grenze): 1,45:1 bzw. 1,32:1.
        #expect(abs(Self.contrast(1, alpha: 32, ground: ChannelLogoTone.lightLogoGround) - 1.45) < 0.01)
        #expect(abs(Self.contrast(black, alpha: 32, ground: ChannelLogoTone.darkLogoGround) - 1.32) < 0.01)
    }

    @Test func plateAndFloorConstantsMatchTheDesignTokens() {
        #expect(ChannelLogoTone.lightModeFloor == ChannelLogoToneTests.channels(DesignTokens.background(for: .light)))
        #expect(ChannelLogoTone.darkModeFloor == ChannelLogoToneTests.channels(DesignTokens.background(for: .dark)))
    }

    @Test func opaqueLogosKeepTheirClassOverAllOldCases() {
        // Deckende Pixel sind auf dem Plättchen immer besser; die bisherigen Klassifizierungsfälle bleiben.
        let white = TestRGB(255, 255, 255)
        #expect(ChannelLogoTone.classify(premultipliedRGBA: ChannelLogoToneTests.bytes(total: 100, opaque: 40, rgb: white)) == .lightOnClear)
        #expect(ChannelLogoTone.classify(premultipliedRGBA: ChannelLogoToneTests.bytes(total: 100, opaque: 40, rgb: TestRGB(10, 10, 10))) == .darkOnClear)
        #expect(ChannelLogoTone.classify(premultipliedRGBA: ChannelLogoToneTests.bytes(total: 100, opaque: 40, rgb: TestRGB(230, 120, 30))) == .neutral)
        #expect(ChannelLogoTone.classify(premultipliedRGBA: ChannelLogoToneTests.bytes(total: 100, opaque: 100, rgb: white)) == .neutral)
        #expect(ChannelLogoTone.classify(premultipliedRGBA: ChannelLogoToneTests.bytes(total: 100, opaque: 85, rgb: white)) == .lightOnClear)
        #expect(ChannelLogoTone.classify(premultipliedRGBA: ChannelLogoToneTests.bytes(total: 100, opaque: 86, rgb: white)) == .neutral)
        // Jeder deckende Grauwert behält seine Klasse nach den Helligkeitsschwellen.
        for value in 0...255 {
            let tone = ChannelLogoTone.classify(premultipliedRGBA:
                ChannelLogoToneTests.bytes(total: 100, opaque: 40, rgb: TestRGB(UInt8(value), UInt8(value), UInt8(value))))
            let gray = Double(value) / 255
            let expected: ChannelLogoTone = gray >= ChannelLogoTone.lightLuminance ? .lightOnClear
                : gray <= ChannelLogoTone.darkLuminance ? .darkOnClear : .neutral
            #expect(tone == expected, "Grau \(value)")
        }
    }

    /// **Deckende Schwellenfälle** (Plan 5.1): Grau direkt neben den Helligkeitsschwellen, voll deckend und
    /// auf durchsichtigem Grund, bleibt neutral und steht frei auf dem Boden — dort rund 1,5:1, kein
    /// Rückschritt gegen die alte Kachel (dunkel 1,2:1). Das sind die **zwei dokumentierten deckenden
    /// Grenzfälle**, keine Untergrenze für alle neutralen Logos (dazu der schwach deckende Fall unten).
    @Test func opaqueThresholdCasesAreDocumentedAtAboutOnePointFive() {
        let lightGround = Self.boden(0xF6, 0xF4, 0xF0)
        let darkGround = Self.boden(0x15, 0x12, 0x0F)
        // Grau 203/255 knapp unter der Hell-Schwelle, auf dem hellen Boden.
        #expect(Self.tone(203, alpha: 255) == .neutral)
        let onLight = Self.contrast(203.0 / 255, alpha: 255, ground: lightGround)
        #expect(abs(onLight - 1.48) < 0.02)
        // Grau 52/255 knapp über der Dunkel-Schwelle, auf dem dunklen Boden.
        #expect(Self.tone(52, alpha: 255) == .neutral)
        let onDark = Self.contrast(52.0 / 255, alpha: 255, ground: darkGround)
        #expect(abs(onDark - 1.50) < 0.02)
    }

    /// **Neutraler, schwach deckender Fall:** Striche mit Deckkraft 31 liegen unter `clearAlpha` (32) und
    /// zählen als durchsichtig. Das Logo ist neutral, steht frei und erreicht auf dem hellen Boden nur rund
    /// 1,01:1 — praktisch unsichtbar. Bekannte, dokumentierte Grenze der Schwellen (die Schwellen bleiben).
    @Test func weaklyCoveredNeutralCaseBelowClearAlphaIsAboutOnePointZeroOne() {
        #expect(ChannelLogoTone.clearAlpha == 32)
        #expect(Self.tone(255, alpha: 31) == .neutral)
        #expect(Self.tone(10, alpha: 31) == .neutral)
        let onLight = Self.contrast(1, alpha: 31, ground: Self.boden(0xF6, 0xF4, 0xF0))
        #expect(abs(onLight - 1.01) < 0.01)
    }

    static func boden(_ red: Int, _ green: Int, _ blue: Int) -> [Double] {
        [red, green, blue].map { Double($0) / 255 }
    }
}

@Suite struct ChannelLogoLayoutTests {
    /// Zeilenfeld ab Klasse M: 96 × 64, frei stehend.
    static let wide = LogoFieldMetrics.slot(role: .row, class: .regular)

    @Test func flatHundredPixelLogoIsCappedOnIPhone() {
        // 100 × 41 px, @3x, Deckel 2: höchstens 2/3 pt je Pixel → 66,7 × 27,3 pt.
        let size = ChannelLogoLayout.displaySize(
            pixelSize: CGSize(width: 100, height: 41), slot: Self.wide, displayScale: 3, maxUpscale: 2
        )
        #expect(abs(size.width - 66.67) < 0.01)
        #expect(abs(size.height - 27.33) < 0.01)
    }

    @Test func flatHundredPixelLogoFillsWidthOnIPad() {
        // @2x, Deckel 2: 1 pt je Pixel erlaubt, die Feldbreite (96 pt) begrenzt → 96 × 39,4 pt.
        let size = ChannelLogoLayout.displaySize(
            pixelSize: CGSize(width: 100, height: 41), slot: Self.wide, displayScale: 2, maxUpscale: 2
        )
        #expect(abs(size.width - 96) < 0.01)
        #expect(abs(size.height - 39.36) < 0.01)
    }

    @Test func largeSquareLogoFitsTheHeight() {
        let size = ChannelLogoLayout.displaySize(
            pixelSize: CGSize(width: 600, height: 600), slot: Self.wide, displayScale: 3
        )
        #expect(size == CGSize(width: 64, height: 64))
    }

    @Test func largeWideLogoFitsTheWidth() {
        let size = ChannelLogoLayout.displaySize(
            pixelSize: CGSize(width: 900, height: 300), slot: Self.wide, displayScale: 3
        )
        #expect(size == CGSize(width: 96, height: 32))
    }

    @Test func tallLogoFitsTheHeight() {
        let size = ChannelLogoLayout.displaySize(
            pixelSize: CGSize(width: 300, height: 600), slot: Self.wide, displayScale: 3
        )
        #expect(size == CGSize(width: 32, height: 64))
    }

    @Test func plateInsetShrinksTheFittingArea() {
        // Auf dem Plättchen 4 pt Einrückung: Feld 96 × 64 → 88 × 56.
        let size = ChannelLogoLayout.displaySize(
            pixelSize: CGSize(width: 600, height: 600), slot: Self.wide, onPlate: true, displayScale: 3
        )
        #expect(size == CGSize(width: 56, height: 56))
        #expect(Self.wide.plateContentSize == CGSize(width: 88, height: 56))
        // B-904: „Feld ohne Innenrand“ bleibt die volle Feldgröße.
        #expect(Self.wide.contentSize == CGSize(width: 96, height: 64))
    }

    @Test func smallerCapShrinksFurther() {
        let size = ChannelLogoLayout.displaySize(
            pixelSize: CGSize(width: 100, height: 41), slot: Self.wide, displayScale: 3, maxUpscale: 1.5
        )
        #expect(abs(size.width - 50) < 0.01)
    }

    @Test func degenerateInputsGiveZero() {
        #expect(ChannelLogoLayout.displaySize(pixelSize: .zero, slot: Self.wide, displayScale: 3) == .zero)
        #expect(ChannelLogoLayout.displaySize(pixelSize: CGSize(width: 10, height: 10), slot: Self.wide, displayScale: 0) == .zero)
        let empty = ChannelLogoSlot(width: 10, height: 10, plateInset: 8, plateRadius: 2, clipRadius: 1)
        #expect(ChannelLogoLayout.displaySize(pixelSize: CGSize(width: 10, height: 10), slot: empty, onPlate: true, displayScale: 3) == .zero)
    }
}

@Suite struct LogoFieldMetricsTests {
    static let classes: [LogoFieldClass] = [.small, .regular, .tv]

    @Test func tableMatchesPlan52() {
        #expect(LogoFieldMetrics.field(role: .row, class: .small) == CGSize(width: 72, height: 48))
        #expect(LogoFieldMetrics.field(role: .row, class: .regular) == CGSize(width: 96, height: 64))
        #expect(LogoFieldMetrics.field(role: .row, class: .tv) == CGSize(width: 144, height: 96))
        #expect(LogoFieldMetrics.field(role: .rowAccessibility, class: .small) == CGSize(width: 48, height: 48))
        #expect(LogoFieldMetrics.field(role: .rowAccessibility, class: .regular) == CGSize(width: 48, height: 48))
        #expect(LogoFieldMetrics.field(role: .compact, class: .small) == CGSize(width: 60, height: 40))
        #expect(LogoFieldMetrics.field(role: .compact, class: .regular) == CGSize(width: 72, height: 48))
        #expect(LogoFieldMetrics.field(role: .compact, class: .tv) == CGSize(width: 96, height: 64))
        #expect(LogoFieldMetrics.field(role: .small, class: .small) == CGSize(width: 48, height: 32))
        #expect(LogoFieldMetrics.field(role: .small, class: .regular) == CGSize(width: 48, height: 32))
        #expect(LogoFieldMetrics.field(role: .banner, class: .tv) == CGSize(width: 144, height: 96))
        #expect(LogoFieldMetrics.field(role: .playerHeader, class: .tv) == CGSize(width: 120, height: 80))
    }

    @Test func everyFieldIsThreeToTwoAndAMultipleOfFour() {
        for role in LogoFieldRole.allCases {
            for fieldClass in Self.classes where LogoFieldMetrics.isDefined(role: role, class: fieldClass) {
                let size = LogoFieldMetrics.field(role: role, class: fieldClass)
                #expect(size.width.truncatingRemainder(dividingBy: 4) == 0, "\(role) \(fieldClass)")
                #expect(size.height.truncatingRemainder(dividingBy: 4) == 0, "\(role) \(fieldClass)")
                if role == .rowAccessibility {
                    continue
                }
                #expect(size.width / size.height == 1.5, "\(role) \(fieldClass)")
            }
        }
    }

    /// F2: 48 × 48 bei Bedienungshilfe-Schrift ist die einzige benannte Ausnahme vom 3:2.
    @Test func accessibilityRowIsTheOnlyNonThreeToTwoField() {
        var exceptions: [LogoFieldRole] = []
        for role in LogoFieldRole.allCases {
            for fieldClass in Self.classes where LogoFieldMetrics.isDefined(role: role, class: fieldClass) {
                let size = LogoFieldMetrics.field(role: role, class: fieldClass)
                if size.width / size.height != 1.5, !exceptions.contains(role) { exceptions.append(role) }
            }
        }
        #expect(exceptions == [.rowAccessibility])
        #expect(LogoFieldMetrics.field(role: .rowAccessibility, class: .small) == CGSize(width: 48, height: 48))
    }

    @Test func rowFieldsReadControlMetrics() {
        #expect(LogoFieldMetrics.field(role: .row, class: .small) == ControlMetrics.phone.logoField)
        #expect(LogoFieldMetrics.field(role: .row, class: .regular) == ControlMetrics.pad.logoField)
        #expect(LogoFieldMetrics.field(role: .row, class: .tv) == ControlMetrics.tv.logoField)
    }

    @Test func fieldsFitRowAndGridColumn() {
        // Zeile: Feld höchstens so hoch wie die Mindesthöhe minus Innenabstand 2 × 12 (Plan 6.2).
        #expect(LogoFieldMetrics.field(role: .row, class: .small).height + 24 <= ControlMetrics.phone.channelRowMinHeight)
        #expect(LogoFieldMetrics.field(role: .row, class: .regular).height + 24 <= ControlMetrics.pad.channelRowMinHeight)
        #expect(LogoFieldMetrics.field(role: .row, class: .tv).height + 32 <= ControlMetrics.tv.channelRowMinHeight)
        // Rasterspalte (Plan 7.1): Feld passt in Senderspalte 84 / 120 / 300 und Spurhöhe 72 / 80 / 116.
        #expect(LogoFieldMetrics.field(role: .compact, class: .small).width < 84)
        #expect(LogoFieldMetrics.field(role: .compact, class: .regular).width < 120)
        #expect(LogoFieldMetrics.field(role: .compact, class: .tv).width < 300)
        #expect(LogoFieldMetrics.field(role: .compact, class: .small).height < 72)
        #expect(LogoFieldMetrics.field(role: .compact, class: .regular).height < 80)
        #expect(LogoFieldMetrics.field(role: .compact, class: .tv).height < 116)
    }

    @Test func classFollowsWindowWidthAndGridWidth() {
        #expect(LogoFieldClass(windowWidth: 519) == .small)
        #expect(LogoFieldClass(windowWidth: 520) == .regular)
        #expect(LogoFieldClass(windowWidth: 100, isTV: true) == .tv)
        // F4: Raster nach verfügbarer Rasterbreite, Schwelle 700 — bei 520…699 bleibt es kompakt.
        #expect(LogoFieldClass(gridWidth: 699) == .small)
        #expect(LogoFieldClass(gridWidth: 700) == .regular)
        #expect(LogoFieldClass(gridWidth: 600) == .small)
        #expect(LogoFieldClass(gridWidth: 100, isTV: true) == .tv)
    }

    /// Auf dem Apple TV gilt jede Breite als TV-Klasse — das Feld der gemeinsamen
    /// Zeilen ist dort 144 × 96, nie S oder M. (Die tvOS-Verzweigung von `forPlatform` läuft in diesem
    /// iOS-Testlauf nicht; sie ruft genau `init(windowWidth:isTV: true)`, hier für alle Breiten geprüft, und
    /// ist im tvOS-Build und im Simulatorbild belegt.)
    @Test(arguments: [0, 340, 519, 520, 780, 1100, 1920] as [CGFloat])
    func tvAlwaysResolvesToTheTVClassAndTheRowField(width: CGFloat) {
        #expect(LogoFieldClass(windowWidth: width, isTV: true) == .tv)
        let slot = LogoFieldMetrics.slot(role: .row, class: LogoFieldClass(windowWidth: width, isTV: true))
        #expect(slot.contentSize == CGSize(width: 144, height: 96))
    }

    @Test func platformResolutionFollowsTheWidthOutsideTV() {
        #if !os(tvOS)
        #expect(LogoFieldClass.forPlatform(windowWidth: 0) == .small)
        #expect(LogoFieldClass.forPlatform(windowWidth: 519) == .small)
        #expect(LogoFieldClass.forPlatform(windowWidth: 520) == .regular)
        #endif
    }

    @Test func slotCarriesRadiiInsetAndAlignment() {
        let touch = LogoFieldMetrics.slot(role: .row, class: .regular)
        #expect(touch.plateInset == 4 && touch.plateRadius == 8 && touch.clipRadius == 4)
        #expect(touch.alignment == .center)
        let tv = LogoFieldMetrics.slot(role: .row, class: .tv, alignment: .leading)
        #expect(tv.plateInset == 8 && tv.plateRadius == 16 && tv.clipRadius == 8)
        #expect(tv.alignment == .leading)
    }
}

@Suite struct ChannelLogoStoreTests {
    @MainActor
    static func store(loader: @escaping @Sendable (URL) async throws -> Data) -> ChannelLogoStore {
        ChannelLogoStore(preheater: PosterImagePreheater(
            failureLifetime: ChannelLogoStore.failureLifetime,
            byteLoadLimit: ChannelLogoStore.byteLoadLimit,
            byteLoader: loader
        ))
    }

    @MainActor
    @Test func loadsClassifiesAndServesSynchronouslyAfterwards() async throws {
        let png = try #require(ChannelLogoTestImages.png(width: 100, height: 41, fill: TestRGB(255, 255, 255), coverage: 0.5))
        let counter = ByteLoadCounter(data: png)
        let store = Self.store { try await counter.load($0) }
        let url = try #require(URL(string: "https://example.com/logo-\(UUID()).png"))

        #expect(store.cachedLogo(for: url, requiredPixelSize: 216) == nil)
        guard case let .loaded(logo) = await store.load(url: url, requiredPixelSize: 216) else {
            Issue.record("Logo nicht geladen")
            return
        }
        #expect(logo.tone == .lightOnClear)
        #expect(logo.image.width == 100)
        #expect(store.cachedLogo(for: url, requiredPixelSize: 216)?.tone == .lightOnClear)
        // Zweiter Abruf kommt aus dem Speicher, nicht aus dem Netz.
        _ = await store.load(url: url, requiredPixelSize: 216)
        #expect(await counter.count == 1)
    }

    @MainActor
    @Test func deadAddressIsRememberedWithoutAnotherNetworkAttempt() async throws {
        let counter = ByteLoadCounter(error: URLError(.cannotConnectToHost))
        let store = Self.store { try await counter.load($0) }
        let url = try #require(URL(string: "https://example.com/dead-\(UUID()).png"))

        #expect(!store.isKnownUnavailable(url))
        guard case .unavailable = await store.load(url: url, requiredPixelSize: 216) else {
            Issue.record("Tote Adresse nicht als unerreichbar gemeldet")
            return
        }
        #expect(store.isKnownUnavailable(url))
        guard case .unavailable = await store.load(url: url, requiredPixelSize: 216) else {
            Issue.record("Zweiter Versuch nicht aus dem Merker beantwortet")
            return
        }
        #expect(await counter.count == 1)

        store.clearRememberedFailures()
        #expect(!store.isKnownUnavailable(url))
    }

    @MainActor
    @Test func undecodableBytesAreUnavailable() async throws {
        let store = Self.store { _ in Data("<html>404</html>".utf8) }
        let url = try #require(URL(string: "https://example.com/html-\(UUID()).png"))
        guard case .unavailable = await store.load(url: url, requiredPixelSize: 216) else {
            Issue.record("Fehlerseite nicht als unerreichbar gemeldet")
            return
        }
        #expect(store.isKnownUnavailable(url))
    }

    @MainActor
    @Test func cancelledLoadIsNotAFailure() async throws {
        let png = try #require(ChannelLogoTestImages.png(width: 10, height: 10, fill: TestRGB(0, 0, 0), coverage: 1))
        let counter = ByteLoadCounter(data: png, delay: .seconds(5))
        let store = Self.store { try await counter.load($0) }
        let url = try #require(URL(string: "https://example.com/cancel-\(UUID()).png"))

        // Das Ergebnis trägt ein `CGImage` und ist nicht `Sendable` — die Aufgabe meldet deshalb
        // nur, ob es ein Abbruch war.
        let task = Task { @MainActor () -> Bool in
            if case .cancelled = await store.load(url: url, requiredPixelSize: 216) { return true }
            return false
        }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        #expect(await task.value, "Abbruch nicht als Abbruch gemeldet")
        #expect(!store.isKnownUnavailable(url))
    }

    @MainActor
    @Test func sharedStoreUsesItsOwnSmallerGate() {
        #expect(ChannelLogoStore.byteLoadLimit == 4)
        #expect(ChannelLogoStore.failureLifetime == .seconds(300))
        #expect(ChannelLogoStore.shared.preheater !== PosterImagePreheater.shared)
    }
}

/// Synthetische Prüfbilder: links `coverage` Anteil in Farbe `fill`, rechts durchsichtig.
enum ChannelLogoTestImages {
    static func image(width: Int, height: Int, fill: TestRGB, coverage: Double) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: CGFloat(fill.red) / 255, green: CGFloat(fill.green) / 255,
                             blue: CGFloat(fill.blue) / 255, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: Double(width) * coverage, height: Double(height)))
        return context.makeImage()
    }

    static func png(width: Int, height: Int, fill: TestRGB, coverage: Double) -> Data? {
        guard let image = image(width: width, height: height, fill: fill, coverage: coverage) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.png.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}

/// Farbe eines Prüfbilds (statt eines Dreier-Tupels, SwiftLint `large_tuple`).
struct TestRGB {
    let red: UInt8
    let green: UInt8
    let blue: UInt8

    init(_ red: UInt8, _ green: UInt8, _ blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

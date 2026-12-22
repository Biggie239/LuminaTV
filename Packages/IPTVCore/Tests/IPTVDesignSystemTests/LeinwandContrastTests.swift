import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// B-898 R1: Kontrast aller Paarungen aus Plan 5.1 und die Wärme-Regel für Böden und Flächen.
///
/// Gerechnet wird der **ungerundete** Wert gegen die Mindestgrenze der Paarung. Zusätzlich wird der
/// Planwert (auf eine Stelle gerundet in der Tabelle) mit 0,06 Toleranz festgenagelt — so fällt auf,
/// wenn ein Farbwert driftet, auch wenn die Mindestgrenze noch hält. Ein Wert, der die Grenze nicht
/// erreicht, wird gemeldet, nie stillschweigend geändert.
@Suite("Leinwand — Kontrast und Wärme (5.1)")
struct LeinwandContrastTests {
    private enum Ground: String, CaseIterable {
        case floor = "Boden"
        case surface = "Fläche"
        case surface2 = "Fläche 2"

        func color(_ scheme: ColorScheme) -> Color {
            switch self {
            case .floor: DesignTokens.background(for: scheme)
            case .surface: DesignTokens.elevatedBackground(for: scheme)
            case .surface2: DesignTokens.surface2(for: scheme)
            }
        }
    }

    /// Eine Zelle der Tabellen aus 5.1: Vordergrund auf Untergrund, Planwert, Mindestgrenze.
    private struct Pair {
        let name: String
        let scheme: ColorScheme
        let foreground: Color
        let ground: Ground
        let planned: Double
        let minimum: Double
    }

    /// Planwerte einer Zeile aus 5.1 je Untergrund; `nil` heißt: Paarung steht nicht in der Tabelle.
    private struct Planned {
        let floor: Double?
        let surface: Double?
        let surface2: Double?

        init(floor: Double? = nil, surface: Double? = nil, surface2: Double? = nil) {
            self.floor = floor
            self.surface = surface
            self.surface2 = surface2
        }
    }

    private static func textPairs(
        _ name: String, _ scheme: ColorScheme, _ foreground: Color, _ planned: Planned, minimum: Double
    ) -> [Pair] {
        [(Ground.floor, planned.floor), (.surface, planned.surface), (.surface2, planned.surface2)]
            .compactMap { ground, value in
                value.map { Pair(name: name, scheme: scheme, foreground: foreground, ground: ground, planned: $0, minimum: minimum) }
            }
    }

    /// Alle Paarungen der beiden Tabellen. Mindestgrenzen: Primär- und Sekundärtext, Akzent und
    /// Tertiärtext 4,5:1 (Text, WCAG AA); Statusrot auf Flächen 3:1 (nur Punkt oder Linie, WCAG 1.4.11).
    private static let pairs: [Pair] = {
        var all: [Pair] = []
        // Dunkel
        let dark = ColorScheme.dark
        all += textPairs("Text primär", dark, DesignTokens.primaryText(for: dark), Planned(floor: 16.3, surface: 13.3, surface2: 10.9), minimum: 4.5)
        all += textPairs("Text sekundär", dark, DesignTokens.secondaryText(for: dark), Planned(floor: 11.1, surface: 9.0, surface2: 7.4), minimum: 4.5)
        all += textPairs("Text tertiär", dark, DesignTokens.tertiaryText(for: dark), Planned(floor: 7.2, surface: 5.8, surface2: 4.8), minimum: 4.5)
        all += textPairs("Akzent", dark, DesignTokens.accent(for: dark), Planned(floor: 10.6, surface: 8.6, surface2: 7.1), minimum: 4.5)
        all += textPairs("Statusrot Text", dark, DesignTokens.statusRed(for: dark), Planned(floor: 5.5), minimum: 4.5)
        all += textPairs("Statusrot Punkt", dark, DesignTokens.statusRed(for: dark), Planned(surface: 4.45), minimum: 3.0)
        // Hell
        let light = ColorScheme.light
        all += textPairs("Text primär", light, DesignTokens.primaryText(for: light), Planned(floor: 16.1, surface: 17.4, surface2: 14.5), minimum: 4.5)
        all += textPairs("Text sekundär", light, DesignTokens.secondaryText(for: light), Planned(floor: 6.8, surface: 7.3, surface2: 6.1), minimum: 4.5)
        all += textPairs("Text tertiär", light, DesignTokens.tertiaryText(for: light), Planned(floor: 5.1, surface: 5.5, surface2: 4.6), minimum: 4.5)
        all += textPairs("Akzent", light, DesignTokens.accent(for: light), Planned(floor: 5.3, surface: 5.8, surface2: 4.8), minimum: 4.5)
        all += textPairs("Statusrot Text", light, DesignTokens.statusRed(for: light), Planned(floor: 5.9), minimum: 4.5)
        return all
    }()

    @Test("Jede Paarung aus 5.1 erreicht ihre Mindestgrenze (ungerundet)")
    func everyPairMeetsItsMinimum() {
        #expect(!Self.pairs.isEmpty)
        for pair in Self.pairs {
            let ratio = ContrastRGB.contrast(pair.foreground, pair.ground.color(pair.scheme))
            #expect(
                ratio >= pair.minimum,
                "\(pair.name) auf \(pair.ground.rawValue) (\(pair.scheme)): \(ratio) < \(pair.minimum)"
            )
        }
    }

    @Test("Die gerechneten Werte entsprechen den Planwerten aus 5.1 (±0,06)")
    func measuredValuesMatchThePlan() {
        for pair in Self.pairs {
            let ratio = ContrastRGB.contrast(pair.foreground, pair.ground.color(pair.scheme))
            #expect(
                abs(ratio - pair.planned) <= 0.06,
                "\(pair.name) auf \(pair.ground.rawValue) (\(pair.scheme)): gemessen \(ratio), Plan \(pair.planned)"
            )
        }
    }

    @Test("Bedienkontur (controlOutline) hält ≥ 3:1 gegen Boden, Fläche und Fläche 2 in beiden Modi")
    func controlOutlineContrast() {
        for scheme in [ColorScheme.light, .dark] {
            for ground in Ground.allCases {
                let ratio = ContrastRGB.contrast(DesignTokens.controlOutline(for: scheme), ground.color(scheme))
                #expect(ratio >= 3.0, "\(ground.rawValue) \(scheme): \(ratio)")
            }
        }
    }

    @Test("Die Zierlinie separator(for:) ist dagegen keine Bedienkontur und bleibt leise")
    func separatorIsDecorationOnly() {
        #expect(ContrastRGB.contrast(DesignTokens.separator(for: .dark), DesignTokens.elevatedBackground(for: .dark)) < 3.0)
    }

    @Test("Beschriftung auf Aktion (#1a140c auf #ffb54d) hält 10,4:1")
    func labelOnAction() {
        let ratio = ContrastRGB.contrast(DesignTokens.onAction, DesignTokens.actionFill)
        #expect(ratio >= 4.5)
        #expect(abs(ratio - 10.4) <= 0.06, "gemessen \(ratio)")
    }

    @Test("Deaktivierte Aktion (#3a2005 auf #d99a4d) hält 6,25:1 — bestehender Wert")
    func labelOnDisabledAction() {
        let ratio = ContrastRGB.contrast(DesignTokens.ctaForeground, DesignTokens.ctaDisabledFill)
        #expect(ratio >= 4.5)
        #expect(abs(ratio - 6.25) <= 0.06, "gemessen \(ratio)")
    }

    @Test("Altersfreigabe (Weiß auf #b81c17) hält 6,5:1 — bestehender Wert")
    func ageRating() {
        let ratio = ContrastRGB.contrast(.white, DesignTokens.ageRatingFill)
        #expect(ratio >= 4.5)
        #expect(abs(ratio - 6.5) <= 0.06, "gemessen \(ratio)")
    }

    @Test("Gewählter Chip: Text primär als Fläche, Boden als Schrift, rund 16:1 in beiden Modi")
    func selectedChip() {
        for scheme in [ColorScheme.light, .dark] {
            let ratio = ContrastRGB.contrast(DesignTokens.background(for: scheme), DesignTokens.primaryText(for: scheme))
            #expect(ratio >= 4.5)
            #expect(abs(ratio - 16) <= 0.5, "\(scheme): gemessen \(ratio)")
        }
    }

    @Test("Aktionsfüllung hebt sich von beiden Böden ab; die helle Kapsel trägt die Beschriftung (5.1)")
    func actionFillAgainstGrounds() {
        // Dunkel klar sichtbar; hell nur rund 1,6:1 — dort trägt die dunkle Beschriftung die Erkennbarkeit.
        #expect(ContrastRGB.contrast(DesignTokens.actionFill, DesignTokens.background(for: .dark)) >= 3.0)
        #expect(ContrastRGB.contrast(DesignTokens.actionFill, DesignTokens.background(for: .light)) >= 1.3)
    }

    /// Die Wärme-Regel (5.1): Rot > Grün > Blau, Rot-Blau-Abstand zwischen 6 und 15 (in 0 bis 255).
    /// Reines Weiß ist damit ausgeschlossen. Ersetzt die CINÉ-Regel „alle Kanäle um denselben Betrag“.
    @Test("Wärme-Regel: Boden, Fläche und Fläche 2 haben Rot > Grün > Blau und Rot−Blau in 6…15")
    func warmthRule() {
        for scheme in [ColorScheme.light, .dark] {
            for ground in Ground.allCases {
                let bytes = ContrastRGB(ground.color(scheme)).bytes
                let label = "\(ground.rawValue) \(scheme)"
                #expect(bytes.red.rounded() > bytes.green.rounded(), "\(label): Rot > Grün")
                #expect(bytes.green.rounded() > bytes.blue.rounded(), "\(label): Grün > Blau")
                let spread = bytes.red.rounded() - bytes.blue.rounded()
                #expect(spread >= 6 && spread <= 15, "\(label): Abstand \(spread)")
            }
        }
    }

    @Test("Die helle Fläche ist #fffdf9 mit Abstand 6, nicht Weiß")
    func lightSurfaceIsNotPureWhite() {
        let bytes = ContrastRGB(DesignTokens.elevatedBackground(for: .light)).bytes
        #expect(bytes.blue.rounded() < 255)
        #expect(bytes.red.rounded() - bytes.blue.rounded() == 6)
    }

    @Test("Hell und Dunkel unterscheiden Boden und Fläche (Fläche liegt im Dunkeln über, im Hellen heller)")
    func surfacesAreOrdered() {
        let darkFloor = ContrastRGB(DesignTokens.background(for: .dark)).luminance
        let darkSurface = ContrastRGB(DesignTokens.elevatedBackground(for: .dark)).luminance
        let darkSurface2 = ContrastRGB(DesignTokens.surface2(for: .dark)).luminance
        #expect(darkFloor < darkSurface && darkSurface < darkSurface2)
        let lightFloor = ContrastRGB(DesignTokens.background(for: .light)).luminance
        let lightSurface = ContrastRGB(DesignTokens.elevatedBackground(for: .light)).luminance
        let lightSurface2 = ContrastRGB(DesignTokens.surface2(for: .light)).luminance
        #expect(lightSurface > lightFloor && lightFloor > lightSurface2)
    }
}

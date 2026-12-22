import SwiftUI
import UIKit

/// Gemeinsame WCAG-Rechnung der Leinwand-Tests (B-898, R1). Dieselbe Formel wie in den älteren
/// Testdateien (`DesignTokensTests`, `DetailChipGroundContrastTests`): sRGB → relative Luminanz nach
/// W3C, ungerundet — gerundet sind nur die Tabellen im Plan.
struct ContrastRGB: Equatable {
    var red: Double
    var green: Double
    var blue: Double
    /// Deckkraft der Ausgangsfarbe; Token-Flächen sind seit R1 opak.
    var alpha: Double = 1

    /// Aus einer SwiftUI-`Color`; opake Farben, wie alle Token-Flächen seit R1.
    init(_ color: Color) {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        self.init(red: Double(red), green: Double(green), blue: Double(blue), alpha: Double(alpha))
    }

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    /// Kanäle in 0 bis 255.
    struct Bytes {
        let red: Double
        let green: Double
        let blue: Double
    }

    var bytes: Bytes {
        Bytes(red: red * 255, green: green * 255, blue: blue * 255)
    }

    var luminance: Double {
        func linear(_ channel: Double) -> Double {
            channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// `top` mit Deckkraft `alpha` über diese Farbe gelegt.
    func blended(_ top: ContrastRGB, alpha: Double) -> ContrastRGB {
        ContrastRGB(
            red: top.red * alpha + red * (1 - alpha),
            green: top.green * alpha + green * (1 - alpha),
            blue: top.blue * alpha + blue * (1 - alpha)
        )
    }

    static func contrast(_ first: ContrastRGB, _ second: ContrastRGB) -> Double {
        let lighter = max(first.luminance, second.luminance)
        let darker = min(first.luminance, second.luminance)
        return (lighter + 0.05) / (darker + 0.05)
    }

    static func contrast(_ first: Color, _ second: Color) -> Double {
        contrast(ContrastRGB(first), ContrastRGB(second))
    }
}

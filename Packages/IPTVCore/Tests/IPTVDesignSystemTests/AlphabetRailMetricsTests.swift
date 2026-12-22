import Testing
import CoreGraphics
@testable import IPTVDesignSystem

/// Rechentests der Sprungleisten-Maße (B-898 R7c, Plan 8).
@Suite("AlphabetRailMetrics")
struct AlphabetRailMetricsTests {
    @Test("Breite folgt dem Rand: 20 unter 520, sonst 24 mittig im 32er-Rand")
    func widthFollowsTheMargin() {
        for width: CGFloat in [375, 393, 519] {
            let metrics = AlphabetRailMetrics(windowWidth: width)
            #expect(metrics.width == 20 && metrics.trailingInset == 0, "Breite \(width)")
        }
        for width: CGFloat in [520, 626, 820, 1180] {
            let metrics = AlphabetRailMetrics(windowWidth: width)
            #expect(metrics.width == 24 && metrics.trailingInset == 4, "Breite \(width)")
        }
    }

    @Test("Die Leiste liegt vollständig in der rechten Randspalte")
    func railStaysInsideTheMarginColumn() {
        for width: CGFloat in [375, 393, 520, 626, 820, 1180] {
            let metrics = AlphabetRailMetrics(windowWidth: width)
            let margin = GridMetrics(windowWidth: width).margin
            #expect(metrics.width + 2 * metrics.trailingInset == margin, "Breite \(width)")
            #expect(metrics.width <= margin)
        }
    }

    @Test("Zeile 16, Schrift 10 auf iPhone und iPad; 32 und 25 auf dem Apple TV")
    func rowAndFont() {
        let phone = AlphabetRailMetrics(windowWidth: 393)
        #expect(phone.rowHeight == 16 && phone.fontSize == 10)
        let tv = AlphabetRailMetrics(windowWidth: 1_920, isTV: true)
        #expect(tv.width == 52 && tv.rowHeight == 32 && tv.fontSize == 25 && tv.trailingInset == 0)
    }

    @Test("27 Zeilen passen in 375 × 667 (nach Abzug von Leisten) und in 960 auf dem Apple TV")
    func allLettersFit() {
        let phone = AlphabetRailMetrics(windowWidth: 375)
        // Ein kleines iPhone: 667 minus Statusleiste, Navigationsleiste und Tab-Leiste bleibt Platz.
        #expect(phone.height(letterCount: AlphabetRailMetrics.maximumLetterCount) == 432)
        #expect(phone.height(letterCount: AlphabetRailMetrics.maximumLetterCount) <= 667 - 20 - 44 - 49 - 49)
        let tv = AlphabetRailMetrics(windowWidth: 1_920, isTV: true)
        #expect(tv.height(letterCount: AlphabetRailMetrics.maximumLetterCount) == 864)
        #expect(tv.height(letterCount: AlphabetRailMetrics.maximumLetterCount) <= 960)
    }

    @Test("Buchstabe an der Höhe: Zeilengrenzen und Klemmung")
    func letterIndexAtHeight() {
        let metrics = AlphabetRailMetrics(windowWidth: 393)
        #expect(metrics.letterIndex(atY: 0, letterCount: 10) == 0)
        #expect(metrics.letterIndex(atY: 15.9, letterCount: 10) == 0)
        #expect(metrics.letterIndex(atY: 16, letterCount: 10) == 1)
        #expect(metrics.letterIndex(atY: 159, letterCount: 10) == 9)
        #expect(metrics.letterIndex(atY: 500, letterCount: 10) == 9)
        #expect(metrics.letterIndex(atY: -20, letterCount: 10) == 0)
        #expect(metrics.letterIndex(atY: 30, letterCount: 0) == 0)
    }

    @Test("Höhe wächst mit der Zahl der Buchstaben, null und negativ ergeben null")
    func heightScalesWithCount() {
        let metrics = AlphabetRailMetrics(windowWidth: 393)
        #expect(metrics.height(letterCount: 0) == 0)
        #expect(metrics.height(letterCount: -3) == 0)
        #expect(metrics.height(letterCount: 5) == 80)
    }

    @Test("Reservierte Spur: 64 auf dem Apple TV, sonst keine (die Leiste sitzt im Rand)")
    func reservedLane() {
        #expect(AlphabetRailMetrics(windowWidth: 1_920, isTV: true).reservedLane == 64)
        #expect(AlphabetRailMetrics(windowWidth: 1_920, isTV: true).width <= 64)
        for width: CGFloat in [375, 393, 820, 1180] {
            #expect(AlphabetRailMetrics(windowWidth: width).reservedLane == 0)
        }
    }
}

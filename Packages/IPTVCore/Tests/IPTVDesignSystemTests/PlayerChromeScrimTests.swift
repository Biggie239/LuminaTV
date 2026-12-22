import CoreGraphics
import Testing
@testable import IPTVDesignSystem

/// Der Verlauf der Player-Abdunklung (B-898 R9-1): Die Innenkanten der Textblöcke und jede Stelle
/// innerhalb der Textbereiche haben mindestens die Textdeckung — in beiden Kontrastmodi und für jede Geometrie, in der
/// ein Auslauf in einen Textbereich ragen könnte.
@Suite("Player — Abdunklung, Textkanten (Scrim)")
struct PlayerChromeScrimTests {
    private static let secondary = ContrastRGB(PlayerChromePalette.textSecondary).luminance

    private static func textCoverage(_ increased: Bool) -> Double {
        increased ? PlayerChromePalette.increasedContrastTextCoverage : PlayerChromePalette.textCoverage
    }

    /// Prüft eine Geometrie: Stufen gültig, beide Innenkanten und alle Stützstellen und Proben in den Textbereichen
    /// mindestens auf Textdeckung, Sekundärtext über Weiß dort ≥ 4,5:1.
    static func check(
        height: CGFloat, top: CGFloat, bottom: CGFloat, increasedContrast: Bool, _ name: String
    ) {
        let scrim = PlayerChromePalette.Scrim(
            height: height, topBlockHeight: top, bottomBlockHeight: bottom, increasedContrast: increasedContrast
        )
        let required = textCoverage(increasedContrast)
        let total = max(height, 1)
        let topEnd = min(max(top, 0), total) / total
        let bottomStart = 1 - min(max(bottom, 0), total) / total
        let hasTop = top > 0
        let hasBottom = bottom > 0

        // Gültige Stufen: von 0 bis 1, strikt steigend, Deckung zwischen 0 und 1.
        #expect(scrim.stops.first?.location == 0, "\(name): beginnt bei 0")
        #expect(scrim.stops.last?.location == 1, "\(name): endet bei 1")
        for (lower, upper) in zip(scrim.stops, scrim.stops.dropFirst()) {
            #expect(upper.location > lower.location, "\(name): Stellen steigen strikt")
        }
        for stop in scrim.stops {
            #expect((0...1).contains(stop.opacity), "\(name): Deckung in 0...1")
        }

        // Innenkanten exakt.
        if hasTop { #expect(scrim.coverage(at: topEnd) >= required - 1e-9, "\(name): obere Innenkante \(scrim.coverage(at: topEnd))") }
        if hasBottom {
            #expect(scrim.coverage(at: bottomStart) >= required - 1e-9, "\(name): untere Innenkante \(scrim.coverage(at: bottomStart))")
        }
        // Alle Stützstellen und eine dichte Probe innerhalb der Textbereiche.
        var locations = scrim.stops.map(\.location) + (0...400).map { CGFloat($0) / 400 }
        locations += [topEnd, bottomStart]
        for location in locations {
            let inTop = hasTop && location <= topEnd + 1e-12
            let inBottom = hasBottom && location >= bottomStart - 1e-12
            guard inTop || inBottom else { continue }
            let value = scrim.coverage(at: location)
            #expect(value >= required - 1e-9, "\(name): Deckung \(value) bei \(location)")
            #expect(
                PlayerChromePalette.worstCaseContrast(foregroundLuminance: secondary, coverage: value) >= 4.5,
                "\(name): Sekundärtext bei \(location)"
            )
        }
    }

    /// Regression: Höhe 393 pt, Blöcke 100 / 200 pt — `topFadeEnd`, `bottomFadeStart` und
    /// `bottomSolidStart` fielen zusammen, an der unteren Textkante blieben 20 % Deckung.
    @Test("Regression #847: 393 pt mit Blöcken 100 / 200 hält beide Textkanten", arguments: [false, true])
    func reviewRegression(increasedContrast: Bool) {
        Self.check(height: 393, top: 100, bottom: 200, increasedContrast: increasedContrast, "393/100/200")
    }
    // MARK: - Geometrieklassen (Klasse: „ein Auslauf ragt in einen Textbereich“)

    /// Klasse 1 — getrennte Blöcke, die Lücke reicht für beide Ausläufe: flaches Mittelstück.
    @Test("Lücke mit Platz für beide Ausläufe: flaches Mittelstück", arguments: [false, true])
    func roomForBothFades(increasedContrast: Bool) {
        for (height, top, bottom) in [(CGFloat(852), CGFloat(96), CGFloat(190)), (1180, 96, 200), (667, 84, 168), (820, 96, 200)] {
            Self.check(height: height, top: top, bottom: bottom, increasedContrast: increasedContrast, "\(height)/\(top)/\(bottom)")
            let scrim = PlayerChromePalette.Scrim(
                height: height, topBlockHeight: top, bottomBlockHeight: bottom, increasedContrast: increasedContrast
            )
            // Die Mitte des Mittelstücks liegt auf der leichten Deckung.
            let flatMiddle = (2 * top / height + (1 - 2 * bottom / height)) / 2
            #expect(abs(scrim.coverage(at: flatMiddle) - PlayerChromePalette.centerCoverage) < 1e-9, "\(height)")
        }
    }

    /// Die Verlaufsform bei genug Platz ist die bisherige: Stufen an den Innenkanten, eine Blockhöhe Auslauf, Mitte.
    @Test("Verlaufsform bei genug Platz bleibt: Textkante, eine Blockhöhe Auslauf, flache Mitte, Textkante, Bildrand")
    func shapeWithRoomStaysTheSame() {
        let scrim = PlayerChromePalette.Scrim(height: 852, topBlockHeight: 96, bottomBlockHeight: 190)
        let expected: [(CGFloat, Double)] = [
            (0, 0.70), (96 / 852, 0.70), (192 / 852, PlayerChromePalette.centerCoverage),
            ((852 - 190 - 190) / 852, PlayerChromePalette.centerCoverage), ((852 - 190) / 852, 0.70), (1, 0.88)
        ]
        #expect(scrim.stops.count == expected.count)
        for (stop, reference) in zip(scrim.stops, expected) {
            #expect(abs(stop.location - reference.0) < 1e-9)
            #expect(abs(stop.opacity - reference.1) < 1e-9)
        }
    }

    /// Klasse 2 — die Lücke ist genau so groß wie beide Ausläufe zusammen: kein Mittelstück, kein Überstand.
    @Test("Lücke gerade groß genug für beide Ausläufe", arguments: [false, true])
    func gapExactlyFitsBothFades(increasedContrast: Bool) {
        // Blöcke 100 / 100 mit Lücke 200 = 100 + 100.
        Self.check(height: 400, top: 100, bottom: 100, increasedContrast: increasedContrast, "400/100/100")
        Self.check(height: 480, top: 120, bottom: 120, increasedContrast: increasedContrast, "480/120/120")
        let scrim = PlayerChromePalette.Scrim(height: 400, topBlockHeight: 100, bottomBlockHeight: 100, increasedContrast: increasedContrast)
        #expect(abs(scrim.coverage(at: 0.5) - PlayerChromePalette.centerCoverage) < 1e-9)
    }

    /// Klasse 3 — getrennte Blöcke, die Lücke ist zu klein: Ausläufe auf einen gemeinsamen Punkt in der Lücke verkürzt.
    @Test("Lücke kleiner als beide Ausläufe: gemeinsamer Punkt in der Lücke", arguments: [false, true])
    func gapSmallerThanBothFades(increasedContrast: Bool) {
        for (height, top, bottom) in [(CGFloat(393), CGFloat(100), CGFloat(200)), (393, 72, 150), (852, 180, 420), (393, 120, 200), (300, 10, 280)] {
            Self.check(height: height, top: top, bottom: bottom, increasedContrast: increasedContrast, "\(height)/\(top)/\(bottom)")
            let scrim = PlayerChromePalette.Scrim(
                height: height, topBlockHeight: top, bottomBlockHeight: bottom, increasedContrast: increasedContrast
            )
            // Ein Tiefpunkt strikt innerhalb der Lücke, dort die leichte Deckung.
            let low = scrim.stops.filter { $0.opacity == PlayerChromePalette.centerCoverage }
            #expect(low.count == 1, "\(height)/\(top)/\(bottom): ein Tiefpunkt")
            if let point = low.first {
                #expect(point.location > top / height, "\(height)/\(top)/\(bottom): nach der oberen Kante")
                #expect(point.location < 1 - bottom / height, "\(height)/\(top)/\(bottom): vor der unteren Kante")
            }
        }
    }

    /// Klasse 4 — Lücke 0: Die Blöcke berühren sich, kein Auslauf.
    @Test("Lücke 0: Blöcke berühren sich, Textdeckung durchgehend", arguments: [false, true])
    func blocksTouch(increasedContrast: Bool) {
        Self.check(height: 300, top: 100, bottom: 200, increasedContrast: increasedContrast, "300/100/200")
        let scrim = PlayerChromePalette.Scrim(height: 300, topBlockHeight: 100, bottomBlockHeight: 200, increasedContrast: increasedContrast)
        #expect(scrim.stops.allSatisfy { $0.opacity >= Self.textCoverage(increasedContrast) })
    }

    /// Klasse 5 — überlappende Blöcke (Bedienungshilfe-Schrift, Querformat): kein Auslauf.
    @Test("Überlappende Blöcke: Textdeckung durchgehend", arguments: [false, true])
    func overlappingBlocks(increasedContrast: Bool) {
        for (height, top, bottom) in [(CGFloat(393), CGFloat(150), CGFloat(330)), (300, 200, 200), (100, 80, 80)] {
            Self.check(height: height, top: top, bottom: bottom, increasedContrast: increasedContrast, "\(height)/\(top)/\(bottom)")
            let scrim = PlayerChromePalette.Scrim(
                height: height, topBlockHeight: top, bottomBlockHeight: bottom, increasedContrast: increasedContrast
            )
            #expect(scrim.stops.allSatisfy { $0.opacity >= Self.textCoverage(increasedContrast) }, "\(height)/\(top)/\(bottom)")
        }
    }

    /// Klasse 6 — ein Block reicht bis an den Rand (oder über die Höhe hinaus, dann begrenzt).
    @Test("Block bis an den Rand oder darüber hinaus", arguments: [false, true])
    func blockReachesTheEdge(increasedContrast: Bool) {
        Self.check(height: 400, top: 400, bottom: 0, increasedContrast: increasedContrast, "oben ganz")
        Self.check(height: 400, top: 0, bottom: 400, increasedContrast: increasedContrast, "unten ganz")
        Self.check(height: 400, top: 400, bottom: 400, increasedContrast: increasedContrast, "beide ganz")
        Self.check(height: 400, top: 900, bottom: 50, increasedContrast: increasedContrast, "oben über die Höhe")
        Self.check(height: 400, top: 50, bottom: 900, increasedContrast: increasedContrast, "unten über die Höhe")
        Self.check(height: 400, top: 380, bottom: 10, increasedContrast: increasedContrast, "oben fast ganz")
    }

    /// Klasse 7 — sehr kleine oder ungültige Gesamthöhe und negative Blockhöhen.
    @Test("Sehr kleine Gesamthöhe und ungültige Eingaben", arguments: [false, true])
    func degenerateInputs(increasedContrast: Bool) {
        Self.check(height: 0, top: 100, bottom: 100, increasedContrast: increasedContrast, "Höhe 0")
        Self.check(height: 1, top: 100, bottom: 100, increasedContrast: increasedContrast, "Höhe 1")
        Self.check(height: 8, top: 100, bottom: 100, increasedContrast: increasedContrast, "Höhe 8")
        Self.check(height: 8, top: 2, bottom: 2, increasedContrast: increasedContrast, "Höhe 8, Blöcke 2")
        Self.check(height: -50, top: -10, bottom: -10, increasedContrast: increasedContrast, "negativ")
        Self.check(height: 393, top: -10, bottom: 200, increasedContrast: increasedContrast, "oben negativ")
    }

    /// Klasse 8 — es fehlt ein Block (Höhe 0): Auf dieser Seite gibt es keine Textkante zu schützen.
    @Test("Fehlender oberer oder unterer Block, oder keiner", arguments: [false, true])
    func missingBlock(increasedContrast: Bool) {
        Self.check(height: 852, top: 0, bottom: 190, increasedContrast: increasedContrast, "ohne oben")
        Self.check(height: 852, top: 96, bottom: 0, increasedContrast: increasedContrast, "ohne unten")
        Self.check(height: 852, top: 0, bottom: 0, increasedContrast: increasedContrast, "ohne Blöcke")
        Self.check(height: 300, top: 0, bottom: 200, increasedContrast: increasedContrast, "ohne oben, großer unterer Block")
        Self.check(height: 300, top: 200, bottom: 0, increasedContrast: increasedContrast, "ohne unten, großer oberer Block")
    }

    /// Alle sieben Layouts aus dem Palette-Test bleiben in beiden Modi gültig.
    @Test("Die sieben bestehenden Layouts halten die Kanten in beiden Modi", arguments: [false, true])
    func existingLayouts(increasedContrast: Bool) {
        let layouts: [[CGFloat]] = [
            [667, 84, 168], [852, 96, 190], [393, 72, 150], [852, 180, 420], [393, 150, 330], [1180, 96, 200], [820, 96, 200]
        ]
        for layout in layouts {
            Self.check(
                height: layout[0], top: layout[1], bottom: layout[2], increasedContrast: increasedContrast,
                "\(layout[0])/\(layout[1])/\(layout[2])"
            )
        }
    }
}

/// R9-2, Nachprüfung R9-1: nicht endliche Maße und das Festhalten der äußeren Positionen.
@Suite("Player — Abdunklung, Randfälle (R9-2)")
struct PlayerChromeScrimEdgeTests {
    private static let nonFinite: [CGFloat] = [.nan, .infinity, -.infinity]

    @Test("Nicht endliche Gesamthöhe liefert deckend Textniveau", arguments: [false, true])
    func nonFiniteHeight(increasedContrast: Bool) {
        let required = increasedContrast
            ? PlayerChromePalette.increasedContrastTextCoverage : PlayerChromePalette.textCoverage
        for height in Self.nonFinite {
            let scrim = PlayerChromePalette.Scrim(
                height: height, topBlockHeight: 96, bottomBlockHeight: 190, increasedContrast: increasedContrast
            )
            #expect(scrim.stops.first?.location == 0)
            #expect(scrim.stops.last?.location == 1)
            for location in stride(from: CGFloat(0), through: 1, by: 0.05) {
                #expect(abs(scrim.coverage(at: location) - required) < 1e-9)
            }
        }
    }

    @Test("Nicht endliche Blockmaße liefern deckend Textniveau", arguments: [false, true])
    func nonFiniteBlocks(increasedContrast: Bool) {
        let required = increasedContrast
            ? PlayerChromePalette.increasedContrastTextCoverage : PlayerChromePalette.textCoverage
        for bad in Self.nonFinite {
            for (top, bottom) in [(bad, CGFloat(190)), (96, bad), (bad, bad)] {
                let scrim = PlayerChromePalette.Scrim(
                    height: 852, topBlockHeight: top, bottomBlockHeight: bottom, increasedContrast: increasedContrast
                )
                #expect(scrim.stops.count == 2)
                #expect(scrim.stops.allSatisfy { abs($0.opacity - required) < 1e-9 && $0.opacity.isFinite })
                #expect(scrim.stops.allSatisfy { $0.location.isFinite })
            }
        }
    }

    @Test("Zusammenlegen hält die äußeren Positionen 0 und 1: 400 pt, oberer Block 399,9999999999 pt", arguments: [false, true])
    func outerPositionsSurviveMerge(increasedContrast: Bool) {
        for (top, bottom) in [(CGFloat(399.9999999999), CGFloat(0)), (0, 399.9999999999), (399.9999999999, 0.0000000001)] {
            let scrim = PlayerChromePalette.Scrim(
                height: 400, topBlockHeight: top, bottomBlockHeight: bottom, increasedContrast: increasedContrast
            )
            #expect(scrim.stops.first?.location == 0, "\(top)/\(bottom)")
            #expect(scrim.stops.last?.location == 1, "\(top)/\(bottom)")
            for (lower, upper) in zip(scrim.stops, scrim.stops.dropFirst()) {
                #expect(upper.location > lower.location)
            }
            for stop in scrim.stops { #expect((0...1).contains(stop.opacity)) }
        }
    }
}

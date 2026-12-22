import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// Rechentest der Farben über dem Video (B-898 R9-1, Plan R9 §4.1, §7.3, Fassung 2 F2). Alle Werte werden über einem
/// **weißen Videobild** gerechnet (schlechtester Fall): Text ≥ 4,5:1, große Titel ≥ 3:1, mit „Kontrast erhöhen“ 90 %
/// Deckung, Kapselschrift ≥ 7:1. Gemessene Werte stehen im Kommentar der Palette und in der PR-Beschreibung.
@Suite("Player — Farben über dem Video (PlayerChromePalette)")
struct PlayerChromePaletteTests {
    private static let primary = ContrastRGB(PlayerChromePalette.textPrimary).luminance
    private static let secondary = ContrastRGB(PlayerChromePalette.textSecondary).luminance
    private static let white = ContrastRGB(PlayerChromePalette.glyph).luminance
    private static let amber = ContrastRGB(PlayerChromePalette.fill).luminance

    private static func worst(_ luminance: Double, _ coverage: Double) -> Double {
        PlayerChromePalette.worstCaseContrast(foregroundLuminance: luminance, coverage: coverage)
    }

    // MARK: - Die Rechnung selbst

    @Test("Der schlechteste Fall stimmt mit der unabhängigen Rechnung des Testsatzes überein")
    func worstCaseMatchesContrastRGB() {
        for coverage in [0.0, 0.2, 0.42, 0.7, 0.78, 0.9, 1.0] {
            let background = ContrastRGB(red: 1, green: 1, blue: 1).blended(ContrastRGB(red: 0, green: 0, blue: 0), alpha: coverage)
            let expected = ContrastRGB.contrast(ContrastRGB(PlayerChromePalette.textSecondary), background)
            #expect(abs(Self.worst(Self.secondary, coverage) - expected) < 1e-9, "Deckung \(coverage)")
        }
        // Nachgerechneter Altwert: 42 % über Weiß ergibt 3,04:1 für Weiß (Fassung 2, F2).
        #expect(abs(Self.worst(Self.white, 0.42) - 3.04) < 0.01)
    }

    @Test("Der Grund am Video ist Schwarz, Text steht in den dunklen Rollen")
    func groundAndRoles() {
        #expect(PlayerChromePalette.ground == Color.black)
        #expect(ContrastRGB(PlayerChromePalette.textPrimary) == ContrastRGB(DesignTokens.primaryText(for: .dark)))
        #expect(ContrastRGB(PlayerChromePalette.textSecondary) == ContrastRGB(DesignTokens.secondaryText(for: .dark)))
    }

    // MARK: - Abdunklung (N3, F2)

    /// Bildhöhe, Höhe des oberen und des unteren Textbereichs: iPhone hoch und quer, iPad, jeweils Standard und AX5
    /// (Blöcke wachsen, im Querformat überlappen sie).
    private struct Layout {
        let height: CGFloat
        let top: CGFloat
        let bottom: CGFloat
        let name: String
    }

    private static let layouts = [
        Layout(height: 667, top: 84, bottom: 168, name: "375×667 Standard"),
        Layout(height: 852, top: 96, bottom: 190, name: "393×852 Standard"),
        Layout(height: 393, top: 72, bottom: 150, name: "852×393 Standard quer"),
        Layout(height: 852, top: 180, bottom: 420, name: "393×852 AX5"),
        Layout(height: 393, top: 150, bottom: 330, name: "852×393 AX5 quer, überlappend"),
        Layout(height: 1180, top: 96, bottom: 200, name: "820×1180 iPad"),
        Layout(height: 820, top: 96, bottom: 200, name: "1180×820 iPad quer")
    ]

    @Test("Schwächste Deckung im belegten Textbereich über Weiß: Sekundär ≥ 4,5:1, Primär ≥ 4,5:1, Amber ≥ 3:1")
    func weakestCoverageInTextRegion() {
        for layout in Self.layouts {
            let scrim = PlayerChromePalette.Scrim(height: layout.height, topBlockHeight: layout.top, bottomBlockHeight: layout.bottom)
            let topEnd = layout.top / layout.height
            let bottomStart = 1 - layout.bottom / layout.height
            var minimum = 1.0
            for step in 0...200 {
                let location = CGFloat(step) / 200
                if location <= topEnd || location >= bottomStart { minimum = min(minimum, scrim.coverage(at: location)) }
            }
            #expect(minimum >= PlayerChromePalette.textCoverage - 1e-9, "\(layout.name): schwächste Deckung \(minimum)")
            #expect(Self.worst(Self.secondary, minimum) >= 4.5, "\(layout.name): Sekundär \(Self.worst(Self.secondary, minimum))")
            #expect(Self.worst(Self.primary, minimum) >= 4.5, "\(layout.name): Primär")
            #expect(Self.worst(Self.amber, minimum) >= 3.0, "\(layout.name): Amber")
        }
    }

    @Test("Die Textdeckung selbst: Sekundär 5,05:1, Primär 7,45:1, Weiß 8,5:1 über Weiß")
    func textCoverageValues() {
        let coverage = PlayerChromePalette.textCoverage
        #expect(abs(Self.worst(Self.secondary, coverage) - 5.05) < 0.02)
        #expect(abs(Self.worst(Self.primary, coverage) - 7.45) < 0.02)
        #expect(Self.worst(Self.white, coverage) >= 7.0)
    }

    @Test("„Kontrast erhöhen“: 90 % Deckung im Textbereich, Sekundär ≥ 7:1")
    func increasedContrast() {
        for layout in Self.layouts {
            let scrim = PlayerChromePalette.Scrim(
                height: layout.height, topBlockHeight: layout.top, bottomBlockHeight: layout.bottom, increasedContrast: true
            )
            #expect(abs(scrim.coverage(at: 0) - 0.90) < 1e-9)
            #expect(abs(scrim.coverage(at: 1 - layout.bottom / layout.height) - 0.90) < 1e-9, "\(layout.name)")
            #expect(scrim.coverage(at: 1) == 1)
        }
        #expect(Self.worst(Self.secondary, PlayerChromePalette.increasedContrastTextCoverage) >= 7.0)
    }

    @Test("Mitte: weiße Symbole der Glasknöpfe über Weiß ≥ 4,5:1 ohne Glas, mit Reserve fürs Glas (R9-2)")
    func glyphOverTheLightCenter() {
        // Das Glas hellt den Grund auf (gemessen +23 Stufen bei 204/255); die Reserve über 3:1 trägt das.
        #expect(Self.worst(Self.white, PlayerChromePalette.centerCoverage) >= 4.5)
        let lifted = PlayerChromePalette.worstCaseContrast(
            foregroundLuminance: Self.white, coverage: PlayerChromePalette.centerCoverage - 0.10
        )
        #expect(lifted >= 3.0, "Symbol auf aufgehelltem Glas über Weiß: \(lifted)")
    }

    @Test("Verlauf: oben und unten kräftig, Mitte leichter, monoton zur Mitte, gültige Stufen")
    func shape() {
        let scrim = PlayerChromePalette.Scrim(height: 852, topBlockHeight: 96, bottomBlockHeight: 190)
        #expect(scrim.coverage(at: 0) == PlayerChromePalette.textCoverage)
        #expect(scrim.coverage(at: 1) == PlayerChromePalette.bottomEdgeCoverage)
        #expect(scrim.coverage(at: 0.5) == PlayerChromePalette.centerCoverage)
        #expect(PlayerChromePalette.centerCoverage < PlayerChromePalette.textCoverage)
        for layout in Self.layouts {
            let stops = PlayerChromePalette.Scrim(
                height: layout.height, topBlockHeight: layout.top, bottomBlockHeight: layout.bottom
            ).stops
            #expect(stops.first?.location == 0)
            #expect(stops.last?.location == 1)
            for (lower, upper) in zip(stops, stops.dropFirst()) {
                #expect(upper.location > lower.location, "\(layout.name): Stellen steigen strikt")
                #expect((0...1).contains(upper.opacity))
            }
        }
        // Ohne Blöcke und mit absurden Höhen entsteht kein ungültiger Verlauf.
        let empty = PlayerChromePalette.Scrim(height: 0, topBlockHeight: 0, bottomBlockHeight: 0)
        #expect(empty.stops.count >= 2)
    }

    @Test("Apple TV (R9-4): Mitte ohne Abdunklung, Textbereiche unverändert auf der Textdeckung")
    func tvCenterIsUntouched() {
        // Apple TV: 1080 hoch, Kopf 180, unten 270 belegt.
        let scrim = PlayerChromePalette.Scrim(height: 1080, topBlockHeight: 180, bottomBlockHeight: 270, centerCoverage: 0)
        #expect(scrim.coverage(at: 0.5) == 0)
        // Die Innenkanten der Textblöcke liegen unverändert auf der Textdeckung (F2): oben bei 180 pt, unten bei 810 pt.
        #expect(scrim.coverage(at: 180.0 / 1080) == PlayerChromePalette.textCoverage)
        #expect(scrim.coverage(at: 810.0 / 1080) == PlayerChromePalette.textCoverage)
        #expect(scrim.coverage(at: 1) == PlayerChromePalette.bottomEdgeCoverage)
        // Vorgabe bleibt die Mitte der Glasknöpfe (iPhone, iPad): derselbe Verlauf ohne Angabe deckt die Mitte.
        let phone = PlayerChromePalette.Scrim(height: 1080, topBlockHeight: 180, bottomBlockHeight: 270)
        #expect(phone.coverage(at: 0.5) == PlayerChromePalette.centerCoverage)
        // Eine Mitte über der Textdeckung wird auf diese begrenzt (nie dichter als der Text), eine negative auf 0.
        let high = PlayerChromePalette.Scrim(height: 1080, topBlockHeight: 180, bottomBlockHeight: 270, centerCoverage: 0.95)
        #expect(high.coverage(at: 0.5) == PlayerChromePalette.textCoverage)
        let negative = PlayerChromePalette.Scrim(height: 1080, topBlockHeight: 180, bottomBlockHeight: 270, centerCoverage: -1)
        #expect(negative.coverage(at: 0.5) == 0)
    }

    // MARK: - Blattgrund (N5)

    @Test("Blattgrund 78 % ohne Weichzeichner: Sekundär ≥ 4,5:1, Primär ≥ 7:1, Häkchen ≥ 3:1 über Weiß")
    func sheetBackdrop() {
        let coverage = PlayerChromePalette.sheetBackdropCoverage(reduceTransparency: false, increasedContrast: false)
        #expect(coverage == 0.78)
        #expect(Self.worst(Self.secondary, coverage) >= 4.5)
        #expect(Self.worst(Self.primary, coverage) >= 7.0)
        #expect(Self.worst(Self.amber, coverage) >= 3.0)
    }

    @Test("Blattgrund bei „Transparenz reduzieren“ und „Kontrast erhöhen“ deckend schwarz (B-845)")
    func sheetBackdropOpaque() {
        #expect(PlayerChromePalette.sheetBackdropCoverage(reduceTransparency: true, increasedContrast: false) == 1)
        #expect(PlayerChromePalette.sheetBackdropCoverage(reduceTransparency: false, increasedContrast: true) == 1)
        #expect(Self.worst(Self.secondary, 1) >= 10)
    }

    @Test("Aktive Zeile: Text primär auf Fläche 2 ≥ 7:1, Häkchen ≥ 3:1")
    func activeRow() {
        let ground = PlayerChromePalette.activeRowGround
        #expect(ContrastRGB.contrast(PlayerChromePalette.textPrimary, ground) >= 7)
        #expect(ContrastRGB.contrast(PlayerChromePalette.textSecondary, ground) >= 4.5)
        #expect(ContrastRGB.contrast(PlayerChromePalette.checkmark, ground) >= 3)
    }

    @Test("Blätter (R9-3): jede Textrolle über Weiß im Standardgrund ≥ 4,5:1, im deckenden Grund ≥ 7:1")
    func sheetTextRolesStandardAndOpaque() {
        let standard = PlayerChromePalette.sheetBackdropCoverage(reduceTransparency: false, increasedContrast: false)
        let opaque = PlayerChromePalette.sheetBackdropCoverage(reduceTransparency: false, increasedContrast: true)
        for (name, luminance) in [("primär", Self.primary), ("sekundär (Spaltenköpfe, Sendername, Zeit)", Self.secondary)] {
            #expect(Self.worst(luminance, standard) >= 4.5, "\(name) im Standardgrund")
            #expect(Self.worst(luminance, opaque) >= 7, "\(name) im deckenden Grund")
        }
    }

    @Test("Schließen-Knopf und Tempo-Chips im Blatt: Symbol und Schrift ≥ 7:1 auf ihrer Fläche, gewählter Chip hell mit dunkler Schrift")
    func sheetControls() {
        #expect(ContrastRGB.contrast(PlayerChromePalette.textPrimary, PlayerChromePalette.controlFill) >= 7)
        // Chip ungewählt: Text primär auf Chip-Fläche; gewählt: Boden als Schrift auf Text-primär-Fläche (Leinwand-Chip).
        #expect(ContrastRGB.contrast(PlayerChromePalette.textPrimary, DesignTokens.chipFill(for: .dark)) >= 7)
        #expect(ContrastRGB.contrast(DesignTokens.background(for: .dark), DesignTokens.primaryText(for: .dark)) >= 7)
        // Die Fläche des Knopfes ist die der Chips: ein Wert, eine Rolle.
        #expect(ContrastRGB.contrast(PlayerChromePalette.controlFill, DesignTokens.chipFill(for: .dark)) == 1)
    }

    // MARK: - Spulleiste

    @Test("Spur der Spulleiste: über der Abdunklung auch vor einem weißen Bild ≥ 3:1 gegen den Grund")
    func track() {
        let coverage = PlayerChromePalette.textCoverage
        let background = ContrastRGB(red: 1, green: 1, blue: 1).blended(ContrastRGB(red: 0, green: 0, blue: 0), alpha: coverage)
        let track = background.blended(ContrastRGB(PlayerChromePalette.textPrimary), alpha: PlayerChromePalette.trackOpacity)
        #expect(ContrastRGB.contrast(track, background) >= 3, "Spur \(ContrastRGB.contrast(track, background))")
        // Der gefüllte Teil (Amber) hebt sich ebenfalls ab.
        #expect(ContrastRGB.contrast(ContrastRGB(PlayerChromePalette.fill), background) >= 3)
    }

    @Test("Markierung (R9-7, E1): gegen die Spur über dunklem Bild und mit „Kontrast erhöhen“ ≥ 3:1, schlechtester Fall ≥ 2:1; gegen Amber nur ~1,5:1")
    func segmentMarkContrast() {
        let black = ContrastRGB(red: 0, green: 0, blue: 0)
        let white = ContrastRGB(red: 1, green: 1, blue: 1)
        let mark = ContrastRGB(PlayerChromePalette.segmentMark)
        func contrastToTrack(over image: ContrastRGB, coverage: Double) -> Double {
            let background = image.blended(black, alpha: coverage)
            let track = background.blended(ContrastRGB(PlayerChromePalette.textPrimary), alpha: PlayerChromePalette.trackOpacity)
            return ContrastRGB.contrast(mark, track)
        }
        // Über dunklem Bild (Abdunklung deckt nichts mehr ab): Spur gegen Schwarz.
        #expect(contrastToTrack(over: black, coverage: 0) >= 3, "dunkel \(contrastToTrack(over: black, coverage: 0))")
        // Über Weiß: Textdeckung 70 % (Innenkante), Rand 88 %, „Kontrast erhöhen“ 90 %.
        let inner = contrastToTrack(over: white, coverage: PlayerChromePalette.textCoverage)
        let edge = contrastToTrack(over: white, coverage: PlayerChromePalette.bottomEdgeCoverage)
        let increased = contrastToTrack(over: white, coverage: PlayerChromePalette.increasedContrastTextCoverage)
        #expect(increased >= 3, "Kontrast erhöhen \(increased)")
        #expect(inner >= 2, "schlechtester Fall \(inner)")
        #expect(edge >= inner)
        // Dokumentierte Zahlen (Fassung 2, F6): 2,34 / 3,14 / 3,25 über Weiß.
        #expect(abs(inner - 2.34) < 0.05 && abs(edge - 3.14) < 0.05 && abs(increased - 3.25) < 0.05, "\(inner) \(edge) \(increased)")
        // Begründungswert für E3: gegen die Amber-Füllung trägt die Markierung nicht, deshalb deckt die Füllung sie.
        let againstAmber = ContrastRGB.contrast(mark, ContrastRGB(PlayerChromePalette.fill))
        #expect(againstAmber < 2 && abs(againstAmber - 1.53) < 0.05, "Amber \(againstAmber)")
        // Voll deckend und in der Farbe von Text primär (E1).
        #expect(mark.alpha == 1)
        #expect(mark == ContrastRGB(PlayerChromePalette.textPrimary))
    }

    // MARK: - Kapsel (N7)

    @Test("Kapsel: Schrift ≥ 7:1, Zählring ≥ 3:1 auf der Kapsel, Kontur ≥ 3:1 gegen Weiß")
    func capsule() {
        let fill = PlayerChromePalette.capsuleFill
        #expect(ContrastRGB.contrast(PlayerChromePalette.capsuleText, fill) >= 7)
        #expect(ContrastRGB.contrast(PlayerChromePalette.capsuleRing, fill) >= 3)
        #expect(ContrastRGB.contrast(PlayerChromePalette.capsuleOutline, Color.white) >= 3)
        #expect(ContrastRGB.contrast(PlayerChromePalette.capsuleOutline, fill) >= 3)
        // Gegen Amber wäre die helle Kapsel unbrauchbar: Amber auf Hell bleibt unter 3:1 (Grund für dunklen Ring).
        #expect(ContrastRGB.contrast(PlayerChromePalette.fill, fill) < 3)
    }

    @Test("Fokuskante der Kapsel (Apple TV): über Weiß, über Schwarz und gegen die Kapsel mindestens 3:1, Amberring allein nicht")
    func capsuleFocusEdge() {
        let edge = PlayerChromePalette.capsuleFocusEdge
        let ring = PlayerChromePalette.capsuleFocusRing
        let gap = PlayerChromePalette.capsuleFocusGap
        // Außenkante gegen ein weißes Bild, Ring gegen ein schwarzes Bild (dort steht der Ring selbst als Kante).
        #expect(ContrastRGB.contrast(edge, Color.white) >= 3)
        #expect(ContrastRGB.contrast(ring, Color.black) >= 3)
        // Ring gegen seine dunklen Nachbarn und Spalt gegen die helle Kapsel.
        #expect(ContrastRGB.contrast(ring, edge) >= 3)
        #expect(ContrastRGB.contrast(ring, gap) >= 3)
        #expect(ContrastRGB.contrast(gap, PlayerChromePalette.capsuleFill) >= 3)
        // Der Amberring allein trüge über Weiß und gegen die Kapsel nicht (Befund).
        #expect(ContrastRGB.contrast(ring, Color.white) < 3)
        #expect(ContrastRGB.contrast(ring, PlayerChromePalette.capsuleFill) < 3)
    }

    @Test("Kapsel hebt sich auch vor schwarzem Bild ab (Fläche gegen Schwarz)")
    func capsuleOverBlack() {
        #expect(ContrastRGB.contrast(PlayerChromePalette.capsuleFill, Color.black) >= 7)
    }

    // MARK: - Countdown „Nächste Folge“ (R9-5)

    @Test("Countdown: über einem weißen Endbild Text primär ≥ 4,5:1, Amber-Zahl im großen Ring ≥ 3:1; Text sekundär reicht nicht")
    func countdownOverWhite() {
        let coverage = PlayerChromePalette.countdownCoverage
        #expect(coverage == 0.62)
        #expect(Self.worst(Self.primary, coverage) >= 4.5)
        #expect(Self.worst(Self.amber, coverage) >= 3)
        // Deshalb steht die Folgenzeile in Text primär (nicht in sekundär).
        #expect(Self.worst(Self.secondary, coverage) < 4.5)
    }

    @Test("Countdown: Spur des Rings hebt sich vom Grund unter der Abdunklung ab, bleibt aber Zierde (kein Textträger)")
    func countdownRingTrack() {
        #expect(ContrastRGB.contrast(PlayerChromePalette.countdownRingTrack, Color.black) >= 1.5)
    }

    // MARK: - Fortschrittsbalken

    @Test("PlayerProgressBar begrenzt den Fortschritt auf 0 bis 1, NaN und unendlich zählen als 0")
    func progressClamp() {
        #expect(PlayerProgressBar.clamped(-1) == 0)
        #expect(PlayerProgressBar.clamped(0.4) == 0.4)
        #expect(PlayerProgressBar.clamped(2) == 1)
        #expect(PlayerProgressBar.clamped(.nan) == 0)
        #expect(PlayerProgressBar.clamped(.infinity) == 0)
    }
    // MARK: - sRGB-Schwelle

    @Test("Lineare Luminanz: Schwelle 0,04045 (WCAG 2.1 korrigiert), fester Referenzwert zwischen 0,03928 und 0,04045")
    func srgbThreshold() {
        // 0,04 liegt zwischen der alten (0,03928) und der korrigierten Schwelle (0,04045): lineares Stück.
        #expect(abs(PlayerChromePalette.linear(0.04) - 0.04 / 12.92) < 1e-12)
        // Knapp darüber gilt die Potenzformel; beide Stücke treffen sich an der Schwelle.
        let above = PlayerChromePalette.linear(0.04045 + 1e-9)
        #expect(abs(above - 0.04045 / 12.92) < 1e-7)
        #expect(PlayerChromePalette.linear(1) == 1)
        #expect(PlayerChromePalette.linear(0) == 0)
    }

    /// `ContrastRGB` (Testhelfer, nicht Teil dieses Diffs) rechnet noch mit 0,03928. Kein 8-Bit-Kanal liegt zwischen
    /// beiden Schwellen (10/255 = 0,0392 liegt darunter, 11/255 = 0,0431 darüber): Für jede Token-Farbe sind beide
    /// Rechnungen gleich.
    @Test("Kein 8-Bit-Kanal liegt zwischen den Schwellen: Palette und Testhelfer rechnen für jede Farbe gleich")
    func noEightBitChannelBetweenThresholds() {
        for value in 0...255 {
            let channel = Double(value) / 255
            let helper = ContrastRGB(red: channel, green: channel, blue: channel).luminance
            #expect(abs(PlayerChromePalette.linear(channel) - helper) < 1e-12, "Kanal \(value)")
        }
    }
}

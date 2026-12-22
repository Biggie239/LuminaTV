import CoreGraphics
import SwiftUI

/// Alle Farben über dem Video, unabhängig vom App-Modus (B-898 R9-1, Plan R9 §4.1, §5; E1). Am Video ist der Grund
/// Schwarz, der Player sieht im hellen und im dunklen App-Modus gleich aus. Text steht nur in den Rollen „primär“
/// und „sekundär“ des **dunklen** Modus, nie über Deckkraft gedimmt.
///
/// **Der schlechteste Fall ist ein rein weißes Videobild.** Gerechnet wird mit Schwarz über Weiß, gemischt im
/// sRGB-Raum wie SwiftUI es zeichnet (`worstCaseContrast`). Jeder Wert hier hat einen Rechentest
/// (`PlayerChromePaletteTests`); ein Wert, der ihn nicht besteht, wird gemeldet und nicht still geändert.
public enum PlayerChromePalette {
    // MARK: - Grund und Text

    /// Grund am Video: Schwarz in allen Phasen (E1). Kein Tiefgrau, kein warmer Ton.
    public static let ground = Color.black

    /// Text primär, dunkler Modus (`#F5EFE6`).
    public static let textPrimary = DesignTokens.primaryText(for: .dark)
    /// Text sekundär, dunkler Modus (`#CFC6BA`).
    public static let textSecondary = DesignTokens.secondaryText(for: .dark)
    /// Weiße Symbole in Glasknöpfen und der Knopf der Spulleiste.
    public static let glyph = Color.white

    // MARK: - Abdunklung (N3)

    /// Deckung des Schwarz an den Rändern des Textbereichs (oben und unten, an der Innenkante des Textblocks).
    /// Über Weiß: Sekundärtext 5,05:1, Primärtext 7,45:1 (Rechentest). Abgeleitet aus N3 „oben und unten kräftig“.
    public static let textCoverage: Double = 0.70
    /// „Kontrast erhöhen“ (Gesamtplan 5.2/8): 90 %.
    public static let increasedContrastTextCoverage: Double = 0.90
    /// Deckung an der Unterkante bzw. Oberkante des Bildes (Muster Apple-TV-Verlauf 88 %).
    public static let bottomEdgeCoverage: Double = 0.88
    /// Mit „Kontrast erhöhen“ ist der untere Rand deckend.
    public static let increasedContrastBottomEdgeCoverage: Double = 1
    /// Deckung in der Bildmitte („Mitte leichter“, N3). **Am Bildpaar weiß/dunkel festgelegt (R9-2):** Die weißen Symbole
    /// der Glasknöpfe (Play, ±10) stehen in der Mitte. Bei 20 % maß der Glasknopf über Weiß 227/255 (weiß auf hellgrau,
    /// rund 1,3:1); bei 56 % bleibt der Grund ohne Glas bei 4,9:1 und das Glas darunter dunkel genug für 3:1 (Bildbeleg).
    public static let centerCoverage: Double = 0.56

    /// Eine Verlaufsstufe: `location` von oben (0) bis unten (1), `opacity` ist die Deckung des Schwarz.
    public struct ScrimStop: Equatable, Sendable {
        public let location: CGFloat
        public let opacity: Double
    }

    /// Statischer Verlauf über die Bedienung (einmal je Bedienung, kein Weichzeichner). Oben und unten kräftig, Mitte
    /// leicht. **Die Innenkanten der Textblöcke liegen fest auf der Textdeckung** (`textCoverage`, Fassung 2, F2), und
    /// von dort bis zur Bildkante bleibt die Deckung mindestens so hoch. **Die Ausläufe zur Mitte laufen nur in der
    /// freien Lücke zwischen den Blöcken**, nie in einen Textbereich:
    /// - Reicht die Lücke für beide Ausläufe (je eine weitere Blockhöhe), liegt dazwischen ein flaches Mittelstück.
    /// - Reicht sie nicht, werden beide im Verhältnis ihrer Länge auf einen gemeinsamen Punkt in der Lücke verkürzt.
    /// - Berühren oder überlappen sich die Blöcke, gibt es keinen Auslauf: Die Textdeckung gilt durchgehend.
    /// - Fehlt ein Block (Höhe 0), entfällt seine Seite; es gibt dort keine Textkante zu schützen.
    public struct Scrim: Equatable, Sendable {
        public let stops: [ScrimStop]

        /// - Parameters:
        ///   - height: Höhe der Bedienung.
        ///   - topBlockHeight: Höhe des belegten oberen Bereichs (Kopfzeile samt Text), von der Oberkante gemessen.
        ///   - bottomBlockHeight: Höhe des belegten unteren Bereichs (Titel, Spulleiste, Zeiten), von der Unterkante.
        ///   - centerCoverage: Deckung in der Bildmitte; Vorgabe `PlayerChromePalette.centerCoverage` (iPhone, iPad: Glasknöpfe in
        ///     der Mitte). Der Apple TV hat dort keine Bedienung und nimmt 0 (R9-4): Das Video bleibt in der Mitte unberührt.
        public init(
            height: CGFloat, topBlockHeight: CGFloat, bottomBlockHeight: CGFloat, increasedContrast: Bool = false,
            centerCoverage: Double = PlayerChromePalette.centerCoverage
        ) {
            // Nicht endliche Maße (NaN, ±unendlich) ergeben keine Geometrie: definierte Ausweichgeometrie, deckend auf
            // Textniveau über die ganze Höhe (jeder Text bleibt lesbar, es gibt nichts zu verlaufen).
            guard height.isFinite, topBlockHeight.isFinite, bottomBlockHeight.isFinite else {
                let solid = increasedContrast
                    ? PlayerChromePalette.increasedContrastTextCoverage
                    : PlayerChromePalette.textCoverage
                self.stops = [ScrimStop(location: 0, opacity: solid), ScrimStop(location: 1, opacity: solid)]
                return
            }
            let total = max(height, 1)
            let top = min(max(topBlockHeight, 0), total) / total
            let bottom = min(max(bottomBlockHeight, 0), total) / total
            let hasTop = top > 0
            let hasBottom = bottom > 0
            let text = increasedContrast ? PlayerChromePalette.increasedContrastTextCoverage : PlayerChromePalette.textCoverage
            let edge = increasedContrast
                ? PlayerChromePalette.increasedContrastBottomEdgeCoverage
                : PlayerChromePalette.bottomEdgeCoverage
            let center = min(max(centerCoverage, 0), text)

            let bottomStart = 1 - bottom
            let gap = bottomStart - top
            let fadeSpace = (hasTop ? top : 0) + (hasBottom ? bottom : 0)

            var stops: [ScrimStop] = []
            if hasTop && hasBottom && gap <= 0 {
                // Berühren oder überlappen sich die Blöcke: kein Auslauf, Textdeckung durchgehend bis zur unteren Kante.
                stops.append(ScrimStop(location: 0, opacity: text))
                if bottomStart > 0 { stops.append(ScrimStop(location: bottomStart, opacity: text)) }
                stops.append(ScrimStop(location: 1, opacity: edge))
            } else {
                // Obere Seite: Textdeckung bis zur Innenkante, sonst Mitte von Anfang an.
                if hasTop {
                    stops.append(ScrimStop(location: 0, opacity: text))
                    stops.append(ScrimStop(location: top, opacity: text))
                } else {
                    stops.append(ScrimStop(location: 0, opacity: center))
                }
                // Lücke: flaches Mittelstück, oder die Ausläufe treffen sich an einem gemeinsamen Punkt.
                if fadeSpace <= gap {
                    if hasTop { stops.append(ScrimStop(location: top * 2, opacity: center)) }
                    if hasBottom { stops.append(ScrimStop(location: bottomStart - bottom, opacity: center)) }
                } else {
                    let meeting = top + gap * (hasTop ? top : 0) / fadeSpace
                    stops.append(ScrimStop(location: meeting, opacity: center))
                }
                // Untere Seite: Textdeckung ab der Innenkante bis zum Bildrand, sonst Mitte bis zum Ende.
                if hasBottom {
                    stops.append(ScrimStop(location: bottomStart, opacity: text))
                    stops.append(ScrimStop(location: 1, opacity: edge))
                } else {
                    stops.append(ScrimStop(location: 1, opacity: center))
                }
            }
            self.stops = Self.normalized(stops)
        }

        /// Stellen ohne Länge fallen weg (gleiche Stelle, gleiche Deckung), damit der Verlauf gültig bleibt.
        private static func normalized(_ stops: [ScrimStop]) -> [ScrimStop] {
            var result: [ScrimStop] = []
            for stop in stops {
                if let last = result.last, stop.location - last.location < 1e-12 {
                    // Gleiche Stelle: die Textdeckung gewinnt, damit keine Textkante schwächer wird.
                    result[result.count - 1] = ScrimStop(location: last.location, opacity: max(last.opacity, stop.opacity))
                } else {
                    result.append(stop)
                }
            }
            // Die äußeren Positionen bleiben 0 und 1, auch wenn eine Stufe beim Zusammenlegen verschoben wurde
            // (z. B. oberer Block 399,9999999999 pt von 400 pt: Die Stufe bei 1 fiel sonst auf die Nachbarstelle).
            if result.count == 1, let only = result.first {
                result = [ScrimStop(location: 0, opacity: only.opacity), ScrimStop(location: 1, opacity: only.opacity)]
            }
            if let first = result.first, first.location != 0 {
                result[0] = ScrimStop(location: 0, opacity: first.opacity)
            }
            if let last = result.last, last.location != 1 {
                result[result.count - 1] = ScrimStop(location: 1, opacity: last.opacity)
            }
            return result
        }

        /// Deckung an einer Stelle (0 oben, 1 unten), linear zwischen den Stufen.
        public func coverage(at location: CGFloat) -> Double {
            let clamped = min(max(location, 0), 1)
            guard let first = stops.first, let last = stops.last else { return 0 }
            if clamped <= first.location { return first.opacity }
            if clamped >= last.location { return last.opacity }
            for (lower, upper) in zip(stops, stops.dropFirst()) where clamped <= upper.location {
                let span = upper.location - lower.location
                guard span > 0 else { return upper.opacity }
                let fraction = Double((clamped - lower.location) / span)
                return lower.opacity + (upper.opacity - lower.opacity) * fraction
            }
            return last.opacity
        }

        /// Derselbe Verlauf als SwiftUI-Verlauf in Schwarz.
        public var gradient: LinearGradient {
            LinearGradient(
                stops: stops.map { Gradient.Stop(color: ground.opacity($0.opacity), location: $0.location) },
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    // MARK: - Blattgrund (N5)

    /// Deckung des Blattgrunds (Wiedergabe, Sender, Sendungs-Info): durchscheinendes Schwarz **ohne Weichzeichner**,
    /// wie bisher die Senderliste. Über Weiß: Sekundärtext 6,94:1, Amber 6,67:1 (Rechentest).
    public static let sheetCoverage: Double = 0.78

    /// Deckung des Blattgrunds: mit „Transparenz reduzieren“ oder „Kontrast erhöhen“ deckend schwarz (B-845).
    public static func sheetBackdropCoverage(reduceTransparency: Bool, increasedContrast: Bool) -> Double {
        reduceTransparency || increasedContrast ? 1 : sheetCoverage
    }

    /// Blattgrund als Farbe.
    public static func sheetBackdrop(reduceTransparency: Bool, increasedContrast: Bool) -> Color {
        ground.opacity(sheetBackdropCoverage(reduceTransparency: reduceTransparency, increasedContrast: increasedContrast))
    }

    // MARK: - Spulleiste, Zeilen, Auswahl

    /// Fläche runder Knöpfe im Blatt (Schließen) und nicht gewählter Tempo-Chips: opak, Fläche des dunklen Modus
    /// (kein weißer Schleier über Deckkraft). Text primär steht darauf mit mehr als 7:1.
    public static let controlFill = DesignTokens.chipFill(for: .dark)

    /// Deckung der Spur der Spulleiste (nicht gefüllter Teil).
    public static let trackOpacity: Double = 0.5
    /// Spur der Spulleiste: Text primär in halber Deckung — über der Abdunklung auch über Weiß ≥ 3:1 sichtbar.
    public static let track = textPrimary.opacity(trackOpacity)
    /// Gefüllter Teil: flaches Amber (`actionFill`), kein Verlauf.
    public static let fill = DesignTokens.actionFill
    /// Markierung von Intro, Rückblick und Abspann auf der Spur (R9-7, Nutzerentscheid E1): Text primär des dunklen Modus, voll
    /// deckend, für alle drei Arten gleich (E2). Gegen die Spur über dunklem Bild 3,9:1 und mit „Kontrast erhöhen“ über Weiß
    /// 3,3:1; über rein weißem Bild liegt sie darunter (2,3 bis 3,1:1), das ist als Zusatzinformation akzeptiert, weil der Knopf
    /// die Funktion trägt. Gegen die Amber-Füllung nur rund 1,5:1 — deshalb deckt die Füllung die Markierung (E3).
    public static let segmentMark = textPrimary
    /// Häkchen der Auswahl (Zustand nie nur Farbe: Häkchen plus Ansage).
    public static let checkmark = DesignTokens.actionFill
    /// Neutraler Grund der aktiven Zeile in Blättern und Panels (Fläche 2 des dunklen Modus, opak).
    public static let activeRowGround = DesignTokens.surface2(for: .dark)

    // MARK: - Kapsel (N7)

    /// Helle Kapsel „Überspringen“ / „Nächste Folge“ und gewählter Chip: helle Fläche.
    public static let capsuleFill = DesignTokens.elevatedBackground(for: .light)
    /// Schrift auf der hellen Kapsel (dunkel, `#1C1814`).
    public static let capsuleText = DesignTokens.primaryText(for: .light)
    /// Feine Kontur der Kapsel: trägt sie über hellem Bild (Nicht-Text-Kontrast ≥ 3:1 gegen Weiß).
    public static let capsuleOutline = DesignTokens.controlOutline(for: .light)
    /// Zählring und Zahl auf der hellen Kapsel (Amber auf Hell erreicht nur rund 1,6:1).
    public static let capsuleRing = DesignTokens.primaryText(for: .light)
    /// Spur des Zählrings (Zierde).
    public static let capsuleRingTrack = DesignTokens.separator(for: .light)

    /// Fokus der Kapsel (Apple TV): dunkler Spalt zwischen Kapsel und Ring (`#1C1814`), Amberring, dunkle Außenkante. Der Amberring
    /// allein erreicht gegen Weiß nur 1,75:1 und gegen die helle Kapsel 1,73:1; mit Spalt und Außenkante steht die Kante über
    /// Weiß, über Schwarz und gegen die Kapsel bei mindestens 3:1 (Rechentest).
    public static let capsuleFocusGap = DesignTokens.primaryText(for: .light)
    public static let capsuleFocusRing = DesignTokens.actionFill
    public static let capsuleFocusEdge = DesignTokens.primaryText(for: .light)

    // MARK: - Countdown „Nächste Folge“ (R9-5)

    /// Abdunklung hinter dem Countdown: Das letzte Bild bleibt als Kontext erkennbar (Streaming-Konvention). Über Weiß
    /// bleibt Text primär bei 5,4:1, die Amber-Zahl im großen Ring bei 3,4:1 (Rechentest).
    public static let countdownCoverage: Double = 0.62
    /// Spur des Countdown-Rings (Zierde): Fläche 2 des dunklen Modus.
    public static let countdownRingTrack = DesignTokens.surface2(for: .dark)

    // MARK: - Rechnung für den schlechtesten Fall

    /// sRGB-Kanal (0 bis 1) in den linearen Wert (WCAG 2.1).
    static func linear(_ channel: Double) -> Double {
        channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
    }

    /// Relative Luminanz eines Grautons mit dem sRGB-Wert `value` (0 bis 1).
    static func grayLuminance(_ value: Double) -> Double { linear(value) }

    /// Relative Luminanz des weißen Bildes unter Schwarz mit der Deckung `coverage` (Mischung im sRGB-Raum).
    public static func worstCaseBackgroundLuminance(coverage: Double) -> Double {
        grayLuminance(1 - min(max(coverage, 0), 1))
    }

    /// Kontrast (WCAG 2.1) eines Vordergrunds mit der relativen Luminanz `foregroundLuminance` über einem weißen Bild
    /// unter Schwarz mit der Deckung `coverage`.
    public static func worstCaseContrast(foregroundLuminance: Double, coverage: Double) -> Double {
        let background = worstCaseBackgroundLuminance(coverage: coverage)
        let lighter = max(foregroundLuminance, background)
        let darker = min(foregroundLuminance, background)
        return (lighter + 0.05) / (darker + 0.05)
    }
}

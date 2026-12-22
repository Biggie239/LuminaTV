import CoreGraphics
import SwiftUI

/// **Geteilte Schrifttabelle der Bühnen und Detailköpfe** (B-898 R3/R5a): Aus Schriftgröße
/// (Dynamic Type) wird die Höhe des Titelblocks aus Überzeile, zweizeiligem Titel und Meta-Zeile.
/// Sie hängt nur an der Schriftgröße, nie am Titel — der Block wird für den größten Fall
/// (zweizeiliger Titel) gerechnet und ist für alle Titel gleich. `HomeStageMetrics` und
/// `DetailStageMetrics` lesen dieselbe Tabelle, damit Start-Bühne und Detailkopf nie auseinanderlaufen.
enum StageTextMetrics {
    // Näherung der Schriftskalierung je Textstil (Dynamic Type).
    private static let sizeOrder: [DynamicTypeSize] = [
        .xSmall, .small, .medium, .large, .xLarge, .xxLarge, .xxxLarge,
        .accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5
    ]
    private static let titleScales: [CGFloat] = [0.92, 0.94, 0.97, 1, 1.06, 1.12, 1.18, 1.29, 1.41, 1.53, 1.65, 1.76]
    private static let captionScales: [CGFloat] = [0.92, 0.92, 0.92, 1, 1.08, 1.15, 1.23, 1.31, 1.46, 1.62, 1.77, 1.92]
    /// Zeilenstil `headline` (Knopfbeschriftung, `TextRole.lineTitle`): Schriftgröße 14 … 53 pt gegen 17 pt.
    /// Er gilt ab Bedienungshilfe-Größen und wächst dort deutlich stärker als die Caption-Tabelle (AX5: 3,1 statt 1,9);
    /// mit ihr reichten zwei Zeilen nicht in die Knopfhöhe (R5c).
    private static let headlineScales: [CGFloat] = [0.82, 0.88, 0.94, 1, 1.12, 1.24, 1.35, 1.65, 1.94, 2.35, 2.76, 3.12]

    private static func scale(_ table: [CGFloat], _ size: DynamicTypeSize) -> CGFloat {
        sizeOrder.firstIndex(of: size).map { table[$0] } ?? table[table.count - 1]
    }

    static func titleScale(_ size: DynamicTypeSize) -> CGFloat { scale(titleScales, size) }
    static func captionScale(_ size: DynamicTypeSize) -> CGFloat { scale(captionScales, size) }
    static func headlineScale(_ size: DynamicTypeSize) -> CGFloat { scale(headlineScales, size) }

    /// Nennhöhen bei Standardschrift: Überzeile 16, Titel 2 × 44 (SF Pro Expanded 34 pt, sehr fett),
    /// Meta 20 — Vielfache von 4.
    private static let overlineLine: CGFloat = Spacing.s16
    private static let titleLines: CGFloat = 2 * (Spacing.s40 + Spacing.s4)
    private static let metaLine: CGFloat = Spacing.s20

    /// Aufrunden auf ein Vielfaches von 4.
    static func ceilToFour(_ value: CGFloat) -> CGFloat {
        (value / Spacing.s4).rounded(.up) * Spacing.s4
    }

    /// Höhe einer weiteren Titelzeile (44 bei Standardschrift), mit der Schrift mitwachsend.
    static func titleLineHeight(_ size: DynamicTypeSize) -> CGFloat {
        ceilToFour(titleLines / 2 * titleScale(size))
    }

    /// Höhe der Meta-Zeile im Titelblock (20 bei Standardschrift), mit der Schrift mitwachsend.
    static func metaLineHeight(_ size: DynamicTypeSize) -> CGFloat {
        ceilToFour(metaLine * captionScale(size))
    }

    /// Beschriftung des Abspielen-Knopfs (`TextRole.lineTitle`): Nennzeile 24 bei Standardschrift, mit der
    /// Schrift mitwachsend; dazu je 8 Innenabstand oben und unten (B-898 R5b).
    static let actionPadding: CGFloat = Spacing.s8

    static func actionLineHeight(_ size: DynamicTypeSize) -> CGFloat {
        // Bis xxxLarge bleibt es bei der Caption-Tabelle (Höhe wie bisher); ab Bedienungshilfe-Größen gilt die
        // echte Zeilenhöhe der Knopfschrift.
        ceilToFour(Spacing.s24 * (size.isAccessibilitySize ? headlineScale(size) : captionScale(size)))
    }

    /// Zeilen der Knopfbeschriftung: eine, bei Bedienungshilfe-Schrift zwei (R5c: „Fortsetzen · noch 31 Min"
    /// brach bei AX3/AX5 sonst ab). Der Umbruch steht am Trenner „ · " (`CTAButtonLabel`).
    static func actionLineCount(_ size: DynamicTypeSize) -> Int { size.isAccessibilitySize ? 2 : 1 }

    /// Höhe der Knopfreihe: Zeilen der Knopfschrift plus Innenabstand, mindestens `minimum` (48 in Klasse S,
    /// 56 ab M). Bis xxxLarge eine Zeile (es bleibt beim Mindestwert), bei Bedienungshilfe-Schrift zwei Zeilen.
    static func actionRowHeight(_ size: DynamicTypeSize, minimum: CGFloat) -> CGFloat {
        max(minimum, CGFloat(actionLineCount(size)) * actionLineHeight(size) + 2 * actionPadding)
    }

    /// Höhe der Wertungsreihe (32 bei Standardschrift), mit der Schrift mitwachsend.
    static func ratingRowHeight(_ size: DynamicTypeSize) -> CGFloat {
        ceilToFour(Spacing.s32 * captionScale(size))
    }

    /// Höhe des Titelblocks (Überzeile, zweizeiliger Titel, Meta, 2 × 8 Zeilenabstand): 140 bei
    /// Standardschrift.
    static func textContentHeight(_ size: DynamicTypeSize) -> CGFloat {
        ceilToFour(overlineLine * captionScale(size))
            + ceilToFour(titleLines * titleScale(size))
            + ceilToFour(metaLine * captionScale(size))
            + 2 * Spacing.s8
    }
}

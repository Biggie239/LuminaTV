import CoreGraphics

/// **Umbruchregel der Wertungsreihe auf dem Apple TV** (B-909 PR 5, Plan 7.2 und Nutzerentscheid F5) — eine
/// reine Rechnung ohne Rendering: Kapseln laufen von links nach rechts in eine Zeile; passt die nächste nicht mehr
/// in die Breite, beginnt eine neue Zeile. Die Reihe darf höchstens `TVDetailStageMetrics.ratingMaxLines`
/// Zeilen füllen (`fits`); was darüber hinaus nicht mehr passt, entfällt **von hinten** — die Ansicht probiert
/// dafür Präfixe der Kapselliste durch (`TVDetailRatingRow`, `ViewThatFits`) und nimmt den längsten, der passt.
///
/// Eine Kapsel, die allein breiter ist als die Zeile, bekommt ihre eigene Zeile (nie ein negativer Platz).
public enum RatingRowPacking {
    /// Die Zeilennummer (ab 0) je Kapsel, in der Reihenfolge der Breiten.
    public static func rows(widths: [CGFloat], available: CGFloat, spacing: CGFloat) -> [Int] {
        var result: [Int] = []
        var row = 0
        var used: CGFloat = 0
        for width in widths {
            let needed = used == 0 ? width : used + spacing + width
            if used > 0, needed > available {
                row += 1
                used = width
            } else {
                used = needed
            }
            result.append(row)
        }
        return result
    }

    /// Wie viele Zeilen die Kapseln füllen (0 ohne Kapseln).
    public static func lineCount(widths: [CGFloat], available: CGFloat, spacing: CGFloat) -> Int {
        (rows(widths: widths, available: available, spacing: spacing).last ?? -1) + 1
    }

    /// Passt die Reihe in die erlaubte Zeilenzahl?
    public static func fits(
        widths: [CGFloat], available: CGFloat, spacing: CGFloat,
        maxLines: Int = TVDetailStageMetrics.ratingMaxLines
    ) -> Bool {
        lineCount(widths: widths, available: available, spacing: spacing) <= maxLines
    }

    /// **Die Rahmen der Kapseln** samt Gesamtgröße: Zeilen wie in `rows`, links bündig, `lineSpacing` zwischen den
    /// Zeilen. **Jede Kapsel ist höchstens so breit wie die Zeile** — eine zu breite erste Kapsel wird auf die
    /// Zeilenbreite gekürzt (die Ansicht kürzt ihren Text mit Auslassung), nie überläuft sie (B-909 PR 5).
    public static func frames(
        sizes: [CGSize], available: CGFloat, spacing: CGFloat, lineSpacing: CGFloat
    ) -> (frames: [CGRect], size: CGSize) {
        let rowOf = rows(widths: sizes.map(\.width), available: available, spacing: spacing)
        var frames: [CGRect] = []
        var origin = CGPoint.zero
        var currentRow = 0
        var rowHeight: CGFloat = 0
        var width: CGFloat = 0
        for (index, size) in sizes.enumerated() {
            if rowOf[index] != currentRow {
                currentRow = rowOf[index]
                origin = CGPoint(x: 0, y: origin.y + rowHeight + lineSpacing)
                rowHeight = 0
            }
            let clamped = CGSize(width: min(size.width, max(available, 0)), height: size.height)
            frames.append(CGRect(origin: origin, size: clamped))
            rowHeight = max(rowHeight, size.height)
            origin.x += clamped.width + spacing
            width = max(width, origin.x - spacing)
        }
        return (frames, CGSize(width: width, height: sizes.isEmpty ? 0 : origin.y + rowHeight))
    }
}

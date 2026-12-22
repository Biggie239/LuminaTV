import SwiftUI
import IPTVDesignSystem

/// Knopfreihe der Vollbild-Dialoge auf dem Apple TV (B-898 R10 E8a, N7): **Alle Knöpfe einer Seite sind
/// gleich breit.** Die gemeinsame Breite ist das Maximum der Idealbreiten aller Knöpfe, mindestens
/// `dialogButtonMinWidth`. Jedes Kind bekommt genau diese Breite angeboten.
///
/// Passen die Knöpfe in dieser Breite nicht nebeneinander in den Vorschlag, stehen sie untereinander, mit
/// **derselben** Breite. Bewusst kein `HStack` mit `maxWidth`-Teilung: Die teilt die Summe statt das
/// Maximum, und Beschriftungen über 340 pt schrumpften.
///
/// Die Rechnung steht als statische Funktionen (`width`, `axis`), damit sie ohne Layoutlauf testbar ist
/// (`DialogButtonLayoutHostedTests`). Die Datei liegt in `Apple/Shared`, weil das Hostziel der Tests iOS ist.
struct DialogButtonLayout: Layout {
    /// Mindestbreite der Dialogknöpfe (Nutzerentscheid N7).
    static let dialogButtonMinWidth: CGFloat = 340 // raster-ausnahme: Mindestbreite der Dialogknöpfe, N7

    enum Axis: Equatable {
        case horizontal
        case vertical
    }

    var spacing: CGFloat = Spacing.s24
    /// Erzwingt „untereinander“ (gleiche Breite bleibt): für Seiten, deren Fokusweg senkrecht verläuft und dort
    /// bleiben muss (N10, Reset-Flächen: Wiederholen über Aufgeben).
    var forcesVertical = false

    // MARK: - Reine Rechnung

    /// Gemeinsame Breite aller Knöpfe: das Maximum der Idealbreiten, mindestens `minimum`.
    static func width(idealWidths: [CGFloat], minimum: CGFloat = dialogButtonMinWidth) -> CGFloat {
        max(minimum, idealWidths.max() ?? 0)
    }

    /// Waagerecht, solange die Summe in den Vorschlag passt, sonst untereinander. `forcesVertical` erzwingt
    /// „untereinander“ auch dann, wenn die Knöpfe nebeneinander passten.
    static func axis(totalWidth: CGFloat, available: CGFloat, forcesVertical: Bool = false) -> Axis {
        forcesVertical || totalWidth > available ? .vertical : .horizontal
    }

    /// Zeichnet der Dialogknopf den Rand `controlOutline`? Nur **ohne Fokus** (der Fokusring ist dann das Zeichen und
    /// wird nicht überdeckt) und nur, wenn die Fläche (`chipFill`) allein nicht trägt: hell gegen den Boden (1,08:1,
    /// unter 1,1:1) und in beiden Modi auf einer Karte gleicher Fläche (1,00:1; Plan 3.6).
    static func showsOutline(isLight: Bool, onCard: Bool, isFocused: Bool) -> Bool {
        !isFocused && (onCard || isLight)
    }

    /// Summe der Breiten nebeneinander.
    static func totalWidth(count: Int, width: CGFloat, spacing: CGFloat) -> CGFloat {
        guard count > 0 else { return 0 }
        return CGFloat(count) * width + CGFloat(count - 1) * spacing
    }

    // MARK: - Layout

    private struct Plan {
        let width: CGFloat
        let axis: Axis
        let heights: [CGFloat]
    }

    private func plan(for proposal: ProposedViewSize, subviews: Subviews) -> Plan {
        let ideals = subviews.map { $0.sizeThatFits(.unspecified).width }
        let width = Self.width(idealWidths: ideals)
        let total = Self.totalWidth(count: subviews.count, width: width, spacing: spacing)
        let axis = Self.axis(totalWidth: total, available: proposal.width ?? .infinity, forcesVertical: forcesVertical)
        let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        return Plan(width: width, axis: axis, heights: heights)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let plan = plan(for: proposal, subviews: subviews)
        switch plan.axis {
        case .horizontal:
            return CGSize(
                width: Self.totalWidth(count: subviews.count, width: plan.width, spacing: spacing),
                height: plan.heights.max() ?? 0
            )
        case .vertical:
            return CGSize(
                width: plan.width,
                height: plan.heights.reduce(0, +) + CGFloat(subviews.count - 1) * spacing
            )
        }
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let plan = plan(for: ProposedViewSize(width: bounds.width, height: nil), subviews: subviews)
        let size = ProposedViewSize(width: plan.width, height: nil)
        switch plan.axis {
        case .horizontal:
            let total = Self.totalWidth(count: subviews.count, width: plan.width, spacing: spacing)
            var x = bounds.minX + (bounds.width - total) / 2
            for subview in subviews {
                subview.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading, proposal: size)
                x += plan.width + spacing
            }
        case .vertical:
            var y = bounds.minY
            let x = bounds.minX + (bounds.width - plan.width) / 2
            for (index, subview) in subviews.enumerated() {
                subview.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: size)
                y += plan.heights[index] + spacing
            }
        }
    }
}

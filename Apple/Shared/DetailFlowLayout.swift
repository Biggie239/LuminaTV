import SwiftUI

/// Schlichtes, umbrechendes Layout für die Besetzungskacheln des Info-Blatts der Apple TV — links-oben-bündig,
/// feste Abstände. Bewusst eigene Datei (hält `DetailComponents.swift` unter der Zeilen-Schwelle);
/// tvOS-tauglich (`Layout`). Nicht `private`, da datei-übergreifend genutzt.
struct DetailFlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal: proposal, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = arrange(proposal: proposal, subviews: subviews).frames
        for (index, frame) in frames.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func arrange(proposal: ProposedViewSize, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        let maxWidth = proposal.width ?? .infinity
        var origin = CGPoint.zero
        var rowHeight: CGFloat = 0
        var frames: [CGRect] = []
        for subview in subviews {
            // Eine begrenzte Messbreite lässt lange Genre-Texte und Accessibility-Schrift
            // innerhalb des Chips umbrechen, statt rechts aus dem Hero herauszuragen.
            let subviewProposal = maxWidth.isFinite
                ? ProposedViewSize(width: maxWidth, height: nil)
                : .unspecified
            let size = subview.sizeThatFits(subviewProposal)
            if origin.x + size.width > maxWidth, origin.x > 0 {
                origin.x = 0
                origin.y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: origin, size: size))
            rowHeight = max(rowHeight, size.height)
            origin.x += size.width + spacing
        }
        return (CGSize(width: maxWidth, height: origin.y + rowHeight), frames)
    }
}

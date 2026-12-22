import IPTVDesignSystem
import SwiftUI

/// **Wertungsreihe der Detail-Bühne auf dem Apple TV** (B-898 R6a, B-909 PR 5): `RatingCapsule`n, nicht
/// fokussierbar. Dieselbe Zusammensetzung, Reihenfolge und dieselben Logos wie auf iPhone und iPad
/// (`DetailRatingComposer`); die Kapseln kommen fertig als `DetailRating`.
///
/// **Platzmangel (Nutzerentscheid F5):** Eine nicht fokussierbare Reihe kann auf dem Apple TV nicht scrollen.
/// Passt sie nicht in eine Zeile, bricht sie auf **höchstens zwei Zeilen** um; was auch dann nicht passt, entfällt
/// von hinten (`ViewThatFits` über die Präfixe der Liste, Rechnung in `RatingRowPacking`). Der Text bleibt
/// damit in der Breite der Reihe (`TVDetailStageMetrics.wideRowWidth`, innerhalb der sicheren Ränder).
///
/// **Höhe:** Eine Zeile (`TVDetailStageMetrics.ratingRowHeight`) — auch ohne Kapseln reserviert. Nur im
/// Umbruchfall wächst sie um eine Zeile (`ratingRowHeight(lines:)`); der Block steht unten bündig, die
/// Knopfreihe bewegt sich dabei nie.
///
/// VoiceOver: ein Element je Kapsel mit Quelle und Wert. Hat die Kapsel eine fertige Ansage (`spoken`, etwa
/// „Bewertung IMDb 7,8 von 10“), gilt sie; sonst „Bewertung TMDB 7,6“ aus dem
/// bestehenden Schlüssel „Bewertung %@“. Das Logo ist stumm.
struct TVDetailRatingRow: View {
    let ratings: [DetailRating]
    /// Breite der Zeile (`TVDetailStageMetrics.wideRowWidth`).
    let width: CGFloat

    #if DEBUG
    /// Nur Prüfstand: verengt die Zeile, damit der Umbruch mit echten Logos sichtbar wird (auf dem Apple TV passt
    /// die Reihe sonst immer in eine Zeile). Im Release-Build gibt es das nicht.
    @MainActor static var debugMaxWidth: CGFloat?
    private var rowWidth: CGFloat { min(width, Self.debugMaxWidth ?? width) }
    #else
    private var rowWidth: CGFloat { width }
    #endif

    var body: some View {
        Group {
            if ratings.isEmpty {
                // Feste Reservierung: genau eine Zeile, keine Mindesthöhe — eine flexible Fläche nähme sonst die
                // Resthöhe des Blocks an.
                Color.clear.frame(height: TVDetailStageMetrics.ratingRowHeight)
            } else {
                // Von „alle“ bis „nur die erste“; die längste Fassung, die in zwei Zeilen passt, gewinnt.
                ViewThatFits(in: .horizontal) {
                    ForEach((1...ratings.count).reversed(), id: \.self) { count in
                        flow(Array(ratings.prefix(count)))
                    }
                }
            }
        }
        .frame(width: rowWidth, alignment: .topLeading)
    }

    private func flow(_ ratings: [DetailRating]) -> some View {
        let gap = GridMetrics(windowWidth: 0, isTV: true).chip.gap
        return TVRatingFlowLayout(available: rowWidth, spacing: gap, lineSpacing: TVDetailStageMetrics.ratingLineGap) {
            ForEach(ratings) { rating in
                RatingCapsule(value: rating.displayValue(), source: rating.source, logo: rating.logo)
                    // Eine einzelne, zu breite Kapsel kürzt ihren Text mit Auslassung (die Zeile rahmt sie).
                    .lineLimit(1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Self.accessibilityLabel(for: rating))
            }
        }
    }

    /// „Bewertung IMDb 7,8 von 10“ (fertige Ansage) beziehungsweise „Bewertung TMDB 7,6“
    /// und „Bewertung 7,6“.
    static func accessibilityLabel(for rating: DetailRating) -> Text {
        if let spoken = rating.spoken { return Text(verbatim: spoken) }
        let phrase = [rating.source, rating.displayValue()].compactMap { $0 }.joined(separator: " ")
        return Text("Bewertung \(String(phrase))")
    }
}

/// Umbrechendes Layout der Wertungsreihe (höchstens `TVDetailStageMetrics.ratingMaxLines` Zeilen, links bündig).
/// Es kennt die verfügbare Breite selbst und meldet bei zu vielen Zeilen eine Breite **über** der verfügbaren —
/// so verwirft `ViewThatFits` diese Fassung und nimmt die nächstkürzere. Rechnung und Rahmen stehen in
/// `RatingRowPacking`; eine zu breite erste Kapsel wird auf die Zeilenbreite gekürzt.
struct TVRatingFlowLayout: Layout {
    let available: CGFloat
    let spacing: CGFloat
    let lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let arrangement = RatingRowPacking.frames(sizes: sizes, available: available, spacing: spacing, lineSpacing: lineSpacing)
        let fits = RatingRowPacking.fits(widths: sizes.map(\.width), available: available, spacing: spacing)
        // Zu viele Zeilen: Breite über der verfügbaren melden („passt nicht“).
        return fits ? arrangement.size : CGSize(width: available + 1, height: arrangement.size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let arrangement = RatingRowPacking.frames(sizes: sizes, available: available, spacing: spacing, lineSpacing: lineSpacing)
        for (index, frame) in arrangement.frames.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }
}

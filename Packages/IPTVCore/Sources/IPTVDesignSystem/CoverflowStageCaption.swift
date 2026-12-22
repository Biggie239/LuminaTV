import SwiftUI

/// **Titel, Meta-Zeile und Seiten-Punkte unter der Coverflow-Bühne** (B-800).
///
/// Eigener Typ, weil die Beschriftung eine andere Aufgabe hat als die Karten darüber: Sie zeigt
/// immer nur den aktiven Titel, kennt keine Plätze und keine Drehung, und ihre Höhe ist fest —
/// große Textgrößen kürzen den Titel, statt die Bühne wachsen zu lassen.
@MainActor
struct CoverflowStageCaption: View {
    let slide: CoverflowStageSlide?
    let slideCount: Int
    let activeIndex: Int
    let height: CGFloat
    /// Tipp auf einen Punkt. Auf tvOS ungenutzt — dort sind die Punkte reine Anzeige.
    let onJump: (Int) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Maße der Plattform (B-898 R7b: nicht mehr frei in dieser Datei, sondern in `CoverflowCaptionMetrics`).
    private let layout = CoverflowCaptionMetrics.current

    var body: some View {
        VStack(spacing: layout.lineSpacing) {
            Text(slide?.title ?? "")
                .font(TextRole.rowTitle.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                // Kürzen statt wachsen: Die Bühne behält ihre Höhe auch bei großen Textgrößen,
                // sonst verrutscht die Kategorienliste darunter.
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .multilineTextAlignment(.center)
            metaRow
            Spacer(minLength: 0)
            pageDots
        }
        .padding(.horizontal, layout.horizontalInset)
        .padding(.top, layout.topInset)
        .frame(height: height)
        .frame(maxWidth: .infinity)
    }

    /// Dieselbe Meta-Zeile wie auf beiden Home-Bühnen und im Vorgänger-Kopf (`HeroMetaSegments`) —
    /// eine Quelle für Reihenfolge, Leerfeld-Verhalten und das Sternchen der Bewertung. Ohne
    /// Meta-Felder trägt die Kategorie den zweiten Rang, sonst stünde unter dem Titel nichts.
    @ViewBuilder
    private var metaRow: some View {
        // Bei Accessibility-Textgrößen wird gekürzt, nicht gewachsen: Das Genre entfällt, damit die
        // Zeile einzeilig bleibt und die feste Bühnenhöhe trägt. Die Regel selbst liegt in
        // `HeroMetaSegments` — hier steht nur, unter welcher Bedingung sie greift.
        let segments = HeroMetaSegments.build(
            ratingText: slide?.ratingText,
            yearText: slide?.yearText,
            genreText: slide?.genreText,
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
        )
        if segments.isEmpty {
            Text(slide?.categoryTitle ?? "")
                .font(TextRole.meta.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .lineLimit(1)
        } else {
            HStack(spacing: layout.metaSegmentSpacing) {
                ForEach(segments) { segment in
                    if segment.id > 0 {
                        Text(verbatim: "·")
                            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    }
                    // Die Wertung steht in Text primär, nie in Amber (Leitprinzip 3, wie auf der Startseiten-Bühne);
                    // Jahr und Genre in Text sekundär.
                    Text(segment.text)
                        .foregroundStyle(
                            segment.isRating
                                ? DesignTokens.primaryText(for: colorScheme)
                                : DesignTokens.secondaryText(for: colorScheme)
                        )
                }
            }
            .font(TextRole.meta.font)
            .lineLimit(1)
        }
    }

    /// Seiten-Punkte. Auf iOS tippbar, auf tvOS reine Anzeige — dort blättert die Fernbedienung,
    /// und ein zweites fokussierbares Element würde dem Blättern den Fokus wegnehmen.
    @ViewBuilder
    private var pageDots: some View {
        if slideCount > 1 {
            HStack(spacing: layout.dotSpacing) {
                ForEach(0..<slideCount, id: \.self) { index in
                    #if os(tvOS)
                    dot(at: index)
                    #else
                    Button { onJump(index) } label: { dot(at: index) }
                        .buttonStyle(.plain)
                    #endif
                }
            }
            .padding(.bottom, layout.dotsBottomInset)
            // Für VoiceOver sind die Punkte stumm: Die Bühne sagt „n von m" bereits als Wert an,
            // und die Verstellaktion blättert. Bis zu sechs zusätzliche Elemente wären nur Lärm.
            .accessibilityHidden(true)
        }
    }

    private func dot(at index: Int) -> some View {
        Capsule()
            .fill(
                // Wie auf der Startseiten-Bühne: Text primär für den aktiven Punkt, sonst Text tertiär; kein Amber.
                index == activeIndex
                    ? DesignTokens.primaryText(for: colorScheme)
                    : DesignTokens.tertiaryText(for: colorScheme)
            )
            .frame(
                width: index == activeIndex ? layout.activeDotWidth : layout.dotHeight,
                height: layout.dotHeight
            )
    }
}

import SwiftUI
import IPTVDesignSystem

/// Maße und Aufteilung der Onboarding-Seiten auf iPhone und iPad (B-898 R10a-8). Alles hängt an der
/// **gemessenen** Fensterbreite und -höhe, nie am Gerätetyp: Das iPhone Duo zugeklappt, aufgeklappt,
/// ein iPad im Split View und ein iPhone quer ergeben so jeweils eine passende Aufteilung.
enum OnboardingLayout {
    /// Lesebreite der Spalte: breitere Fenster zentrieren den Inhalt, statt ihn aufzuziehen.
    static let columnMaxWidth: CGFloat = 560 // raster-ausnahme: Lesebreite der Spalte (R10a-8)
    /// Entwurfsmaß der Illustrationen (Breite × Höhe, Handoff „Canvas-4“); sie skalieren proportional.
    static let designWidth: CGFloat = 360 // raster-ausnahme: Illustration, Entwurfsbreite (R10a-8)
    static let designHeight: CGFloat = 430 // raster-ausnahme: Illustration, Entwurfshöhe (R10a-8)
    /// Obergrenze der Vergrößerung: auf dem iPad wächst die Grafik mit, aber nicht ins Unscharfe.
    static let maxScale: CGFloat = 1.5 // raster-ausnahme: Illustration, größte Skalierung (R10a-8)
    /// Darunter ist für die Illustration kein Platz mehr; dann scrollt die Seite nur mit dem Text.
    static let minIllustrationHeight: CGFloat = 120 // raster-ausnahme: Illustration, kleinste Höhe (R10a-8)
    /// Abstand zwischen Illustration und Textblock.
    static let stageGap: CGFloat = Spacing.s16

    /// Skalierung, mit der die Illustration proportional in `size` passt (nie größer als `maxScale`).
    static func scale(fitting size: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0 else { return 0 }
        return min(size.width / designWidth, size.height / designHeight, maxScale)
    }

    /// Höhe, die die Illustration bei dieser Breite und dieser freien Höhe **gemeinsam** bekommt:
    /// Entwurfshöhe mal die Skalierung aus `scale(fitting:)`. Dieselbe Rechnung wie in
    /// `OnboardingFittedIllustration`, damit die zugewiesene Box exakt so hoch ist wie die gezeichnete
    /// Grafik (kein Spalt zum Text, der Auslauf trifft die Grafik).
    static func illustrationHeight(width: CGFloat, freeHeight: CGFloat) -> CGFloat {
        designHeight * scale(fitting: CGSize(width: width, height: freeHeight))
    }

    /// Kleinste Höhe, ab der die Illustration noch gezeichnet wird: `minIllustrationHeight`, bei sehr
    /// schmaler Spalte höchstens die Höhe, die die Breite allein erlaubt.
    static func minimumIllustrationHeight(width: CGFloat) -> CGFloat {
        min(minIllustrationHeight, illustrationHeight(width: width, freeHeight: .greatestFiniteMagnitude))
    }

    /// Mindesthöhe der Bühne: kleinste Illustration, Abstand, Textblock. Darunter wählt `ViewThatFits`
    /// den scrollenden Text ohne Illustration.
    static func minimumStageHeight(width: CGFloat, textHeight: CGFloat) -> CGFloat {
        minimumIllustrationHeight(width: width) + stageGap + textHeight
    }
}

/// Zeichnet die Illustration im Entwurfsmaß und skaliert sie proportional in den angebotenen Platz.
struct OnboardingFittedIllustration<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        GeometryReader { proxy in
            let scale = OnboardingLayout.scale(fitting: proxy.size)
            content
                .frame(width: OnboardingLayout.designWidth, height: OnboardingLayout.designHeight)
                .scaleEffect(scale)
                .frame(width: OnboardingLayout.designWidth * scale,
                       height: OnboardingLayout.designHeight * scale)
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }
}

/// Teilt die Seite in Illustration (bekommt die Höhe über dem Textblock) und Textblock. Beide
/// überlappen nie. Bleibt oberhalb der Skalierungsgrenze Platz übrig (iPad, Duo offen), steht die
/// Gruppe vertikal zentriert statt Text unten und leere Mitte. Erste Unteransicht: Illustration,
/// zweite: Textblock.
struct OnboardingStageLayout: Layout {
    private func textHeight(_ text: LayoutSubview, width: CGFloat) -> CGFloat {
        text.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let width = proposal.width ?? OnboardingLayout.columnMaxWidth
        let minimum = OnboardingLayout.minimumStageHeight(
            width: width, textHeight: textHeight(subviews[1], width: width))
        return CGSize(width: width, height: max(proposal.height ?? minimum, minimum))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let text = textHeight(subviews[1], width: bounds.width)
        let free = max(bounds.height - text - OnboardingLayout.stageGap, 0)
        let illustration = OnboardingLayout.illustrationHeight(width: bounds.width, freeHeight: free)
        let top = bounds.minY + (bounds.height - (illustration + OnboardingLayout.stageGap + text)) / 2
        subviews[0].place(at: CGPoint(x: bounds.minX, y: top), anchor: .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: illustration))
        subviews[1].place(at: CGPoint(x: bounds.minX, y: top + illustration + OnboardingLayout.stageGap),
                          anchor: .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: text))
    }
}

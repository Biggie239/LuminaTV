import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// B-877: Eine Zeile im tvOS-Blatt „Startseite anpassen", deren Art ausgeblendet ist (Filme aus
/// nimmt Bühne, Beliebte Filme und Filme entdecken mit). Nicht schaltbar und nicht fokussierbar —
/// sonst bliebe der Fokus an einer toten Zeile hängen. Der Hinweis sagt, wo man sie einblendet;
/// der Zustand steht als Text da, nicht nur als Abdunklung.
struct TVHiddenSectionRow: View {
    @Environment(\.colorScheme) private var colorScheme
    let section: HomeSection

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s8) {
            Text(HomeSectionLabel.title(for: section))
                .font(TextRole.lineTitle.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            Text(HomeSectionLabel.hiddenByContentSectionHint)
                .font(TextRole.meta.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        }
        .padding(.horizontal, Spacing.s32)
        .padding(.vertical, Spacing.s24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            DesignTokens.elevatedBackground(for: colorScheme),
            in: RoundedRectangle(cornerRadius: Radius.tv.surface)
        )
        .opacity(DesignTokens.disabledCardOpacity)
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text("Aus"))
    }
}

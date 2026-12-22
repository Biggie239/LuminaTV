import SwiftUI
import IPTVDesignSystem

/// Auswahlzeile der Apple-TV-Einstellungen (B-898 R10 E8a, N1/N6): Titel links, Begleitinhalt
/// (Vorschauchip, Zähler) und **rechtsbündig** der Haken. Der Haken-Platz bleibt auch ohne Auswahl
/// reserviert, damit Begleitinhalte über alle Zeilen einer Liste fluchten.
///
/// Der Haken ist neutral (Text primär, `lineTitle` fett) und trägt den Zustand als Zeichen, nie
/// über Farbe (N6). Fläche `elevatedBackground`, Karte 40/24 mit `Radius.tv.surface`; abgeblendet wird
/// am Aufrufer; der Ring kommt vom Knopfstil: `.tvActionRowButtonStyle()` am Knopf.
struct TVSelectionRowLabel<Trailing: View>: View {
    let title: Text
    var explanation: LocalizedStringKey?
    let isSelected: Bool
    var singleLine = false
    private let trailing: Trailing

    @Environment(\.colorScheme) private var colorScheme

    init(
        title: Text,
        explanation: LocalizedStringKey? = nil,
        isSelected: Bool,
        singleLine: Bool = false,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.explanation = explanation
        self.isSelected = isSelected
        self.singleLine = singleLine
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: Spacing.s20) {
            VStack(alignment: .leading, spacing: Spacing.s8) {
                title
                    .font(TextRole.lineTitle.font)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .lineLimit(singleLine ? 1 : nil)
                if let explanation {
                    Text(explanation)
                        .font(TextRole.meta.font)
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                }
            }
            Spacer(minLength: Spacing.s12)
            trailing
            checkmarkSlot
        }
        .padding(.horizontal, Spacing.s40)
        .padding(.vertical, Spacing.s24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            DesignTokens.elevatedBackground(for: colorScheme),
            in: RoundedRectangle(cornerRadius: Radius.tv.surface)
        )
    }

    /// Fester Platz am rechten Rand; ohne Auswahl bleibt er leer, aber reserviert.
    private var checkmarkSlot: some View {
        Image(systemName: "checkmark")
            .font(TextRole.lineTitle.font.weight(.bold))
            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            .opacity(isSelected ? 1 : 0)
            .accessibilityHidden(true)
    }
}

extension TVSelectionRowLabel where Trailing == EmptyView {
    init(title: Text, explanation: LocalizedStringKey? = nil, isSelected: Bool, singleLine: Bool = false) {
        self.init(title: title, explanation: explanation, isSelected: isSelected, singleLine: singleLine) { EmptyView() }
    }
}

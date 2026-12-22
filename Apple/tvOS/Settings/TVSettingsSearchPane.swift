import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// „Suche"-Pane des tvOS-Split-Views (B-838): genau eine Häkchen-Karte, die Erwachseneninhalte aus
/// der Suche nimmt. Karten-Muster, Maße und A11y-Regeln wie `TVSettingsPlaybackPane.settingRow`
/// (Häkchen als Zustandssignal, nie nur Farbe). Ab Werk **an**, gerätelokal, nur für die Suche; der
/// Rail-Chip liest denselben `@AppStorage`-Schlüssel.
struct TVSettingsSearchPane: View {
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(AdultSearchFilterSetting.key) private var excludesAdult = AdultSearchFilterSetting.defaultValue

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s16) {
                sectionCaption
                filterRow
                footnote
            }
            .padding(.horizontal, Spacing.s32)
            .padding(.bottom, Spacing.s24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var sectionCaption: some View {
        Text("Suche")
            .font(TextRole.small.font)
            .tracking(TextRole.smallTracking)
            .textCase(.uppercase)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .accessibilityAddTraits(.isHeader)
    }

    private var filterRow: some View {
        Button {
            excludesAdult.toggle()
        } label: {
            TVSelectionRowLabel(title: Text("Erwachseneninhalte in der Suche ausblenden"), isSelected: excludesAdult)
        }
        .tvActionRowButtonStyle()
        .accessibilityValue(Text(excludesAdult ? "Ein" : "Aus"))
        .accessibilityAddTraits(.isToggle)
    }

    private var footnote: some View {
        Text(
            "Blendet Kategorien aus, die als Erwachseneninhalt gekennzeichnet oder am Namen erkennbar sind. Nur für die Suche. Erkennung nicht lückenlos."
        )
        .font(TextRole.meta.font)
        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        .padding(.horizontal, Spacing.s40)
        .accessibilityElement(children: .combine)
    }
}

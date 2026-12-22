import SwiftUI
import IPTVDesignSystem
import IPTVModels

/// **Die Karte „Titel“ der Mediathek auf dem Apple TV** (B-908 P7-2, Plan §31.0, A11): der Schalter „Doppelte Titel
/// zusammenfassen“ als Häkchen-Zeile (Zustand nie nur über Farbe).
///
/// Der Schalter ist gerätelokal (`TitleGroupingUserSetting`, Schlüssel `titleGroupingEnabled`, ab Werk an) und schreibt
/// nur diesen einen `UserDefaults`-Schlüssel, und zwar über `TitleGroupingUserSetting.setEnabled` (dort zählt die Wechsel-Epoche);
/// `@AppStorage` liest nur. Kein Datenbankschreiber hängt an ihm. Ob die Karte
/// angeboten wird, entscheidet die Mediathek über das Lese-Tor (`TVSettingsLibraryRules.blocks`).
struct TVSettingsTitleGroupingCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(TitleGroupingUserSetting.key) private var isOn = TitleGroupingUserSetting.defaultValue

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s16) {
            Text("Titel")
                .font(TextRole.small.font)
                .tracking(TextRole.smallTracking)
                .textCase(.uppercase)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .accessibilityAddTraits(.isHeader)
            Button {
                TitleGroupingUserSetting.setEnabled(!isOn)
            } label: {
                TVSelectionRowLabel(title: Text("Doppelte Titel zusammenfassen"), isSelected: isOn)
            }
            .tvActionRowButtonStyle()
            .accessibilityValue(Text(isOn ? "Ein" : "Aus"))
            .accessibilityAddTraits(.isToggle)
            Text("Fassungen desselben Films oder derselben Serie erscheinen einmal. Die Fassung wählst du auf der Detailseite. Gilt nur auf diesem Apple TV.")
                .font(TextRole.meta.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .padding(.top, Spacing.s8)
        }
        .padding(.bottom, Spacing.s12)
    }
}

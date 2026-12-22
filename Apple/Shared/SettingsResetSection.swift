import SwiftUI
import IPTVDesignSystem

/// Einstieg „Lokal löschen" (B-728/B-803). Wie bei `SourceManagementSection`s
/// `isAddingSource` registriert `SettingsICloudAndDataPage` den eigentlichen `.navigationDestination`
/// direkt am `Form` (B-412-Lehre) — diese Section trägt nur den Knopf und das Binding dafür.
struct SettingsResetSection: View {
    @Binding var isShowingResetConfirmation: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Section {
            Button {
                isShowingResetConfirmation = true
            }
            label: {
                SettingsActionRowLabel(
                    title: "Lokal löschen…",
                    leadingSymbol: "trash",
                    isDestructive: true,
                    trailingSymbol: "chevron.right"
                )
            }
            .leinwandFocusableButtonStyle()
            .settingsActionRowInsets()
            .accessibilityHint(Text(
                "Öffnet die Bestätigung für die Löschung nur auf diesem Gerät."
            ))
        } header: {
            Text("Daten löschen")
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
    }
}

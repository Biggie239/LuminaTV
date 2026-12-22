import SwiftUI
import IPTVDesignSystem

/// Zurücksetzen-Pane des tvOS-Split-Views (B-728) — Vorbild `TVSettingsAboutPane`: Caption,
/// Erklärtext und ein einzelner Einstieg. Der Drill-in zur Bestätigung läuft über
/// `TVSettingsRoute.resetConfirmation` an der Shell (B-412-Muster).
struct TVSettingsResetPane: View {
    let navigate: (TVSettingsRoute) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s16) {
                sectionCaption
                TVResetInformationCard {
                    Text(AppResetScopeText.scope)
                        .font(TextRole.body.font)
                        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                }
                TVResetInformationCard {
                    Text("Eine zusätzliche iCloud-Löschung kannst du auf der nächsten Seite ausdrücklich auswählen.")
                        .font(TextRole.meta.font)
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                }
                entryButton
            }
            .padding(.horizontal, Spacing.s32)
            .padding(.bottom, Spacing.s24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var sectionCaption: some View {
        Text("Lokal löschen")
            .font(TextRole.small.font)
            .tracking(TextRole.smallTracking)
            .textCase(.uppercase)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
    }

    private var entryButton: some View {
        Button {
            navigate(.resetConfirmation)
        } label: {
            TVActionRowLabel(title: "Lokal löschen…", symbol: "trash", role: .destructive)
        }
        .tvActionRowButtonStyle()
        .accessibilityHint(Text(
            "Öffnet die Bestätigung für die Löschung nur auf diesem Apple TV."
        ))
    }
}

/// Gemeinsame, nicht auslösende CINÉ-Karte für die beiden Reset-Ansichten auf Apple TV.
struct TVResetInformationCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Spacing.s40)
            .padding(.vertical, Spacing.s24)
            .background(
                DesignTokens.elevatedBackground(for: colorScheme),
                in: RoundedRectangle(cornerRadius: Radius.tv.surface)
            )
    }
}

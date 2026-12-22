import SwiftUI
import IPTVDesignSystem

/// Leerzustand 5b (Handoff): ersetzt das Quellen-Pane vollständig, solange keine Quelle existiert
/// — zentrierte Karte mit Inbox-Glyphe, Titel und einem vorfokussierten neutralen Knopf, der über
/// `TVSettingsRoute.addSource` in den (noch gestubbten, Task 5 baut ihn) Hinzufügen-Flow führt.
/// Task 2 baut das eigentliche Karten-Pane für den nicht-leeren Fall in `TVSettingsSplitView`.
struct TVSettingsEmptyStatePane: View {
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isCTAFocused: Bool

    var body: some View {
        VStack(spacing: Spacing.s32) {
            Image(systemName: "tray")
                // raster-ausnahme: Symbolgröße der Leerzustand-Karte (Handoff 5b), keine Textrolle
                .font(.system(size: 64))
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                // Rein dekorativ — der Titel darunter trägt die eigentliche Aussage für VoiceOver.
                .accessibilityHidden(true)

            Text("Noch keine Quellen")
                .font(TextRole.rowTitle.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .multilineTextAlignment(.center)

            // Neutraler Dialogknopf (E8, N2): Amber gibt es nur im Fokusring.
            DialogButtonStack {
                NavigationLink(value: TVSettingsRoute.addSource) {
                    DialogButtonLabel(title: "Quelle hinzufügen")
                }
                .dialogButtonStyle(onCard: true)
                .focused($isCTAFocused)
                .accessibilityHint(Text("Startet die Einrichtung einer neuen Quelle."))
            }
        }
        .padding(Spacing.s40)
        .frame(maxWidth: GridMetrics(windowWidth: 0, isTV: true).readableTextWidth)
        .background(
            DesignTokens.elevatedBackground(for: colorScheme),
            in: RoundedRectangle(cornerRadius: Radius.tv.surface)
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Vorfokussierter CTA (Handoff 5b): einziges sinnvolles Ziel im Leerzustand, deshalb
        // Default-Fokus hier statt auf einer Rail-Zeile.
        .defaultFocus($isCTAFocused, true)
    }
}

import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// **Eine Karte im Bereich „TV-Programm“ auf Apple TV** (B-905 PR 7b, Plan §25.7/§25.8):
/// Titel, optionaler Anbieter-Hinweis, Statuszeile (Symbol + Text, Statusrot nur am Fehlersymbol)
/// und rechts „Ein“/„Aus“ (P7-V3). Ein `Button` mit dem Ring nach dem Radius der Fläche (`.tvActionRowButtonStyle()`).
///
/// VoiceOver (§25.8): Die ganze Karte ist ein Element — Label = Name, Wert = „Status, Ein/Aus“,
/// Hinweis = „Auswählen: Details öffnen“.
struct TVEPGSourceCard: View {
    let row: EPGSourceRow
    let status: EPGSourceRowStatus?
    var focusedTarget: FocusState<TVProgrammeFocusTarget?>.Binding
    let confirmationID: UUID?
    let onConfirmFocus: (UUID) -> Void
    let onSelect: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .center, spacing: Spacing.s24) {
                VStack(alignment: .leading, spacing: Spacing.s8) {
                    row.titleText
                        .font(TextRole.lineTitle.font)
                        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                    if let note = row.note {
                        note.text
                            .font(TextRole.meta.font)
                            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                            .multilineTextAlignment(.leading)
                    }
                    if let status {
                        TVEPGSourceStatusView(status: status)
                    }
                }
                Spacer(minLength: Spacing.s16)
                // E8 (A1, wie der Rail-Chip E6): „Ein“ ist Haken plus Text primär, „Aus“ Text sekundär ohne
                // Symbol. Der Zustand hängt nie nur an der Farbe.
                HStack(spacing: Spacing.s8) {
                    if row.isOn {
                        Image(systemName: "checkmark")
                            .accessibilityHidden(true)
                    }
                    Text(row.isOn ? "Ein" : "Aus")
                }
                .font(TextRole.lineTitle.font)
                .foregroundStyle(
                    row.isOn
                        ? DesignTokens.primaryText(for: colorScheme)
                        : DesignTokens.secondaryText(for: colorScheme)
                )
            }
            .padding(.horizontal, Spacing.s32)
            .padding(.vertical, Spacing.s24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                DesignTokens.elevatedBackground(for: colorScheme),
                in: RoundedRectangle(cornerRadius: Radius.tv.surface)
            )
            .contentShape(Rectangle())
            .modifier(TVProgrammeFocusConfirmation(id: confirmationID, onConfirm: onConfirmFocus))
        }
        .tvActionRowButtonStyle()
        .focused(focusedTarget, equals: .row(row.id))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(row.titleText)
        .accessibilityValue(Text(accessibilityValueText))
        .accessibilityHint(Text(EPGSourcesText.selectToOpenDetails))
    }

    private var accessibilityValueText: String {
        let onOff = row.isOn ? String(localized: "Ein") : String(localized: "Aus")
        guard let status else { return onOff }
        let phase = status.phase.announcementText(updatedAt: EPGSourcesText.relative)
        return "\(phase), \(onOff)"
    }
}

/// Liest den tatsächlichen Fokus am Button-Label. Ein Schreibwunsch an FocusState setzt dieses Signal nicht.
struct TVProgrammeFocusConfirmation: ViewModifier {
    let id: UUID?
    let onConfirm: (UUID) -> Void

    @Environment(\.isFocused) private var isFocused

    func body(content: Content) -> some View {
        content.onChange(of: isFocused ? id : nil, initial: true) { _, confirmedID in
            if let confirmedID { onConfirm(confirmedID) }
        }
    }
}

/// **Statuszeile für Karte und Detail-Statuskarte auf Apple TV** (B-905 PR 7b, Plan §25.8):
/// Symbol + Text (nie allein Farbe; Statusrot nur am Fehlersymbol), bei Rang 2–5 zusätzlich
/// das Alter als zweite Zeile. Kein Fokusziel, keine animierten Übergänge (Reduce Motion).
struct TVEPGSourceStatusView: View {
    let status: EPGSourceRowStatus

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s8) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s12) {
                Image(systemName: status.phase.symbolName)
                    .font(TextRole.meta.font)
                    .foregroundStyle(
                        status.phase.isFailure
                            ? DesignTokens.statusRed(for: colorScheme)
                            : DesignTokens.secondaryText(for: colorScheme)
                    )
                    .accessibilityHidden(true)
                status.phase.text(updatedAt: EPGSourcesText.relative)
                    .font(TextRole.meta.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .multilineTextAlignment(.leading)
            }
            if let age = status.age {
                Text(EPGSourcesText.updated(EPGSourcesText.relative(age)))
                    .font(TextRole.meta.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// **Meldungszeile als nicht fokussierbare Karte auf Apple TV** (V-5): Symbol in Statusrot und
/// Text, nie allein über Farbe.
struct TVEPGNoticeCard: View {
    let message: EPGSourceWriteModel.Message

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.s16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(TextRole.lineTitle.font)
                .foregroundStyle(DesignTokens.statusRed(for: colorScheme))
                .accessibilityHidden(true)
            message.text
                .font(TextRole.body.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .multilineTextAlignment(.leading)
        }
        .padding(.horizontal, Spacing.s32)
        .padding(.vertical, Spacing.s24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            DesignTokens.elevatedBackground(for: colorScheme),
            in: RoundedRectangle(cornerRadius: Radius.tv.surface)
        )
        .accessibilityElement(children: .combine)
    }
}

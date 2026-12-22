import SwiftUI
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// **Eine Kategorie-Zeile der Seite „Inhalt“ auf dem Apple TV** (B-906 PR E, Plan 5.3): Titel und Unterzeile mit
/// Anzahl und Zustand **in Worten** links, rechts zwei Fokusziele — Auge und Schloss. **Der Titel ist kein
/// Fokusziel.** Fokus zeigt allein der Bernstein-Ring (B-754).
///
/// - **Keine `.disabled`-Fokusziele** (Design.md, Apple TV — Kataloge): Ein Knopf, der unter dem Fokus abgeschaltet
///   wird, wirft den Fokus aus der Zeile. Nicht verfügbar heißt hier abgeblendet und für VoiceOver
///   „Nicht verfügbar“; der Speicher verweigert das Schreiben ohnehin (`ContentOverviewStore`).
/// - **Zustand nie nur über Farbe oder Symbol:** Die Unterzeile nennt „Ausgeblendet“, „Gesperrt“ usw.; Auge und
///   Schloss tragen Kategorie, Funktion und Zustand als Ansage.
/// - Die Zeile hält keinen Zustand: Alles kommt aus `row` und `mode`, geschrieben wird über die Closures.
struct TVContentOverviewRowView: View {
    let row: ContentOverviewRow
    let kind: ChannelKind
    let mode: ContentOverviewAccess.LockMode
    /// Ob Auge und Schloss schreiben dürfen (der Speicher gibt es frei).
    let allowsWriting: Bool
    let focus: FocusState<ContentOverviewFocusTarget?>.Binding
    let onToggleHidden: () -> Void
    let onLockTap: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var title: String { row.key.groupTitle ?? String(localized: "Ohne Gruppe") }

    var body: some View {
        HStack(spacing: Spacing.s24) {
            texts
            Spacer(minLength: Spacing.s16)
            eyeButton
            if mode.showsLocks { lockButton }
        }
        .padding(.horizontal, Spacing.s32)
        .padding(.vertical, Spacing.s16)
        .frame(maxWidth: .infinity, minHeight: ControlMetrics.tv.minTarget.height, alignment: .leading)
        .background(DesignTokens.elevatedBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: Radius.tv.card))
    }

    private var texts: some View {
        VStack(alignment: .leading, spacing: Spacing.s8) {
            Text(verbatim: title)
                .font(TextRole.lineTitle.font(isTV: true))
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .multilineTextAlignment(.leading)
            // Vor der PIN ohne Zahl und ohne Zustand: keine leere Zeile.
            let subtitle = ContentOverviewRowText.subtitle(for: row, kind: kind)
            if !subtitle.isEmpty {
                Text(verbatim: subtitle)
                    .font(TextRole.meta.font(isTV: true))
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .multilineTextAlignment(.leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Der Text ist ein Element; Auge und Schloss sind eigene Elemente daneben.
        .accessibilityElement(children: .combine)
    }

    // MARK: - Auge

    private var eyeButton: some View {
        let target = ContentOverviewFocusTarget.eye(row.key)
        return Button(action: onToggleHidden) {
            symbol(ContentOverviewRowText.eyeSymbol(for: row))
        }
        .buttonStyle(IPTVTvFocusButtonStyle(outline: Circle()))
        .focused(focus, equals: target)
        .opacity(allowsWriting ? 1 : DesignTokens.disabledCardOpacity)
        .accessibilityLabel(row.isHidden ? Text("\(String(title)) einblenden") : Text("\(String(title)) ausblenden"))
        .accessibilityValue(Text(ContentOverviewRowText.eyeValue(for: row).text))
        .accessibilityHint(unavailableHint(isAvailable: allowsWriting))
        .accessibilityIdentifier(target.identifier)
    }

    // MARK: - Schloss

    private var lockButton: some View {
        let target = ContentOverviewFocusTarget.lock(row.key)
        // Unlesbare Sperrliste in offener Sitzung: Schlösser aus (Plan 5.4).
        let enabled = allowsWriting && mode != .openListUnreadable
        return Button(action: onLockTap) {
            symbol(ContentOverviewRowText.lockSymbol(for: row, mode: mode))
        }
        .buttonStyle(IPTVTvFocusButtonStyle(outline: Circle()))
        .focused(focus, equals: target)
        .opacity(enabled ? 1 : DesignTokens.disabledCardOpacity)
        .accessibilityLabel(
            mode.revealsLockState && ContentOverviewRowText.isLockClosed(row)
                ? Text("\(String(title)) entsperren") : Text("\(String(title)) sperren")
        )
        .accessibilityValue(lockValue)
        .accessibilityHint(lockHint(isAvailable: enabled))
        .accessibilityIdentifier(target.identifier)
    }

    private var lockValue: Text {
        guard let word = ContentOverviewRowText.lockValue(for: row, mode: mode) else { return Text(verbatim: "") }
        return Text(word.text)
    }

    private func lockHint(isAvailable: Bool) -> Text {
        guard isAvailable else { return Text("Nicht verfügbar") }
        switch mode {
        case .pinRequired: return Text("Fragt nach der PIN")
        case .noPIN: return Text("Sperren brauchen eine PIN. Richtet eine PIN ein.")
        case .notOffered, .open, .openListUnreadable: return Text(verbatim: "")
        }
    }

    private func unavailableHint(isAvailable: Bool) -> Text {
        isAvailable ? Text(verbatim: "") : Text("Nicht verfügbar")
    }

    /// Runde Fläche mit dem Symbol, das Fokusziel ist mindestens 64 × 64 (`ControlMetrics.tv`).
    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(TextRole.lineTitle.font(isTV: true))
            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            .frame(width: ControlMetrics.tv.glassCircle, height: ControlMetrics.tv.glassCircle)
            .background(DesignTokens.chipFill(for: colorScheme), in: Circle())
            .contentShape(Circle())
    }
}

/// Zeile einer veralteten Sperre („Nicht mehr vorhanden“, Plan 4.2): nur nach der PIN und nur zum Entfernen.
struct TVStaleLockRow: View {
    let key: HiddenGroupKey
    let canRemove: Bool
    let focus: FocusState<ContentOverviewFocusTarget?>.Binding
    let onRemove: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var title: String { key.groupTitle ?? String(localized: "Ohne Gruppe") }

    var body: some View {
        let target = ContentOverviewFocusTarget.stale(key)
        HStack(spacing: Spacing.s24) {
            VStack(alignment: .leading, spacing: Spacing.s8) {
                Text(verbatim: title)
                    .font(TextRole.lineTitle.font(isTV: true))
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                Text("Nicht mehr vorhanden")
                    .font(TextRole.meta.font(isTV: true))
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            Button("Entfernen", action: onRemove)
                .buttonStyle(.leinwandChip(isSelected: false))
                .focused(focus, equals: target)
                .opacity(canRemove ? 1 : DesignTokens.disabledCardOpacity)
                .accessibilityLabel(Text("Veraltete Sperre entfernen"))
                .accessibilityHint(canRemove ? Text(verbatim: title) : Text("Nicht verfügbar"))
                .accessibilityIdentifier(target.identifier)
        }
        .padding(.horizontal, Spacing.s32)
        .padding(.vertical, Spacing.s16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.elevatedBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: Radius.tv.card))
    }
}

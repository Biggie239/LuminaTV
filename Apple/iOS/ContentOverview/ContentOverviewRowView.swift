import SwiftUI
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// **Eine Kategorie-Zeile der Seite „Inhalt“** (B-906 PR D, Plan 5.2): Titel (darf umbrechen), Unterzeile mit
/// Anzahl und Zustand **in Worten**, rechts Auge und Schloss, je mindestens 44 × 44 mit dem Symbol im
/// 24-pt-Feld.
///
/// - **Zustand nie nur über Farbe oder Symbol:** Die Unterzeile nennt „Ausgeblendet“, „Gesperrt“,
///   „Gesperrt · erkannt“, „Erkannt · freigegeben“. Die beiden Knöpfe sagen VoiceOver Kategorie, Funktion und
///   Zustand.
/// - **Kein `ViewThatFits`, kein `GeometryReader` je Zeile** (B-898): Ab den Bedienungshilfe-Größen stehen die
///   Knöpfe unter dem Text, sonst daneben — eine einzige Umgebungsgröße entscheidet für alle Zeilen gleich.
/// - Die Zeile hält keinen Zustand: Alles kommt aus `row` und `mode`, geschrieben wird über die Closures.
struct ContentOverviewRowView: View {
    let row: ContentOverviewRow
    let kind: ChannelKind
    let mode: ContentOverviewAccess.LockMode
    /// Ob Auge und Schloss schreiben dürfen (der Speicher gibt es frei; flüchtige Zahlen und laufende
    /// Schreibläufe halten sie an).
    let allowsWriting: Bool
    let onToggleHidden: () -> Void
    let onLockTap: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Symbolfeld 24 pt, wächst mit der Schrift (sonst würde das Symbol bei großer Schrift beschnitten).
    @ScaledMetric(relativeTo: .body) private var iconField = ControlMetrics.phone.iconField

    private var title: String { row.key.groupTitle ?? String(localized: "Ohne Gruppe") }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: Spacing.s8) {
                    texts
                    HStack(spacing: Spacing.s8) { controls }
                }
            } else {
                HStack(spacing: Spacing.s12) {
                    texts
                    Spacer(minLength: Spacing.s8)
                    controls
                }
            }
        }
        .padding(.vertical, Spacing.s4)
        .frame(minHeight: ControlMetrics.phone.minTarget.height)
    }

    private var texts: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text(verbatim: title)
                .font(TextRole.body.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .multilineTextAlignment(.leading)
            // Vor der PIN ohne Zahl und ohne Zustand: keine leere Zeile.
            let subtitle = ContentOverviewRowText.subtitle(for: row, kind: kind)
            if !subtitle.isEmpty {
                Text(verbatim: subtitle)
                    .font(TextRole.meta.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .multilineTextAlignment(.leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Die Zeile ist ein Element für den Text; Auge und Schloss sind eigene Elemente daneben.
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var controls: some View {
        eyeButton
        if mode.showsLocks { lockButton }
    }

    // MARK: - Auge

    private var eyeButton: some View {
        Button(action: onToggleHidden) {
            symbol(ContentOverviewRowText.eyeSymbol(for: row))
        }
        .buttonStyle(.plain)
        .disabled(!allowsWriting)
        .opacity(allowsWriting ? 1 : DesignTokens.disabledCardOpacity)
        .accessibilityLabel(row.isHidden ? Text("\(String(title)) einblenden") : Text("\(String(title)) ausblenden"))
        .accessibilityValue(Text(ContentOverviewRowText.eyeValue(for: row).text))
    }

    // MARK: - Schloss

    private var lockButton: some View {
        // Unlesbare Sperrliste in offener Sitzung: Schlösser aus (Plan 5.4).
        let enabled = allowsWriting && mode != .openListUnreadable
        return Button(action: onLockTap) {
            symbol(ContentOverviewRowText.lockSymbol(for: row, mode: mode))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : DesignTokens.disabledCardOpacity)
        .accessibilityLabel(
            mode.revealsLockState && ContentOverviewRowText.isLockClosed(row)
                ? Text("\(String(title)) entsperren") : Text("\(String(title)) sperren")
        )
        .accessibilityValue(lockValue)
        .accessibilityHint(lockHint)
    }

    private var lockValue: Text {
        guard let word = ContentOverviewRowText.lockValue(for: row, mode: mode) else { return Text(verbatim: "") }
        return Text(word.text)
    }

    private var lockHint: Text {
        switch mode {
        case .pinRequired: Text("Fragt nach der PIN")
        case .noPIN: Text("Sperren brauchen eine PIN. Richtet eine PIN ein.")
        case .notOffered, .open, .openListUnreadable: Text(verbatim: "")
        }
    }

    /// Symbol im 24-pt-Feld, die Trefferfläche mindestens 44 × 44.
    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(TextRole.body.font)
            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            .frame(width: iconField, height: iconField)
            .frame(
                minWidth: ControlMetrics.phone.minTarget.width, minHeight: ControlMetrics.phone.minTarget.height
            )
            .contentShape(.rect)
    }
}

/// Zeile einer veralteten Sperre („Nicht mehr vorhanden“, Plan 4.2): nur nach der PIN und nur zum Entfernen.
struct StaleLockRow: View {
    let key: HiddenGroupKey
    let canRemove: Bool
    let onRemove: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var title: String { key.groupTitle ?? String(localized: "Ohne Gruppe") }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: Spacing.s8) { texts; removeButton }
            } else {
                HStack(spacing: Spacing.s12) { texts; Spacer(minLength: Spacing.s8); removeButton }
            }
        }
        .padding(.vertical, Spacing.s4)
        .frame(minHeight: ControlMetrics.phone.minTarget.height)
    }

    private var texts: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text(verbatim: title)
                .font(TextRole.body.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            Text("Nicht mehr vorhanden")
                .font(TextRole.meta.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var removeButton: some View {
        Button("Entfernen", action: onRemove)
            .buttonStyle(.leinwandChip(isSelected: false))
            .disabled(!canRemove)
            .accessibilityLabel(Text("Veraltete Sperre entfernen"))
            .accessibilityHint(Text(verbatim: title))
    }
}

/// Knopf der Sammelaktionen („Alle anzeigen“, „Alle ausblenden“): eine sichtbare Kapsel auf der Fläche 2 mit
/// Haarlinie, gleiche Höhe, die volle Breite der zugewiesenen Spalte. Der Sekundärknopf der Leinwand
/// (`chipFill`) hebt sich auf den Karten der Einstellungen kaum ab; diese Fassung zeichnet die Form deshalb
/// selbst (Fläche und Linie aus den Tokens) und nimmt sonst dessen Maße.
///
/// Eine Zeile bei Standardgrößen (Beschriftung `description`, halbfett, schrumpft höchstens bis 85 %); bei
/// Bedienungshilfe-Größen darf sie umbrechen. Abgeschaltet: Der Aufrufer blendet mit `disabledCardOpacity` ab.
struct ContentOverviewBulkButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private static let minimumScale = 0.85

    func makeBody(configuration: Configuration) -> some View {
        let wraps = dynamicTypeSize.isAccessibilitySize
        configuration.label
            .font(TextRole.description.font.weight(.semibold))
            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            .multilineTextAlignment(.center)
            .lineLimit(wraps ? nil : 1)
            .minimumScaleFactor(wraps ? 1 : Self.minimumScale)
            .padding(.horizontal, Spacing.s12)
            .frame(maxWidth: .infinity, minHeight: ControlMetrics.phone.buttonHeight)
            .background(
                configuration.isPressed
                    ? DesignTokens.chipFill(for: colorScheme)
                    : DesignTokens.surface2(for: colorScheme),
                in: Capsule()
            )
            .overlay(Capsule().strokeBorder(DesignTokens.separator(for: colorScheme), lineWidth: Spacing.hairline))
            .contentShape(Capsule())
    }
}

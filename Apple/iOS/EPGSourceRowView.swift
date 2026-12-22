import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// **Eine Zeile der Liste „TV-Programm“** (B-905 PR 6a, Plan §24.4/§24.9, Zeilensprache R10a): Titel primär, der
/// Status mit Symbol sekundär, ein Fehler nur über das Symbol in Statusrot. Rechts der Schalter (ab 6b bedienbar).
///
/// **Der Schalter zeigt immer, was die Abfrage liefert (U1):** Er hat keinen eigenen Stand; ein Umlegen löst nur die
/// Handlung aus, und schlägt sie fehl, springt er von selbst zurück. Während eines Schreibauftrags ist er gesperrt.
///
/// Ab Bedienungshilfe-Schrift steht der Schalter in einer eigenen Zeile unter dem Text, mit der Kurzbeschriftung
/// „Ein“/„Aus“. Für VoiceOver ist die Zeile ein Element: Name, Status und Schalterzustand.
struct EPGSourceRowView: View {
    let row: EPGSourceRow
    let status: EPGSourceRowStatus?
    /// Ein Schreibauftrag läuft: Bedienelemente gesperrt (U4).
    var isDisabled = false
    /// Der Schalter wurde umgelegt (neuer Zustand); die Seite löst die Handlung aus.
    var onToggle: (Bool) -> Void = { _ in }
    /// VoiceOver „Nach oben“/„Nach unten“ — `nil` am Rand und für Zeilen ohne Reihenfolge.
    var onMoveUp: (() -> Void)?
    var onMoveDown: (() -> Void)?
    /// Tippen auf die Zeile öffnet die Details (V-2, PR 6c). Das Ziel hängt nie an dieser Zeile (B-412): Die Seite setzt nur
    /// die Kennung.
    var onOpen: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: Spacing.s8) {
                    texts
                    switchControl(showsLabel: true)
                }
            } else {
                HStack(spacing: Spacing.s12) {
                    texts
                    Spacer(minLength: Spacing.s8)
                    switchControl(showsLabel: false)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: ControlMetrics.phone.minTarget.height, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityActions {
            if let onOpen { Button(EPGSourcesText.details, action: onOpen) }
            if let onMoveUp { Button(EPGSourcesText.moveUp, action: onMoveUp) }
            if let onMoveDown { Button(EPGSourcesText.moveDown, action: onMoveDown) }
        }
    }

    /// Die Tippfläche ist der Textbereich allein; der Schalter bleibt eine eigene Fläche (keine Doppelauslösung).
    private var texts: some View {
        textBlock
            .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { onOpen?() }
    }

    private var textBlock: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            row.titleText
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .multilineTextAlignment(.leading)
            if let note = row.note {
                note.text
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .multilineTextAlignment(.leading)
            }
            if let status {
                statusLine(status)
            }
        }
    }

    private func statusLine(_ status: EPGSourceRowStatus) -> some View {
        EPGSourceStatusLine(status: status)
    }

    /// Der Zustand ist nur Anzeige: `get` liefert die Wahrheit der Abfrage, `set` löst die Handlung aus (U1).
    private var isOn: Binding<Bool> {
        Binding(get: { row.isOn }, set: { onToggle($0) })
    }

    @ViewBuilder
    private func switchControl(showsLabel: Bool) -> some View {
        if showsLabel {
            Toggle(isOn: isOn) {
                row.isOn ? Text("Ein") : Text("Aus")
            }
            .disabled(isDisabled)
        } else {
            Toggle(isOn: isOn) { row.titleText }
                .labelsHidden()
                .disabled(isDisabled)
        }
    }

    static func relative(_ date: Date) -> String {
        EPGSourcesText.relative(date)
    }
}

/// Symbol, Wort und — bei Rang 2–5 — das Alter als zweite Zeile. Zustand nie nur über Farbe: Symbol und Text. Geteilt von
/// Zeile und Detail (PR 6c).
struct EPGSourceStatusLine: View {
    let status: EPGSourceRowStatus
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Label {
                status.phase.text(updatedAt: EPGSourcesText.relative)
                    .multilineTextAlignment(.leading)
            } icon: {
                Image(systemName: status.phase.symbolName)
                    .foregroundStyle(status.phase.isFailure
                        ? DesignTokens.statusRed(for: colorScheme)
                        : DesignTokens.secondaryText(for: colorScheme))
            }
            .font(.footnote)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            if let age = status.age {
                Text(EPGSourcesText.updated(EPGSourcesText.relative(age)))
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
        }
    }
}

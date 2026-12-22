import SwiftUI
import IPTVDesignSystem

struct SettingsSelectionRow: View {
    let title: LocalizedStringKey
    let selection: String?
    let isAvailable: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: SettingsRowMetrics.titleToDetail) {
                Text(title)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                Text(selection ?? String(localized: "Nicht verfügbar"))
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
            Spacer()
            if isAvailable {
                Image(systemName: "chevron.right")
                    .foregroundStyle(DesignTokens.tertiaryText(for: colorScheme))
                    .accessibilityHidden(true)
            }
        }
        // B-516: mehr vertikale Luft auf tvOS (Gerätetest) — vor `contentShape`, damit die
        // größere Zeile auch als Fokus-/Tap-Ziel zählt. iOS unverändert.
        .leinwandTVRowBreathingRoom()
        .contentShape(Rectangle())
    }
}

/// **Beschriftung der Aktionszeile** der Einstellungen (B-898 R10a-2, Zeilensprache): ein Textknopf über die ganze
/// Zeile, Mindesthöhe 44. Sie ersetzt die fünf einzeln gebauten Kopien (Weblink, Rechtliches, Diagnoseberichte,
/// „Lokal löschen…“, „TMDB im Web“). Der umgebende `Button`, `Link` oder `ShareLink` bleibt beim Aufrufer — Ziel,
/// Sperre (`.disabled`) und Hinweis ändern sich dadurch nicht.
///
/// **Gesperrt** (`.disabled`, B-898 R10 E8b): Titel und vorderes Zeichen stehen in Text tertiär, auch das
/// Statusrot der zerstörerischen Aktion (wie `SecondaryActionButtonStyle.labelColor`). Die Zeile liest `isEnabled`.
///
/// Farben nur über Rollen: Titel Text primär, Untertitel Text sekundär, Zeichen am Ende Text tertiär. Eine
/// zerstörerische Aktion trägt ihr Zeichen vorn in Statusrot; der Titel bleibt Text primär, denn Statusrot ist im
/// Dunkelmodus auf Flächen nur für Punkt und Linie freigegeben (`DesignTokens.statusRed`) — die Warnung steht
/// zusätzlich im Wort und in der Bestätigung der Zielseite, nie nur in der Farbe.
struct SettingsActionRowLabel: View {
    let title: LocalizedStringKey
    var subtitle: String?
    /// Zeichen vor dem Titel („Lokal löschen…“, „PIN entfernen…“).
    var leadingSymbol: String?
    /// Färbt das vordere Zeichen in Statusrot.
    var isDestructive = false
    /// Zeichen am Ende: Chevron für Seiten in der App, Pfeil für den Browser, Teilen-Symbol. `nil` bei Zeilen, die
    /// keine Seite öffnen, sondern eine Bestätigung („PIN entfernen…“).
    var trailingSymbol: String?
    /// Laufender Vorgang („Verbinden“): ein Fortschrittskreisel ersetzt das vordere Zeichen, und die Zeile bleibt
    /// auch gesperrt lesbar (Text primär), damit der Kreisel nicht neben mattem Text steht.
    var isWorking = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabledByEnvironment

    /// Ein laufender Vorgang gilt als „frei“ für die Farbe (siehe `isWorking`).
    private var isEnabled: Bool { isEnabledByEnvironment || isWorking }

    /// Farbe des Titels: Text primär, gesperrt Text tertiär (wie `SecondaryActionButtonStyle.labelColor`).
    static func titleColor(isEnabled: Bool, scheme: ColorScheme) -> Color {
        isEnabled ? DesignTokens.primaryText(for: scheme) : DesignTokens.tertiaryText(for: scheme)
    }

    /// Farbe des vorderen Zeichens: frei neutral Text primär oder zerstörerisch Statusrot, gesperrt in beiden Fällen
    /// Text tertiär.
    static func leadingSymbolColor(isEnabled: Bool, isDestructive: Bool, scheme: ColorScheme) -> Color {
        guard isEnabled else { return DesignTokens.tertiaryText(for: scheme) }
        return isDestructive ? DesignTokens.statusRed(for: scheme) : DesignTokens.primaryText(for: scheme)
    }

    var body: some View {
        HStack(spacing: SettingsRowMetrics.symbolToText) {
            if isWorking {
                ProgressView()
                    .accessibilityHidden(true)
            } else if let leadingSymbol {
                Image(systemName: leadingSymbol)
                    .foregroundStyle(
                        Self.leadingSymbolColor(isEnabled: isEnabled, isDestructive: isDestructive, scheme: colorScheme)
                    )
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: SettingsRowMetrics.titleToDetail) {
                Text(title)
                    .foregroundStyle(Self.titleColor(isEnabled: isEnabled, scheme: colorScheme))
                if let subtitle {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                }
            }
            Spacer(minLength: SettingsRowMetrics.titleToTrailing)
            if let trailingSymbol {
                Image(systemName: trailingSymbol)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(DesignTokens.tertiaryText(for: colorScheme))
                    .accessibilityHidden(true)
            }
        }
        // Vertikaler Innenraum und Mindesthöhe liegen hier in der Zeile, nicht in den Zeilenrändern der Liste
        // (`settingsActionRowInsets()`): So ist die ganze Zeile die Bedienfläche, ohne dass sie höher wird als
        // eine Zeile des Systems, und bei großer Schrift behält der Text seinen Abstand.
        .padding(.vertical, Spacing.s8)
        .frame(minHeight: SettingsRowMetrics.minimumHeight)
        .contentShape(Rectangle())
    }
}

extension View {
    /// Zeilenränder der Aktionszeile (`SettingsActionRowLabel`): oben und unten null, seitlich der Systemwert 20.
    /// Gehört an den `Button`, `Link` oder `ShareLink` in einer `Form` oder `List`. Auf tvOS ohne Wirkung.
    @ViewBuilder
    func settingsActionRowInsets() -> some View {
        #if os(iOS)
        self.listRowInsets(EdgeInsets(top: 0, leading: Spacing.s20, bottom: 0, trailing: Spacing.s20))
        #else
        self
        #endif
    }
}

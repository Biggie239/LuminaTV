import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// **Die Sperrseite der harten Grenze** (B-876 PR 6): „Gesperrt" und „PIN eingeben" — mehr nicht.
/// Sie nennt nie Titel, Bild, Namen oder Kategorie des gesperrten Ziels (Plan Abschnitt 3).
///
/// iPhone und iPad: Systemknöpfe mit 44 pt Mindesthöhe. Apple TV: Aktionszeilen (`TVActionRowLabel`)
/// mit dem Bernstein-Ring als einzigem Fokuszeichen (`.tvActionRowButtonStyle()`).
///
/// Bei unlesbarem Speicher (`.blocked`) kommt „Erneut versuchen" dazu — wie am Einstellungen-Tor.
struct ParentalGatePanel: View {
    let state: ParentalContentGate
    let showsCloseButton: Bool
    let onEnterPIN: () -> Void
    let onRetry: () -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        #if os(tvOS)
        tvBody
        #else
        phoneBody
            // Nur Debug (`DesignMeasure`): Messmarke „das Sperrpanel steht“ für die gehosteten Sperrtests.
            .designMeasured(Self.measureID)
        #endif
    }

    /// Kennung der Messmarke (nur Debug, `DesignMeasure`): Das sichtbare Sperrpanel der Zielansicht.
    static let measureID = "parental-gate-panel"

    private var title: LocalizedStringKey { "Gesperrt" }

    private var text: LocalizedStringKey {
        state == .blocked
            ? "Der Schlüsselbund antwortet gerade nicht. Deshalb bleibt dieser Inhalt zur Sicherheit gesperrt."
            : "Dieser Inhalt ist mit der Jugendschutz-PIN gesperrt."
    }

    #if !os(tvOS)
    private var phoneBody: some View {
        ScrollView {
            VStack(spacing: StatePanelMetrics.stackSpacing) {
                Image(systemName: "lock.fill")
                    .font(.largeTitle)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .accessibilityHidden(true)
                Text(title)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .accessibilityAddTraits(.isHeader)
                Text(text)
                    .font(.body)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                // E8, N2: alle Knöpfe neutral, gleich groß, untereinander in voller Spaltenbreite; Reihenfolge wie bisher.
                VStack(spacing: StatePanelMetrics.actionSpacing) {
                    Button(action: onEnterPIN) { DialogButtonLabel(title: "PIN eingeben") }
                        .dialogButtonStyle()
                    if state == .blocked {
                        Button(action: onRetry) { DialogButtonLabel(title: "Erneut versuchen") }
                            .dialogButtonStyle()
                    }
                    if showsCloseButton {
                        Button(action: onClose) { DialogButtonLabel(title: "Schließen") }
                            .dialogButtonStyle()
                    }
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: StatePanelMetrics.readingWidth)
            .frame(maxWidth: .infinity)
            .padding(StatePanelMetrics.pageInset)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(DesignTokens.background(for: colorScheme).ignoresSafeArea())
    }
    #endif

    #if os(tvOS)
    private var tvBody: some View {
        VStack(spacing: Spacing.s24) {
            Image(systemName: "lock.fill")
                .font(.statePanelSymbol)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .accessibilityHidden(true)
            Text(title)
                .font(TextRole.pageTitle.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .accessibilityAddTraits(.isHeader)
            Text(text)
                .font(TextRole.body.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            VStack(spacing: Spacing.s16) {
                Button(action: onEnterPIN) { TVActionRowLabel(title: "PIN eingeben") }
                    .tvActionRowButtonStyle()
                if state == .blocked {
                    Button(action: onRetry) { TVActionRowLabel(title: "Erneut versuchen") }
                        .tvActionRowButtonStyle()
                }
                if showsCloseButton {
                    Button(action: onClose) { TVActionRowLabel(title: "Schließen") }
                        .tvActionRowButtonStyle()
                }
            }
            .frame(maxWidth: StatePanelMetrics.AppleTV.gateActionsMaxWidth)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, StatePanelMetrics.AppleTV.gateHorizontalInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .leinwandScreenBackground(colorScheme)
    }
    #endif
}

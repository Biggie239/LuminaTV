import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// Fehlerschirm, wenn die Datenbank beim Start nicht öffnet (B-871). Ersetzt den früheren
/// Entwicklertext: verständlicher Satz, „Erneut versuchen" als Hauptaktion und — erst nach einem
/// gescheiterten Wiederholen und nur bei belegter lokaler Schuld — „Zwischenspeicher neu aufbauen"
/// hinter einer Warnung. Die Ausführung gehört `AppBootstrapView`; diese View zeigt nur an.
struct StoreLoadFailureView: View {
    let state: StoreLoadRecoveryState
    /// Während Laden oder Neuaufbau läuft: Knöpfe gesperrt, Fortschritt sichtbar.
    let isBusy: Bool
    let onRetry: () -> Void
    let onRebuild: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isConfirmingRebuild = false
    #if os(tvOS)
    private enum FocusTarget: Hashable { case retry }
    @FocusState private var focusedButton: FocusTarget?
    #endif

    var body: some View {
        ZStack {
            DesignTokens.background(for: colorScheme).ignoresSafeArea()
            ScrollView {
                VStack(spacing: stackSpacing) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.statePanelSymbol)
                        .foregroundStyle(warningSymbolColor)
                        .accessibilityHidden(true)
                    Text("Deine Daten konnten nicht geladen werden")
                        .font(.statePanelTitle)
                        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                    explanation
                    actions
                }
                .padding(.horizontal, columnInset)
                .padding(.vertical, pageInset)
                .frame(maxWidth: columnWidth)
                .frame(maxWidth: .infinity)
                #if os(tvOS)
                .focusSection()
                .defaultFocus($focusedButton, .retry)
                #endif
            }
            .scrollBounceBehavior(.basedOnSize)
            // Mittig wie die übrigen Leerzustände; erst bei großer Schrift wird gescrollt.
            .defaultScrollAnchor(.center, for: .alignment)
        }
        #if os(tvOS)
        // Während der Arbeit sind die Knöpfe gesperrt und geben den Fokus ab — danach zurückholen.
        .onChange(of: isBusy) { _, busy in
            if !busy { focusedButton = .retry }
        }
        #endif
        .confirmationDialog(
            "Zwischenspeicher neu aufbauen?",
            isPresented: $isConfirmingRebuild,
            titleVisibility: .visible
        ) {
            Button("Neu aufbauen", role: .destructive, action: onRebuild)
        } message: {
            Text(rebuildWarning)
        }
    }

    // MARK: Teile

    private var explanation: some View {
        VStack(spacing: textSpacing) {
            Text("Die App konnte ihre Daten gerade nicht öffnen. Versuche es noch einmal.")
            if state.showsUpdateHint {
                Text("Hilft das nicht, aktualisiere die App oder starte das Gerät neu.")
            }
            if state.lastRebuildFailed {
                Text("Der Zwischenspeicher konnte nicht neu aufgebaut werden. Du kannst es noch einmal versuchen.")
                    .fontWeight(.semibold)
            }
            if state.offersRebuild {
                Text(
                    "Bleibt der Fehler, kannst du den Zwischenspeicher neu aufbauen. Deine Quellen, Favoriten und dein Fortschritt bleiben erhalten."
                )
            }
        }
        .font(.statePanelBody)
        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var actions: some View {
        VStack(spacing: actionSpacing) {
            if isBusy {
                ProgressView()
                    .controlSize(.large)
                    .tint(DesignTokens.primaryText(for: colorScheme))
                    .accessibilityLabel(Text("Lade Datencontainer…"))
            }
            // E8, N2/N7: alle Knöpfe neutral und gleich groß, untereinander (Fokusweg senkrecht, N10). Reihenfolge und
            // Vorfokus wie bisher.
            DialogButtonStack(stacked: true, spacing: actionSpacing) {
                Button(action: onRetry) {
                    DialogButtonLabel(title: "Erneut versuchen")
                }
                .dialogButtonStyle()
                .disabled(isBusy)
                #if os(tvOS)
                .focused($focusedButton, equals: .retry)
                #endif
                if state.offersRebuild {
                    Button(role: .destructive) {
                        isConfirmingRebuild = true
                    } label: {
                        DialogButtonLabel(title: "Zwischenspeicher neu aufbauen", role: .destructive)
                    }
                    .dialogButtonStyle()
                    .disabled(isBusy)
                }
            }
        }
        // `.contain` statt `.combine`: Die Knöpfe bleiben einzeln ansteuerbar.
        .accessibilityElement(children: .contain)
    }

    // MARK: Maße (B-898 R10a-6, Apple TV R10b-3)

    // Alle Zahlen stehen in `StatePanelMetrics` (iPhone/iPad) und `StatePanelMetrics.AppleTV` (Apple TV); die Weiche
    // `resolved(tv:touch:)` wählt je Plattform.

    private var stackSpacing: CGFloat {
        StatePanelMetrics.resolved(tv: StatePanelMetrics.AppleTV.stackSpacing, touch: StatePanelMetrics.stackSpacing)
    }

    private var textSpacing: CGFloat {
        StatePanelMetrics.resolved(tv: StatePanelMetrics.AppleTV.textSpacing, touch: StatePanelMetrics.actionSpacing)
    }

    private var actionSpacing: CGFloat {
        StatePanelMetrics.resolved(tv: StatePanelMetrics.AppleTV.actionSpacing, touch: StatePanelMetrics.actionSpacing)
    }

    /// Seitenrand der Spalte: Apple TV folgt dem Raster, iPhone und iPad 24.
    private var columnInset: CGFloat {
        StatePanelMetrics.resolved(tv: StatePanelMetrics.AppleTV.gridColumnInset, touch: StatePanelMetrics.pageInset)
    }

    /// Rand oben und unten: Apple TV nimmt den sicheren Rand des Rasters, iPhone und iPad 24.
    private var pageInset: CGFloat {
        StatePanelMetrics.resolved(tv: StatePanelMetrics.AppleTV.gridVerticalInset, touch: StatePanelMetrics.pageInset)
    }

    private var columnWidth: CGFloat {
        StatePanelMetrics.resolved(tv: StatePanelMetrics.AppleTV.columnWidth, touch: StatePanelMetrics.readingWidth)
    }

    /// Farbe des Warnzeichens: die Rolle Statusrot auf allen Plattformen.
    private var warningSymbolColor: Color {
        DesignTokens.statusRed(for: colorScheme)
    }

    /// Auf dem Apple TV gibt es keine Downloads — dort fehlt der Satz.
    private var rebuildWarning: LocalizedStringKey {
        #if os(tvOS)
        "Der Katalog wird neu geladen. Deine Quellen, Favoriten und dein Fortschritt bleiben erhalten."
        #else
        "Der Katalog wird neu geladen. Deine Downloads werden entfernt. Deine Quellen, Favoriten und dein Fortschritt bleiben erhalten."
        #endif
    }
}

#Preview("Nur Wiederholen") {
    StoreLoadFailureView(
        state: StoreLoadRecoveryState(
            initialFailure: StoreLoadFailure(blame: .notLocal, domain: .swiftData, code: 1)
        ),
        isBusy: false, onRetry: {}, onRebuild: {}
    )
}

#Preview("Mit Neuaufbau") {
    var state = StoreLoadRecoveryState(
        initialFailure: StoreLoadFailure(blame: .local, domain: .swiftData, code: 1)
    )
    state.recordFailedRetry(StoreLoadFailure(blame: .local, domain: .swiftData, code: 1))
    return StoreLoadFailureView(state: state, isBusy: false, onRetry: {}, onRebuild: {})
}

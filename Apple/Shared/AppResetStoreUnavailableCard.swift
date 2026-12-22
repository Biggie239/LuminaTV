import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// Karte „Die App-Daten lassen sich nicht öffnen" im Reset-Vollbild (B-886).
///
/// „Wiederholen" ist immer die Hauptaktion. „Trotzdem alles löschen" erscheint erst nach einem
/// gescheiterten Wiederholen und nur hinter einer Warnung, die sagt, was mit iCloud und der
/// Jugendschutz-PIN geschieht. Kein „Aufgeben": Bei kaputter Datenbank führte es auf einen
/// Fehlerschirm ohne Ausweg, und der Zettel — und mit ihm dieser Ausweg — wäre weg.
struct AppResetStoreUnavailableCard: View {
    let controller: AppResetController
    let lage: AppResetStoreUnavailable

    @Environment(\.colorScheme) private var colorScheme
    @State private var isConfirming = false
    #if os(tvOS)
    private enum FocusTarget: Hashable { case retry, wipe, cancel }
    @FocusState private var focusedButton: FocusTarget?
    #endif

    private var offer: AppResetStoreUnavailableOffer { AppResetStoreUnavailableOffer(lage) }

    var body: some View {
        ScrollView {
            VStack(spacing: stackSpacing) {
                if offer.isRemoteRun {
                    Text(AppResetRemoteText.failurePreamble)
                        .font(.statePanelBody)
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                        .multilineTextAlignment(.center)
                }
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.statePanelSymbol)
                    .foregroundStyle(warningSymbolColor)
                    .accessibilityHidden(true)
                Text(AppResetEmergencyText.title)
                    .font(.statePanelTitle)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                explanation
                actions
            }
            .padding(.vertical, columnInset)
            .frame(maxWidth: columnWidth)
            .frame(maxWidth: .infinity)
            #if os(tvOS)
            .focusSection()
            .defaultFocus($focusedButton, .retry)
            #endif
        }
        .scrollBounceBehavior(.basedOnSize)
        // Mittig wie die übrigen Fehlerkarten; erst bei großer Schrift wird gescrollt.
        .defaultScrollAnchor(.center, for: .alignment)
        .accessibilityElement(children: .contain)
        #if os(tvOS)
        // Wie `AppResetProgressScreen` (B-803-Gerätebefund): `.defaultFocus` greift beim Wechsel
        // zwischen zwei Karten nicht erneut. Nur setzen, solange noch kein Fokus gebunden ist.
        .task(id: lage) {
            var attempt = 0
            while focusedButton == nil, attempt < 15, !Task.isCancelled {
                focusedButton = .retry
                attempt += 1
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        #endif
        .confirmationDialog(
            AppResetEmergencyText.dialogTitle,
            isPresented: $isConfirming,
            titleVisibility: .visible
        ) {
            Button(AppResetEmergencyText.confirm, role: .destructive) {
                Task { await controller.confirmEmergencyWipe() }
            }
        } message: {
            warningText
        }
    }

    // MARK: Teile

    private var explanation: some View {
        VStack(spacing: textSpacing) {
            Text(situationText)
            if offer.offersEmergencyWipe {
                Text(AppResetEmergencyText.offer)
            }
            if lage.failedRetries >= 1 {
                Text(AppResetEmergencyText.restartHint)
                    .font(.statePanelNote)
            }
        }
        .font(.statePanelBody)
        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var situationText: LocalizedStringKey {
        switch lage.marker {
        case .running: AppResetEmergencyText.interrupted
        case .unreadable: AppResetEmergencyText.unreadable
        case .idle: AppResetEmergencyText.notStarted
        }
    }

    /// Der Dialog nimmt einen Text — die Sätze kommen einzeln übersetzt und verbunden.
    private var warningText: Text {
        Text(verbatim: AppResetEmergencyText.warningParagraph(for: offer))
    }

    private var actions: some View {
        // E8, N2/N7: alle Knöpfe neutral und gleich groß, untereinander (Fokusweg senkrecht, N10). Reihenfolge und
        // Vorfokus wie bisher.
        DialogButtonStack(stacked: true, spacing: actionSpacing) {
            Button { Task { await controller.retry() } } label: {
                DialogButtonLabel(title: "Wiederholen")
            }
            .dialogButtonStyle()
            #if os(tvOS)
            .focused($focusedButton, equals: .retry)
            #endif
            if offer.offersEmergencyWipe {
                Button(role: .destructive) { isConfirming = true } label: {
                    DialogButtonLabel(title: AppResetEmergencyText.button, role: .destructive)
                }
                .dialogButtonStyle()
                #if os(tvOS)
                .focused($focusedButton, equals: .wipe)
                #endif
            }
            if offer.allowsCancel {
                Button { controller.cancelStoreUnavailable() } label: {
                    DialogButtonLabel(title: AppResetEmergencyText.cancel)
                }
                .dialogButtonStyle()
                #if os(tvOS)
                .focused($focusedButton, equals: .cancel)
                #endif
            }
        }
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

    private var columnInset: CGFloat {
        StatePanelMetrics.resolved(tv: StatePanelMetrics.AppleTV.narrowColumnInset, touch: StatePanelMetrics.pageInset)
    }

    private var columnWidth: CGFloat {
        StatePanelMetrics.resolved(tv: StatePanelMetrics.AppleTV.columnWidth, touch: StatePanelMetrics.readingWidth)
    }

    /// Farbe des Warnzeichens: die Rolle Statusrot auf allen Plattformen.
    private var warningSymbolColor: Color {
        DesignTokens.statusRed(for: colorScheme)
    }
}

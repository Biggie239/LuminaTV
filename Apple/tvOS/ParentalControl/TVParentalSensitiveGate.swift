import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// **Das Tor eines sensiblen Bereichs auf Apple TV** (B-906 PR A, Plan 3.3; Gegenstück zu
/// `ParentalSensitiveGateView`; vorher das Wurzel-Tor der Einstellungen aus B-876 PR 5): Solange das
/// Tor des Bereichs (`ParentalControlModel.gate(for:)`) nicht offen ist, steht hier eine Sperrseite
/// statt des Inhalts.
///
/// Das Tor sitzt **am Bereich**: um das Quellen-Pane (auch den Leerzustand) und um die Ziele
/// `.addSource`, `.sourceDetail`, `.sourceEPG`, `.categorySelection` und `.resetConfirmation`.
/// Der Inhalt entsteht erst, wenn das Tor offen ist. Ein Router-Sprung („Quelle hinzufügen") wählt
/// den Bereich „Quellen" und wartet dort hinter dem Tor; verbraucht wird die Anfrage erst bei
/// offenem Tor (`TVSettingsSplitView`).
///
/// „PIN vergessen?" führt zu „Lokal löschen" (`onForgotPIN`) — der einzige Weg ohne PIN, nur für
/// dieses Gerät. Ist der Jugendschutz im Build nicht angeboten (`isOffered == false`), ist das Tor
/// immer offen und fügt nichts hinzu.
///
/// **Das Ziffernfeld öffnet sich von selbst** (Nachtrag 2026-11-18) — aber erst, wenn der Fokus aus der
/// Tableiste in die Sperrseite wandert. Auf Apple TV wird der Tab schon beim bloßen Überstreichen
/// gewählt; ein Öffnen dabei risse jeden, der nur vorbeiwischt, in die PIN-Eingabe. Die Regeln stehen
/// in `ParentalAutoPrompt`: nach einem Abbruch kehrt der Fokus auf „PIN eingeben" zurück, ohne dass das
/// Feld wieder aufgeht; neu scharf wird es erst nach einem Tab-Wechsel oder dem Hintergrund. „Sichtbar"
/// heißt: Tab **und** Seite sind vorn (`isFront`: Ein Tor unter einem gepushten Ziel fragt nicht).
struct TVParentalSensitiveGate<Content: View>: View {
    let area: ParentalSensitiveArea
    /// Das Tor liegt oben auf dem Stapel (kein weiteres Ziel darübergeschoben). Das Pane im Split-View
    /// gibt hier `navigationPath.isEmpty` an; ein Ziel-Tor ist selbst die oberste Seite.
    var isFront = true
    let onForgotPIN: () -> Void
    @ViewBuilder let content: Content

    @Environment(ParentalControlModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(ImportFlowController.self) private var importFlowController
    @Environment(SourceSwitchCoordinator.self) private var sourceSwitchCoordinator
    @Environment(PiPPlaybackHolder.self) private var pipHolder
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var sheetMode: ParentalPINMode?
    @State private var autoPrompt = ParentalAutoPrompt()
    @FocusState private var isUnlockButtonFocused: Bool

    private var isHostShown: Bool { router.selectedTab == .settings && isFront }

    private var shouldPrompt: Bool {
        autoPrompt.shouldPrompt(
            gate: model.gate(for: area),
            isHostShown: isHostShown,
            isEntered: isUnlockButtonFocused,
            sceneIsActive: scenePhase == .active,
            // Auch ein aus Bild-in-Bild zurückkehrender Player liegt als Vollbild darüber.
            isObstructed: sheetMode != nil || importFlowController.isPresented
                || sourceSwitchCoordinator.isPresented || pipHolder.restoreRequest != nil
        )
    }

    var body: some View {
        gateContent
            .onChange(of: isHostShown, initial: true) { _, shown in
                if shown { autoPrompt.hostBecameShown() } else { autoPrompt.hostBecameHidden() }
            }
            // Nur der Hintergrund schaltet scharf; `.inactive` (Bildschirmschoner, Kontrollzentrum) nicht.
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { autoPrompt.enteredBackground() }
            }
            .onChange(of: sheetMode) { _, _ in autoPrompt.promptChanged() }
            .task(id: shouldPrompt) {
                if shouldPrompt { sheetMode = .unlock }
            }
    }

    private var gateContent: some View {
        Group {
            switch model.gate(for: area) {
            case .open:
                content
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .leinwandScreenBackground(colorScheme)
                    .accessibilityLabel(Text(area.gateLoadingLabel))
            case .locked:
                lockedPage
            case .unavailable:
                unavailablePage
            }
        }
    }

    private var lockedPage: some View {
        gatePage(
            title: area.gateTitle,
            text: area.gateLockedText
        ) {
            Button { sheetMode = .unlock } label: { TVActionRowLabel(title: "PIN eingeben") }
                .tvActionRowButtonStyle()
                // Der Fokus auf diesem Knopf heißt „in den Einstellungen angekommen" (siehe Typkommentar).
                .focused($isUnlockButtonFocused)
        }
        .fullScreenCover(item: $sheetMode) { mode in
            TVParentalPINScreen(mode: mode, onForgotPIN: onForgotPIN) { _ in }
        }
    }

    private var unavailablePage: some View {
        gatePage(
            title: area.gateTitle,
            text: area.gateUnavailableText
        ) {
            VStack(spacing: Spacing.s16) {
                Button { Task { await model.load() } } label: { TVActionRowLabel(title: "Erneut versuchen") }
                    .tvActionRowButtonStyle()
                Button(action: onForgotPIN) { TVActionRowLabel(title: "PIN vergessen?") }
                    .tvActionRowButtonStyle()
            }
        }
    }

    private func gatePage<Actions: View>(
        title: LocalizedStringKey, text: LocalizedStringKey, @ViewBuilder actions: () -> Actions
    ) -> some View {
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
            actions()
                .frame(maxWidth: StatePanelMetrics.AppleTV.gateActionsMaxWidth)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, StatePanelMetrics.AppleTV.gateHorizontalInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .leinwandScreenBackground(colorScheme)
    }
}

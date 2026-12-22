import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// **Das Tor eines sensiblen Bereichs** (B-906 PR A, Plan 3.3; vorher das Wurzel-Tor der
/// Einstellungen aus B-876 PR 4): Solange das Tor des Bereichs (`ParentalControlModel.gate(for:)`)
/// nicht offen ist, steht hier eine Sperrseite statt des Inhalts.
///
/// Das Tor sitzt **am Bereich**, nicht an der Wurzel: um die Seite „Quellen", die Bestätigung von
/// „Lokal löschen" und das Anlege-Blatt der leeren Startseite. Der Inhalt entsteht erst, wenn das
/// Tor offen ist — keine Aufgabe, kein Router-Verbraucher und kein Inhalt läuft dahinter; eine
/// Router-Anfrage („Quelle hinzufügen") bleibt deshalb liegen, bis das Tor sich öffnet.
///
/// Bei ausgeschaltetem Schalter des Builds (`ParentalControlModel.isOffered == false`) ist das Tor
/// immer offen und fügt nichts hinzu.
///
/// **Die PIN-Eingabe öffnet sich von selbst** (Nachtrag 2026-11-18), sobald man den gesperrten Bereich
/// aufruft — aber nur über `ParentalAutoPrompt`: Der Bereich muss sichtbar sein (Tab „Mehr" vorn bzw.
/// das Blatt erschienen, Seite erschienen), die App im Vordergrund, kein Vollbild darüber. Das
/// verhindert den Fehler aus PR 6, als die Eingabe nach dem Hintergrund über fremden Tabs erschien.
/// Wer abbricht, bekommt sie erst beim nächsten Aufruf oder nach einem Hintergrund wieder.
struct ParentalSensitiveGateView<Content: View>: View {
    /// Wo das Tor steht: in den Einstellungen (Tab „Mehr" muss vorn sein) oder in einem Blatt,
    /// das selbst über den Tabs liegt.
    enum Host {
        case settingsTab
        case presentation
    }

    let area: ParentalSensitiveArea
    var host: Host = .settingsTab
    @ViewBuilder let content: Content

    @Environment(ParentalControlModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(ImportFlowController.self) private var importFlowController
    @Environment(SourceSwitchCoordinator.self) private var sourceSwitchCoordinator
    @Environment(PiPPlaybackHolder.self) private var pipHolder
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var sheetMode: ParentalPINMode?
    @State private var hasAppeared = false
    @State private var autoPrompt = ParentalAutoPrompt()

    /// Der Bereich steht vorn: Seite erschienen **und** (in den Einstellungen) ihr Tab gewählt.
    /// `onAppear` allein reicht nicht — die Seite bleibt im Tab „Mehr" erhalten, auch wenn ein
    /// anderer Tab vorn ist.
    private var isHostShown: Bool {
        switch host {
        case .settingsTab: hasAppeared && router.selectedTab == .more
        case .presentation: hasAppeared
        }
    }

    private var shouldPrompt: Bool {
        autoPrompt.shouldPrompt(
            gate: model.gate(for: area),
            isHostShown: isHostShown,
            isEntered: true,
            sceneIsActive: scenePhase == .active,
            // Auch ein aus Bild-in-Bild zurückkehrender Player liegt als Vollbild darüber.
            isObstructed: sheetMode != nil || importFlowController.isPresented
                || sourceSwitchCoordinator.isPresented || pipHolder.restoreRequest != nil
        )
    }

    var body: some View {
        gateContent
            // An der stabilen äußeren Ebene, nicht an der Sperrseite: Diese entsteht bei jedem
            // Wechsel des Torzustands neu.
            .onAppear { hasAppeared = true }
            .onDisappear { hasAppeared = false }
            .onChange(of: isHostShown, initial: true) { _, shown in
                if shown { autoPrompt.hostBecameShown() } else { autoPrompt.hostBecameHidden() }
            }
            // Nur der Hintergrund schaltet scharf; `.inactive` (Face-ID-Dialog, Kontrollzentrum) nicht.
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
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(DesignTokens.background(for: colorScheme))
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
            Button { sheetMode = .unlock } label: { DialogButtonLabel(title: "PIN eingeben") }
                .dialogButtonStyle()
        }
        // Das automatische Öffnen steuert `body` über `ParentalAutoPrompt` (nicht das Erscheinen dieser
        // Seite, siehe Typkommentar); dieser Knopf bleibt der Weg nach einem Abbruch.
        .sheet(item: $sheetMode) { mode in
            ParentalPINSheet(mode: mode) { _ in }
        }
    }

    private var unavailablePage: some View {
        gatePage(
            title: area.gateTitle,
            text: area.gateUnavailableText
        ) {
            VStack(spacing: StatePanelMetrics.actionSpacing) {
                Button { Task { await model.load() } } label: { DialogButtonLabel(title: "Erneut versuchen") }
                    .dialogButtonStyle()
                Button { sheetMode = .forgot } label: { DialogButtonLabel(title: "PIN vergessen?") }
                    .dialogButtonStyle()
            }
        }
        .sheet(item: $sheetMode) { mode in
            ParentalPINSheet(mode: mode) { _ in }
        }
    }

    private func gatePage<Actions: View>(
        title: LocalizedStringKey, text: LocalizedStringKey, @ViewBuilder actions: () -> Actions
    ) -> some View {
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
                actions()
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: StatePanelMetrics.readingWidth)
            .frame(maxWidth: .infinity)
            .padding(StatePanelMetrics.pageInset)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(DesignTokens.background(for: colorScheme))
        .navigationTitle("")
        .inlineNavigationTitle()
    }
}

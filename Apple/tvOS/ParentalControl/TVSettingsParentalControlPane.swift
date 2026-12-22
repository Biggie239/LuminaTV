import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// **Bereich „Jugendschutz" der tvOS-Einstellungen** (B-876 PR 5, Gegenstück zu
/// `SettingsParentalControlPage`): PIN einrichten, ändern, entfernen und die beiden Schalter
/// „Erkannte Erwachsenen-Kategorien sperren" und „Quellen und Zurücksetzen sperren".
///
/// - **Der Bereich verlangt immer die PIN**, auch bei offener Sitzung: `isVerified` gilt nur für
///   diesen Aufenthalt im Bereich (der `@State` stirbt mit dem Pane, sobald in der Rail ein anderer
///   Bereich gewählt wird) und nur, solange die Sitzung offen bleibt (der Hintergrund sperrt wieder).
/// - Ohne PIN gibt es nichts zu verlangen; der Bereich bietet das Einrichten an. Anders als auf
///   iPhone und iPad gibt es hier keinen Gerätecode als Voraussetzung (`TVDeviceOwnerAuthenticator`).
/// - Beim Entfernen der PIN bleibt die Sperrliste stehen.
/// - **Seit B-906 PR E** stehen hier nur PIN, die beiden Schalter und „Sperren verwalten“; die Verwaltung
///   (erkannte und gesperrte Kategorien, gesperrte Sender) liegt auf der Seite „Inhalt“.
/// - **Die PIN-Eingabe öffnet sich über `ParentalAutoPrompt`**, wie am Tor der sensiblen Bereiche — nicht mehr
///   bei jedem Erscheinen des Panes (Sperrprüfung O1: Sie ging wiederholt von selbst auf). Sie öffnet erst,
///   wenn der Fokus auf „PIN eingeben“ gelangt, und nach einem Abbruch nicht wieder, bis der Bereich neu
///   scharf wird (Tab-Wechsel, Hintergrund, Rückkehr in die Einstellungen).
struct TVSettingsParentalControlPane: View {
    /// Das Pane liegt oben auf dem Stapel (kein Ziel darübergeschoben); sonst fragt es nicht von selbst nach der PIN.
    var isFront = true
    /// Schiebt „Lokal löschen" für den Weg „PIN vergessen?" auf den Shell-Pfad.
    let onForgotPIN: () -> Void
    /// Schiebt die Seite „Inhalt“ auf („Sperren verwalten“).
    let onManageLocks: () -> Void

    @Environment(ParentalControlModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(ImportFlowController.self) private var importFlowController
    @Environment(SourceSwitchCoordinator.self) private var sourceSwitchCoordinator
    @Environment(PiPPlaybackHolder.self) private var pipHolder
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    @State private var isVerified = false
    @State private var sheetMode: ParentalPINMode?
    @State private var saveFailed = false
    @State private var autoPrompt = ParentalAutoPrompt()
    @FocusState private var isUnlockButtonFocused: Bool

    private var isOpen: Bool {
        model.session == .noPIN || (isVerified && model.session == .unlocked)
    }

    /// Verlangt das Pane gerade die PIN (Tor zu), und ist das Nachfragen überhaupt sinnvoll?
    private var promptGate: ParentalSettingsGate {
        model.isLoaded && model.session != .unavailable && !isOpen ? .locked : .open
    }

    private var shouldPrompt: Bool {
        autoPrompt.shouldPrompt(
            gate: promptGate,
            isHostShown: router.selectedTab == .settings && isFront,
            isEntered: isUnlockButtonFocused,
            sceneIsActive: scenePhase == .active,
            isObstructed: sheetMode != nil || importFlowController.isPresented
                || sourceSwitchCoordinator.isPresented || pipHolder.restoreRequest != nil
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s16) {
                Text("Jugendschutz")
                    .font(TextRole.small.font)
                    .tracking(TextRole.smallTracking)
                    .textCase(.uppercase)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .accessibilityAddTraits(.isHeader)
                if !model.isLoaded {
                    ProgressView().frame(maxWidth: .infinity)
                } else if model.session == .unavailable {
                    unavailableContent
                } else if !isOpen {
                    lockedContent
                } else {
                    openContent
                }
            }
            .padding(.horizontal, Spacing.s32)
            .padding(.bottom, Spacing.s24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .fullScreenCover(item: $sheetMode) { mode in
            TVParentalPINScreen(mode: mode, onForgotPIN: onForgotPIN) { completed in
                if completed { isVerified = true }
            }
        }
        // Mit PIN öffnet sich die Eingabe von selbst — aber nur über `ParentalAutoPrompt` (siehe Typkommentar).
        // Ohne sie bleibt der Bereich geschlossen, mit einem Knopf („PIN eingeben").
        .onChange(of: router.selectedTab == .settings && isFront, initial: true) { _, shown in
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
        .onChange(of: model.session) { _, session in
            if session != .unlocked { isVerified = false }
        }
    }

    // MARK: - Zustände ohne Zugang

    @ViewBuilder
    private var lockedContent: some View {
        action("PIN eingeben") { sheetMode = .unlock }
            // Der Fokus auf diesem Knopf heißt „im Bereich angekommen“ (siehe `ParentalAutoPrompt`).
            .focused($isUnlockButtonFocused)
        footnote("Gib deine Jugendschutz-PIN ein, um diesen Bereich zu öffnen. Das gilt auch, wenn die App schon entsperrt ist.")
    }

    @ViewBuilder
    private var unavailableContent: some View {
        action("Erneut versuchen") { Task { await model.load() } }
        action("PIN vergessen?", action: onForgotPIN)
        footnote("Der Schlüsselbund antwortet gerade nicht. Zur Sicherheit bleibt dieser Bereich gesperrt.")
    }

    // MARK: - Offen

    @ViewBuilder
    private var openContent: some View {
        if model.session == .noPIN {
            action("PIN einrichten…") { sheetMode = .setUp }
        } else {
            action("PIN ändern…") { sheetMode = .change }
            action("PIN entfernen…", symbol: "lock.slash") { sheetMode = .remove }
        }
        footnote("Die PIN und die Sperren gelten nur auf diesem Apple TV und müssen auf jedem Gerät eingerichtet werden.")
        if model.hasPIN {
            footnote("Wer die PIN vergisst, kann nur alles auf diesem Apple TV lokal löschen.")
        }

        switchRow(
            "Erkannte Erwachsenen-Kategorien sperren", isOn: model.displaysLocksRecognizedAdult
        ) { await model.setLocksRecognizedAdult($0) }
        switchRow("Quellen und Zurücksetzen sperren", isOn: model.displaysLocksSettings) { await model.setLocksSettings($0) }
        // B-906 (Nutzerentscheid E2): Der Schalter sperrt nur noch Quellen und das Zurücksetzen.
        footnote("Der Jugendschutz und die Sperren brauchen immer die PIN. Dieser Schalter sperrt zusätzlich Quellen und das Zurücksetzen der App.")
        if model.lockListHealth != .ok {
            footnote("Die Sperrliste lässt sich nicht lesen oder stammt von einer neueren Version der App. Zur Sicherheit bleibt alles gesperrt.")
        }
        if saveFailed {
            footnote("Die Einstellung konnte nicht gespeichert werden.")
        }
        if model.session == .noPIN {
            footnote("Richte zuerst eine PIN ein, damit Sperren greifen. Mit der PIN gehen beide Schalter automatisch an.")
        } else {
            footnote("Die Sperren greifen nur, solange eine PIN eingerichtet ist.")
        }
        action("Sperren verwalten") { onManageLocks() }
            .accessibilityHint(Text("Öffnet die Seite Inhalt"))
        footnote("Kategorien und Sender sperrst und entsperrst du auf der Seite „Inhalt“.")
    }

    // MARK: - Bausteine

    private func action(
        _ title: LocalizedStringKey, symbol: String? = nil, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            TVActionRowLabel(title: title, symbol: symbol, role: symbol == nil ? .neutral : .destructive)
        }
        .tvActionRowButtonStyle()
    }

    /// Häkchen-Karte wie `TVSettingsSearchPane.filterRow`: Der Zustand steht als Häkchen und als
    /// Ansage „Ein"/„Aus", nie nur als Farbe.
    private func switchRow(
        _ title: LocalizedStringKey, isOn: Bool, set: @escaping (Bool) async -> Bool
    ) -> some View {
        Button {
            Task { saveFailed = await !set(!isOn) }
        } label: {
            TVSelectionRowLabel(title: Text(title), isSelected: isOn)
        }
        .tvActionRowButtonStyle()
        .disabled(!model.canEditLockSwitches)
        .accessibilityValue(Text(isOn ? "Ein" : "Aus"))
        .accessibilityAddTraits(.isToggle)
    }

    private func footnote(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(TextRole.meta.font)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .padding(.horizontal, Spacing.s40)
            .accessibilityElement(children: .combine)
    }
}

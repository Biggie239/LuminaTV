import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// Bestätigungsseite „Lokal löschen" auf Apple TV (B-728/B-803) — Drill-in über
/// `TVSettingsRoute.resetConfirmation`. Stufe 2 ist ein `confirmationDialog`; „Abbrechen" wird
/// als ERSTE Aktion deklariert (Handoff-Muster aus `TVSettingsSourcesPane`s Lösch-Alert: tvOS
/// fokussiert die erstdeklarierte Aktion vor) — die destruktive Aktion darunter bekommt so nie
/// den Vorfokus.
///
/// **B-876 PR 5, „PIN vergessen?":** Mit `isForgottenPIN` ist dies der einzige Weg aus einer
/// vergessenen Jugendschutz-PIN auf Apple TV (Nutzerentscheid 2026-11-15). Er löscht ausschließlich
/// lokal (`AppResetScope.ownLocal`): kein iCloud-Schalter, keine Fernbereinigung. Die Seite erklärt
/// die Folgen und stellt „Abbrechen" vor.
struct TVResetConfirmationScreen: View {
    /// `true` = Weg „PIN vergessen?". Es gibt dann weder iCloud- noch Fernbereinigungs-Auswahl.
    var isForgottenPIN = false

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedAction: ForgottenPINAction?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(CloudKitSyncStatusStore.self) private var cloudKitSyncStatus
    @Environment(AppResetController.self) private var resetController
    @Environment(ImportFlowController.self) private var importFlowController
    @Environment(PiPPlaybackHolder.self) private var pipHolder
    @Environment(ParentalControlModel.self) private var parentalControl

    @State private var isShowingFinalConfirmation = false
    @State private var choice = AppResetSettingsChoice()

    private enum ForgottenPINAction: Hashable {
        case cancel
        case erase
    }

    private static let lastSyncFormat = Date.FormatStyle(date: .abbreviated, time: .shortened)
    /// Ränder aus dem Raster des Apple TV (80, oben und unten 60).
    private static let grid = GridMetrics(windowWidth: 0, isTV: true)
    // Formularbreite wie vor R10b-3: Bei der Fließtextbreite 860 brechen die Schalterbeschriftungen
    // („Synchronisierte Daten in iCloud ebenfalls löschen“) zentriert um.
    // raster-ausnahme: Formularbreite der Bestätigung, damit Schalterbeschriftungen einzeilig bleiben
    private static let formMaxWidth: CGFloat = 1100

    private var cloudDeletionAvailable: Bool {
        CloudKitSyncPreference.shared.activeSyncEnabled()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s24) {
                header
                TVResetInformationCard {
                    Text(AppResetScopeText.scope)
                        .font(TextRole.body.font)
                        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                }
                if isForgottenPIN {
                    TVResetInformationCard {
                        Text(AppResetScopeText.forgottenPINConsequences)
                            .font(TextRole.body.font)
                            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    }
                } else {
                    TVResetInformationCard {
                        VStack(alignment: .leading, spacing: Spacing.s16) {
                            Toggle(AppResetScopeText.cloudDeleteToggle, isOn: $choice.deletesCloudData)
                                .font(TextRole.body.font)
                                .accessibilityHint(Text(AppResetScopeText.cloudDeleteSubtitle))
                                .disabled(!cloudDeletionAvailable)
                            Text(AppResetScopeText.cloudDeleteSubtitle)
                                .font(TextRole.meta.font)
                                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                            if !cloudDeletionAvailable {
                                Text(AppResetScopeText.iCloudDisabledNotice)
                                    .font(TextRole.meta.font)
                                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                            }
                            if choice.deletesCloudData {
                                iCloudRow
                                Text(AppResetScopeText.offlineConditionalTVOS)
                                    .font(TextRole.meta.font)
                                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                                Text(AppResetScopeText.keychainCaveatTVOS)
                                    .font(TextRole.meta.font)
                                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                                Toggle(AppResetRemoteText.broadcastToggle, isOn: $choice.wipesOtherDevices)
                                    .font(TextRole.body.font)
                                    .accessibilityHint(Text(AppResetRemoteText.broadcastToggleSubtitle))
                                Text(AppResetRemoteText.broadcastToggleSubtitle)
                                    .font(TextRole.meta.font)
                                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                                Text(AppResetRemoteText.syncBoundary)
                                    .font(TextRole.meta.font)
                                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                            }
                        }
                    }
                }
                if isForgottenPIN {
                    forgottenPINActions
                } else {
                    confirmButton
                }
            }
            .frame(maxWidth: Self.formMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Self.grid.margin)
            .padding(.vertical, Self.grid.verticalMargin)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .leinwandScreenBackground(colorScheme)
        .confirmationDialog(
            choice.deletesCloudData ? "Auch aus iCloud löschen?" : "Lokale Daten löschen?",
            isPresented: $isShowingFinalConfirmation,
            titleVisibility: .visible
        ) {
            Button("Abbrechen", role: .cancel) {}
            Button(choice.deletesCloudData ? "Aus iCloud löschen" : "Lokal löschen", role: .destructive) { confirm() }
        } message: {
            Text(choice.deletesCloudData ? AppResetScopeText.cloudScope : AppResetScopeText.scope)
        }
    }

    private var header: some View {
        Text(isForgottenPIN ? "PIN vergessen" : "Lokal löschen")
            .font(TextRole.pageTitle.font)
            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var iCloudRow: some View {
        // B-729: Maßgeblich ist der WIRKSAME Modus, nicht der gewünschte. Was dieser Reset
        // exportiert, entscheidet der Container, der gerade läuft — steht der Schalter auf aus,
        // wirkt das aber erst nach dem nächsten Start. Der vorhandene Satz passt für beide
        // Ursachen: kein Konto und ausgeschalteter Abgleich heißen hier dasselbe.
        if cloudKitSyncStatus.accountStatus.allowsICloudSync, CloudKitSyncPreference.shared.activeSyncEnabled() {
            if let lastSync = cloudKitSyncStatus.visibleLastSuccessfulSyncAt {
                Text("Letzter iCloud-Abgleich: \(String(lastSync.formatted(Self.lastSyncFormat)))")
                    .font(TextRole.meta.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
        } else {
            Text(AppResetScopeText.iCloudDisabledNotice)
                .font(TextRole.meta.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        }
    }

    /// „Abbrechen" ist vorfokussiert und steht zuerst; die löschende Aktion bekommt nie den Vorfokus.
    private var forgottenPINActions: some View {
        VStack(spacing: Spacing.s16) {
            Button { dismiss() } label: { TVActionRowLabel(title: "Abbrechen") }
                .tvActionRowButtonStyle()
                .focused($focusedAction, equals: .cancel)
            Button { isShowingFinalConfirmation = true } label: {
                TVActionRowLabel(title: "Lokal löschen…", symbol: "trash", role: .destructive)
            }
            .tvActionRowButtonStyle()
            .focused($focusedAction, equals: .erase)
            .accessibilityHint(Text("Löscht Daten ausschließlich auf diesem Apple TV, auch die PIN."))
        }
        .defaultFocus($focusedAction, .cancel, priority: .userInitiated)
    }

    private var confirmButton: some View {
        Button {
            isShowingFinalConfirmation = true
        }
        label: {
            TVActionRowLabel(
                title: choice.deletesCloudData ? "iCloud-Daten löschen…" : "Lokal löschen…",
                symbol: "trash",
                role: .destructive
            )
        }
        .tvActionRowButtonStyle()
        .accessibilityHint(Text(
            choice.deletesCloudData
                ? "Löscht Daten auf diesem Gerät und zusätzlich in iCloud."
                : "Löscht Daten ausschließlich auf diesem Apple TV."
        ))
    }

    private func confirm() {
        let model = parentalControl
        let forgotten = isForgottenPIN
        Task {
            // B-906 PR A: Berechtigung im Auftrag, unmittelbar vor dem Start. „PIN vergessen?" ist der
            // eine offene Weg (nur lokal, an der Schreibstelle erzwungen); jeder andere braucht das
            // offene Tor „Zurücksetzen".
            let authorization: ParentalSensitiveAuthorization
            if forgotten {
                authorization = .forgottenPINLocalReset
            } else if let own = model.authorization(for: .appReset) {
                authorization = own
            } else {
                return
            }
            await resetController.startFromSettings(
                authorization: authorization,
                pipHolder: pipHolder,
                importFlowController: importFlowController,
                // „PIN vergessen?" löscht ausschließlich lokal, unabhängig vom Auswahlzustand.
                deleteCloudData: !isForgottenPIN && choice.deletesCloudData,
                broadcastWipesDeviceState: !isForgottenPIN && choice.wipesOtherDevices
            )
        }
    }
}

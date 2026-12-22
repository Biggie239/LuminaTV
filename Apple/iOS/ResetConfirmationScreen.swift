import SwiftUI
import IPTVDesignSystem
import IPTVSync
import IPTVDownloads

/// Bestätigungsseite „Lokal löschen" (B-728/B-803). Stufe 1 erklärt den Umfang in
/// Alltagssprache; Stufe 2 ist ein `confirmationDialog` mit destruktivem Knopf (Vorbild
/// `SourceManagementSection.swift`), Abbrechen als Default.
struct ResetConfirmationScreen: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(CloudKitSyncStatusStore.self) private var cloudKitSyncStatus
    @Environment(AppResetController.self) private var resetController
    @Environment(ImportFlowController.self) private var importFlowController
    @Environment(PiPPlaybackHolder.self) private var pipHolder
    @Environment(ParentalControlModel.self) private var parentalControl

    @State private var isShowingFinalConfirmation = false
    @State private var choice = AppResetSettingsChoice()
    /// Nur zur Anzeige — dieselbe fortlaufende Netzlage, die den Download-Scheduler steuert
    /// (kein zweiter `NWPathMonitor`, Plan 3.6).
    @State private var networkClass: DownloadNetworkClass?

    private static let lastSyncFormat = Date.FormatStyle(date: .abbreviated, time: .shortened)

    /// B-898 R10a-6: gemessene Fensterbreite; Rand und Titel rechnen nach ihr, nie nach der Size Class.
    @State private var windowWidth: CGFloat = 0

    private var effectiveWindowWidth: CGFloat {
        GridMetrics.resolvedWindowWidth(measured: windowWidth, isRegularSizeClass: horizontalSizeClass == .regular)
    }

    private var cloudDeletionAvailable: Bool {
        CloudKitSyncPreference.shared.activeSyncEnabled()
    }

    var body: some View {
        Form {
            // Titel als erste Zeile des Formulars (Bauart B), wie `SettingsPageScaffold`.
            LeinwandPageTitle(
                Text("Lokal löschen"),
                metrics: PageTitleMetrics(windowWidth: effectiveWindowWidth, kind: .pushed),
                appliesHorizontalMargin: false
            )
            .leinwandTitleRow()
            Section {
                Text(AppResetScopeText.scope)
                    .font(.body)
            }
            .leinwandListRowBackground(colorScheme)
            Section {
                Toggle(AppResetScopeText.cloudDeleteToggle, isOn: $choice.deletesCloudData)
                    .accessibilityHint(Text(AppResetScopeText.cloudDeleteSubtitle))
                    .disabled(!cloudDeletionAvailable)
                Text(AppResetScopeText.cloudDeleteSubtitle)
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                if !cloudDeletionAvailable {
                    Text(AppResetScopeText.iCloudDisabledNotice)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                }
                if choice.deletesCloudData {
                    iCloudRow
                    if networkClass == .offline {
                        Text(AppResetScopeText.offlineNoticeIOS)
                            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    }
                    Toggle(AppResetRemoteText.broadcastToggle, isOn: $choice.wipesOtherDevices)
                        .accessibilityHint(Text(AppResetRemoteText.broadcastToggleSubtitle))
                    Text(AppResetRemoteText.broadcastToggleSubtitle)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    Text(AppResetRemoteText.syncBoundary)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                }
            }
            .leinwandListRowBackground(colorScheme)
            Section {
                Button {
                    isShowingFinalConfirmation = true
                }
                label: {
                    HStack(spacing: Spacing.s12) {
                        Image(systemName: "trash")
                            .foregroundStyle(DesignTokens.statusRed(for: colorScheme))
                            .accessibilityHidden(true)
                        Text(choice.deletesCloudData ? "iCloud-Daten löschen…" : "Lokal löschen…")
                            .fontWeight(.semibold)
                            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                        Spacer(minLength: Spacing.s12)
                    }
                    .frame(maxWidth: .infinity, minHeight: StatePanelMetrics.minimumTargetHeight, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .leinwandFocusableButtonStyle()
                .accessibilityHint(Text(
                    choice.deletesCloudData
                        ? "Öffnet die letzte Bestätigung für die Löschung auf diesem Gerät und in iCloud."
                        : "Öffnet die letzte Bestätigung für die Löschung nur auf diesem Gerät."
                ))
            }
            .leinwandListRowBackground(colorScheme)
        }
        .leinwandScrollContentMargins(GridMetrics(windowWidth: effectiveWindowWidth).margin)
        .leinwandFormBackground(colorScheme)
        .settingsContentWidth()
        .background(DesignTokens.background(for: colorScheme))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .leinwandPageBar("Lokal löschen", showsTitle: true)
        .confirmationDialog(
            choice.deletesCloudData ? "Auch aus iCloud löschen?" : "Lokale Daten löschen?",
            isPresented: $isShowingFinalConfirmation,
            titleVisibility: .visible
        ) {
            Button(choice.deletesCloudData ? "Aus iCloud löschen" : "Lokal löschen", role: .destructive) { confirm() }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text(choice.deletesCloudData ? AppResetScopeText.cloudScope : AppResetScopeText.scope)
        }
        .task {
            for await update in await DownloadService.shared.networkClassUpdates() {
                networkClass = update
            }
        }
    }

    @ViewBuilder
    private var iCloudRow: some View {
        // B-729: Maßgeblich ist der WIRKSAME Modus, nicht der gewünschte. Was dieser Reset
        // exportiert, entscheidet der Container, der gerade läuft — steht der Schalter auf aus,
        // wirkt das aber erst nach dem nächsten Start. Der vorhandene Satz passt für beide
        // Ursachen: kein Konto und ausgeschalteter Abgleich heißen hier dasselbe.
        if cloudKitSyncStatus.accountStatus.allowsICloudSync, CloudKitSyncPreference.shared.activeSyncEnabled() {
            if let lastSync = cloudKitSyncStatus.visibleLastSuccessfulSyncAt {
                LabeledContent("Letzter iCloud-Abgleich", value: lastSync.formatted(Self.lastSyncFormat))
            }
        } else {
            Text(AppResetScopeText.iCloudDisabledNotice)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        }
    }

    private func confirm() {
        let model = parentalControl
        Task {
            // B-906 PR A: Die Berechtigung entsteht im Auftrag, unmittelbar vor dem Start (Bestätigung der
            // zweiten Stufe). Sperrte die Sitzung inzwischen, beginnt nichts; das Tor zeigt die Sperrseite.
            guard let authorization = model.authorization(for: .appReset) else { return }
            await resetController.startFromSettings(
                authorization: authorization,
                pipHolder: pipHolder,
                importFlowController: importFlowController,
                deleteCloudData: choice.deletesCloudData,
                broadcastWipesDeviceState: choice.wipesOtherDevices
            )
        }
    }
}

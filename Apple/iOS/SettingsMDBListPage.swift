import SwiftUI
import IPTVDesignSystem
import IPTVMetadata

/// **Die MDBList-Seite der Einstellungen** (B-909 PR 2, Plan 8.1): Schlüssel eingeben und prüfen, Zustand und
/// Kontingent zeigen, trennen. Die Zeilen kommen aus `MDBListSettingsPresentation`; diese Ansicht zeichnet
/// sie nur und ruft den einen `MDBListService` der App.
///
/// - Beim Öffnen: `reconcile()` (Schlüsselbund-Abgleich, kein Netz) und `refreshAccount()` (kostenloser
///   Kontoabruf). Danach liest die Seite den Zustand.
/// - Der Schlüssel liegt nur im Eingabefeld dieser Seite (`@State`, verdeckt) und wird nach Erfolg und beim
///   Verlassen verworfen. Er wird nie protokolliert.
struct SettingsMDBListPage: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.mdblistService) private var service
    @Environment(\.scenePhase) private var scenePhase

    @State private var status = MDBListConnectionStatus.notConnected
    @State private var keyInput = ""
    @State private var isConnecting = false
    @State private var isEnteringNewKey = false
    @State private var message: MDBListSettingsMessage?
    @State private var isConfirmingDisconnect = false
    /// Der laufende Verbindungsversuch. Beim Verlassen der Seite abgebrochen: Der Dienst übernimmt einen
    /// abgebrochenen Versuch nicht (`superseded`), ein verspäteter Erfolg verbindet also nicht nachträglich.
    @State private var connectTask: Task<Void, Never>?
    @FocusState private var isKeyFieldFocused: Bool

    private var presentation: MDBListSettingsPresentation {
        MDBListSettingsPresentation(status: status, isEnteringNewKey: isEnteringNewKey)
    }

    var body: some View {
        SettingsPageScaffold(title: "MDBList") {
            Section {
                ForEach(presentation.rows, id: \.self) { row in
                    rowView(row)
                }
                if let message {
                    messageRow(message)
                }
            }
            .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
        }
        .task { await open() }
        .onDisappear {
            connectTask?.cancel()
            connectTask = nil
            isConnecting = false
            keyInput = ""
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await refreshStatus() }
        }
    }

    // MARK: - Zeilen

    @ViewBuilder
    private func rowView(_ row: MDBListSettingsPresentation.Row) -> some View {
        switch row {
        case .explanation, .keyLink, .keyField, .connectButton:
            inputRow(row)
        case .account, .quota, .pause, .sharingHint, .rejectedNotice, .unavailableNotice:
            statusRow(row)
        case .enterNewKeyButton:
            Button {
                isEnteringNewKey = true
                isKeyFieldFocused = true
            } label: {
                SettingsActionRowLabel(title: "Neuen Schlüssel eingeben", leadingSymbol: "key")
            }
            .leinwandFocusableButtonStyle()
            .settingsActionRowInsets()
        case .disconnectButton:
            disconnectButton
        case .transferButton, .enterOnDeviceButton:
            EmptyView() // Nur Apple TV (`MDBListSettingsPresentation.Platform.tv`).
        }
    }

    /// Erklärung, Link, Eingabe und Verbinden.
    @ViewBuilder
    private func inputRow(_ row: MDBListSettingsPresentation.Row) -> some View {
        switch row {
        case .explanation:
            VStack(alignment: .leading, spacing: Spacing.s8) {
                Text(
                    """
                    Zeigt auf Detailseiten und auf der Bühne der Startseite zusätzliche Wertungen von IMDb, \
                    Rotten Tomatoes, Metacritic und Letterboxd. Dafür brauchst du ein eigenes, kostenloses MDBList-Konto.
                    """
                )
                Text(
                    """
                    LuminaTV schickt deinen Schlüssel und die TMDB-Nummer jedes geöffneten Titels und jedes \
                    Films, den die Bühne der Startseite zeigt oder als nächsten zeigt, direkt an MDBList. Der Schlüssel bleibt in \
                    deinem Schlüsselbund.
                    """
                )
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
            .accessibilityElement(children: .combine)
        case .keyLink:
            Link(destination: Self.keyPageURL) {
                SettingsActionRowLabel(title: "Schlüssel bei MDBList holen", trailingSymbol: "arrow.up.right")
            }
            .settingsActionRowInsets()
        case .keyField:
            SecureField("MDBList-Schlüssel", text: $keyInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($isKeyFieldFocused)
                .disabled(isConnecting)
                .onSubmit { startConnect() }
                .frame(minHeight: ControlMetrics.phone.minTarget.height)
        default:
            connectButton
        }
    }

    /// Zustand, Kontingent, Pause und Hinweise.
    @ViewBuilder
    private func statusRow(_ row: MDBListSettingsPresentation.Row) -> some View {
        switch row {
        case .account(let username):
            if let username, !username.isEmpty {
                Label("Verbunden als \(String(username))", systemImage: "checkmark.circle")
            } else {
                Label("Verbunden", systemImage: "checkmark.circle")
            }
        case .quota(let remaining, let limit):
            Text("Heute noch \(remaining.formatted()) von \(limit.formatted()) Abrufen")
        case .pause(let until, let isDailyLimit):
            Label {
                Self.rateLimitedText(until: until, isDailyLimit: isDailyLimit)
            } icon: {
                Image(systemName: "clock")
            }
            .font(.footnote)
            .accessibilityElement(children: .combine)
        case .sharingHint:
            Text("iPhone und iPad teilen den Schlüssel über iCloud. Das Apple TV wird getrennt verbunden.")
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        case .rejectedNotice:
            Label("MDBList nimmt den Schlüssel nicht mehr an.", systemImage: "exclamationmark.triangle")
                .accessibilityElement(children: .combine)
        default:
            Label("Der Schlüsselbund ist gerade nicht lesbar. Versuche es später erneut.", systemImage: "exclamationmark.triangle")
                .accessibilityElement(children: .combine)
        }
    }

    private var disconnectButton: some View {
        Button(role: .destructive) {
            isConfirmingDisconnect = true
        } label: {
            SettingsActionRowLabel(title: "MDBList trennen", leadingSymbol: "xmark.circle", isDestructive: true)
        }
        .leinwandFocusableButtonStyle()
        .settingsActionRowInsets()
        .confirmationDialog("MDBList trennen?", isPresented: $isConfirmingDisconnect, titleVisibility: .visible) {
            Button("Trennen", role: .destructive) { startDisconnect() }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text(
                """
                Dadurch werden auch deine anderen iPhones und iPads mit demselben iCloud-Konto getrennt. Ein \
                Apple TV bleibt verbunden und wird dort getrennt. Gespeicherte Wertungen auf diesem Gerät \
                werden gelöscht.
                """
            )
        }
    }

    private var connectButton: some View {
        Button {
            startConnect()
        } label: {
            if isConnecting {
                SettingsActionRowLabel(title: "Schlüssel wird geprüft…", isWorking: true)
            } else if message?.offersRetry == true {
                SettingsActionRowLabel(title: "Erneut versuchen", leadingSymbol: "arrow.clockwise")
            } else {
                SettingsActionRowLabel(title: "Verbinden", leadingSymbol: "link")
            }
        }
        .leinwandFocusableButtonStyle()
        .settingsActionRowInsets()
        .disabled(isConnecting || keyInput.isEmpty)
    }

    private func messageRow(_ message: MDBListSettingsMessage) -> some View {
        Label {
            Self.text(for: message)
        } icon: {
            Image(systemName: "exclamationmark.circle")
        }
        .font(.footnote)
        .accessibilityElement(children: .combine)
    }

    static func text(for message: MDBListSettingsMessage) -> Text {
        Text(verbatim: message.localizedText())
    }

    static func rateLimitedText(until: Date, isDailyLimit: Bool) -> Text {
        Text(verbatim: MDBListSettingsMessage.rateLimitedText(until: until, isDailyLimit: isDailyLimit))
    }

    // MARK: - Abläufe

    /// Feste Adresse der Schlüsselseite bei MDBList (keine Eingabe fließt hinein).
    private static let keyPageURL = URL(string: "https://mdblist.com/preferences/") ?? URL(filePath: "/")

    private func open() async {
        // Ohne Dienst (Testmodus ohne Vorschau-Dienst, nur DEBUG): MDBList ist nicht verfügbar.
        guard let service else {
            status = .unavailable
            return
        }
        await service.reconcile()
        await refreshStatus()
        // Kostenloser Kontoabruf — nur mit gespeichertem Schlüssel; frischt Name und Kontingent auf.
        await service.refreshAccount()
        await refreshStatus()
    }

    private func refreshStatus() async {
        guard let service else {
            status = .unavailable
            return
        }
        status = await service.status()
    }

    private func startConnect() {
        guard let service, !isConnecting, !keyInput.isEmpty else { return }
        let input = keyInput
        isConnecting = true
        message = nil
        connectTask?.cancel()
        connectTask = Task {
            let outcome = await service.connect(input)
            guard !Task.isCancelled else { return }
            isConnecting = false
            message = MDBListSettingsMessage(outcome)
            if case .connected = outcome {
                keyInput = ""
                isEnteringNewKey = false
            }
            await refreshStatus()
        }
    }

    private func startDisconnect() {
        guard let service else { return }
        message = nil
        Task {
            let outcome = await service.disconnect()
            message = MDBListSettingsMessage(outcome)
            if outcome == .disconnected {
                keyInput = ""
                isEnteringNewKey = false
            }
            await refreshStatus()
        }
    }
}

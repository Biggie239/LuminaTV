import SwiftUI
import IPTVDesignSystem
import IPTVMetadata

/// **Die Karte „MDBList“ im Bereich „Metadaten“ der Apple-TV-Einstellungen** (B-909 PR 4, Plan 8.2).
///
/// Die Zeilen kommen aus `MDBListSettingsPresentation` (Plattform `.tv`), dieselbe reine Funktion wie auf dem
/// iPhone; diese Ansicht zeichnet sie nur und ruft den einen `MDBListService` der App.
///
/// - **Nicht verbunden:** zwei Wege — „Vom iPhone übertragen“ (QR-Kopplung, eigener Vollbild-Bildschirm über
///   `startTransfer`) und „Am Gerät eingeben“ (Eingabefeld mit der Systemtastatur).
/// - **Verbunden:** Kontoname, Kontingentstand, „MDBList trennen“ (wirkt nur auf diesem Fernseher).
/// - **Gerätelokal:** Der Schlüssel liegt auf dem Apple TV im Schlüsselbund dieses Geräts und wird nie
///   synchronisiert (Regel 4, ADR 0014 Punkt 6); iPhone und iPad werden getrennt verbunden.
/// - Der Schlüssel liegt nur im Eingabefeld (`@State`) und wird nach Erfolg und beim Verlassen verworfen; er wird
///   nie protokolliert.
struct TVSettingsMDBListCard: View {
    /// Öffnet den QR-Bildschirm „Vom iPhone übertragen“ (Route der Einstellungs-Shell).
    let startTransfer: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.mdblistService) private var service
    @Environment(\.scenePhase) private var scenePhase
    /// Ein anderer Schlüssel (etwa nach der Kopplung) ändert den Zustand — die Karte folgt ihm.
    @AppStorage(MDBListKeyConfiguration.keyGenerationKey) private var keyGeneration = 0

    @State private var status = MDBListConnectionStatus.notConnected
    @State private var keyInput = ""
    @State private var isConnecting = false
    @State private var isEnteringKey = false
    @State private var message: MDBListSettingsMessage?
    @State private var isConfirmingDisconnect = false
    /// Der laufende Verbindungsversuch. Beim Verlassen abgebrochen: Der Dienst übernimmt einen abgebrochenen
    /// Versuch nicht (`superseded`), ein verspäteter Erfolg verbindet also nicht nachträglich.
    @State private var connectTask: Task<Void, Never>?
    /// **Eine Aktionskennung** für Verbinden, Trennen und Statuslesung: Jede neue Aktion
    /// und das Verlassen der Karte entwerten alle älteren; **jede Schreibstelle** (Felder, Meldung, Status, Fokus über
    /// den Status, Schließen der Eingabe) fragt direkt davor `gate.accepts`. Zusätzlich schließen sich Verbinden und
    /// Trennen aus: Solange eine läuft (`isBusy`), sind alle Knöpfe gesperrt, und stille Auffrischungen warten.
    @State private var gate = MDBListActionGate()
    @State private var isBusy = false
    @FocusState private var focus: FocusTarget?

    /// Die fokussierbaren Elemente der Karte — für die Fokusführung nach jedem Zustandswechsel.
    enum FocusTarget: Hashable {
        case transfer, enterOnDevice, keyField, connect, enterNewKey, disconnect
    }

    /// Auslöser der stillen Auffrischung: Szenenphase und Schlüsselzähler.
    private struct RefreshTrigger: Hashable {
        let phase: ScenePhase
        let keyGeneration: Int
    }

    private var presentation: MDBListSettingsPresentation {
        MDBListSettingsPresentation(status: status, isEnteringNewKey: isEnteringKey, platform: .tv)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s24) {
            Text("MDBList")
                .font(TextRole.rowTitle.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .accessibilityAddTraits(.isHeader)
            ForEach(presentation.rows, id: \.self) { row in
                rowView(row)
            }
            // Die Meldung zum Verbinden steht **über** dem Knopf, direkt unter dem Feld: Unter dem Knopf läge sie
            // am unteren Rand des Panes, wo der Fokus (auf dem Feld) sie nicht ins Bild scrollt.
            if let message, !presentation.rows.contains(.connectButton) {
                messageRow(message)
            }
        }
        .padding(.horizontal, Spacing.s40)
        .padding(.vertical, Spacing.s32)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            DesignTokens.elevatedBackground(for: colorScheme),
            in: RoundedRectangle(cornerRadius: Radius.tv.surface)
        )
        .task { await open() }
        // Ein anderer Schlüssel und die Rückkehr in den Vordergrund lesen den Zustand neu — als **strukturierte**,
        // an die Sichtbarkeit gebundene Aufgabe: Nach dem Verlassen wird sie abgebrochen und schreibt nichts.
        .task(id: RefreshTrigger(phase: scenePhase, keyGeneration: keyGeneration)) {
            guard scenePhase == .active else { return }
            await refreshStatus()
        }
        .onChange(of: status) { old, new in moveFocus(from: old, to: new) }
        .onDisappear {
            gate.invalidate()
            connectTask?.cancel()
            connectTask = nil
            // Ein bestätigtes Trennen wird bewusst **nicht** abgebrochen (siehe `startDisconnect`).
            isBusy = false
            isConnecting = false
            isEnteringKey = false
            keyInput = ""
        }
        .confirmationDialog("MDBList trennen?", isPresented: $isConfirmingDisconnect, titleVisibility: .visible) {
            Button("Trennen", role: .destructive) { startDisconnect() }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text(
                """
                Der Schlüssel und die gespeicherten Wertungen werden von diesem Apple TV gelöscht. iPhone und \
                iPad bleiben verbunden.
                """
            )
        }
    }

}

// Zeilen und Abläufe in einer Erweiterung (SwiftLint zählt `type_body_length` je Erweiterung).
extension TVSettingsMDBListCard {
    // MARK: - Zeilen

    @ViewBuilder
    private func rowView(_ row: MDBListSettingsPresentation.Row) -> some View {
        switch row {
        case .explanation:
            explanation
        case .keyLink:
            keyAddress
        case .keyField:
            keyField
        case .connectButton:
            VStack(alignment: .leading, spacing: Spacing.s16) {
                if let message { messageRow(message) }
                connectButton
            }
        case .transferButton:
            actionButton("Vom iPhone übertragen", target: .transfer, action: startTransfer)
        case .enterOnDeviceButton:
            actionButton("Am Gerät eingeben", target: .enterOnDevice) { beginEntering(.keyField) }
        case .enterNewKeyButton:
            actionButton("Neuen Schlüssel eingeben", target: .enterNewKey) { beginEntering(.keyField) }
        case .disconnectButton:
            actionButton("MDBList trennen", target: .disconnect) { isConfirmingDisconnect = true }
        case .account, .quota, .pause, .sharingHint, .rejectedNotice, .unavailableNotice:
            statusRow(row)
        }
    }

    private var explanation: some View {
        VStack(alignment: .leading, spacing: Spacing.s12) {
            Text(
                """
                Zeigt auf Detailseiten zusätzliche Wertungen von IMDb, Rotten Tomatoes, Metacritic und \
                Letterboxd. Dafür brauchst du ein eigenes, kostenloses MDBList-Konto.
                """
            )
            .font(TextRole.body.font)
            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            Text(
                """
                LuminaTV schickt deinen Schlüssel und die TMDB-Nummer jedes geöffneten Titels direkt an \
                MDBList. Der Schlüssel bleibt in deinem Schlüsselbund.
                """
            )
            .font(TextRole.meta.font)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        }
        .accessibilityElement(children: .combine)
    }

    /// Die Apple TV hat keinen Browser: Der Link wird zur Adresse als Text (wie bei der TMDB-Quelle).
    private var keyAddress: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text("Schlüssel bei MDBList holen")
                .font(TextRole.body.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            Text(verbatim: "mdblist.com/preferences")
                .font(TextRole.meta.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func statusRow(_ row: MDBListSettingsPresentation.Row) -> some View {
        switch row {
        case .account(let username):
            if let username, !username.isEmpty {
                statusLabel(Text("Verbunden als \(String(username))"), symbol: "checkmark.circle")
            } else {
                statusLabel(Text("Verbunden"), symbol: "checkmark.circle")
            }
        case .quota(let remaining, let limit):
            Text("Heute noch \(remaining.formatted()) von \(limit.formatted()) Abrufen")
                .font(TextRole.body.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
        case .pause(let until, let isDailyLimit):
            statusLabel(
                Text(verbatim: MDBListSettingsMessage.rateLimitedText(until: until, isDailyLimit: isDailyLimit)),
                symbol: "clock", role: .meta
            )
        case .sharingHint:
            Text("Dieses Apple TV ist eigenständig verbunden. Der Schlüssel bleibt nur auf diesem Gerät.")
                .font(TextRole.meta.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        case .rejectedNotice:
            statusLabel(
                Text("MDBList nimmt den Schlüssel nicht mehr an."), symbol: "exclamationmark.triangle", isError: true
            )
        default:
            statusLabel(
                Text("Der Schlüsselbund ist gerade nicht lesbar. Versuche es später erneut."),
                symbol: "exclamationmark.triangle", isError: true
            )
        }
    }

    /// Zustand nie nur über Farbe: Symbol und Text. Neutral in Text primär; nur ein Fehler färbt sein **Zeichen** in
    /// Statusrot (der Text bleibt neutral, Statusrot ist auf Flächen nur für Zeichen freigegeben).
    private func statusLabel(
        _ text: Text, symbol: String, role: TextRole = .body, isError: Bool = false
    ) -> some View {
        Label {
            text
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(isError ? DesignTokens.statusRed(for: colorScheme) : DesignTokens.primaryText(for: colorScheme))
        }
        .font(role.font)
        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
        .accessibilityElement(children: .combine)
    }

    private func messageRow(_ message: MDBListSettingsMessage) -> some View {
        // Nur echte Fehler tragen das rote Zeichen; Pause und laufendes Zurücksetzen bleiben neutral.
        let isError: Bool = switch message {
        case .resetInProgress, .rateLimited: false
        case .invalidInput, .invalidKey, .accountRejected, .unreachable, .storageFailed, .disconnectFailed: true
        }
        return statusLabel(
            Text(verbatim: message.localizedText()),
            symbol: isError ? "exclamationmark.circle" : "clock", role: .meta, isError: isError
        )
    }

    // MARK: - Eingabe

    private var keyField: some View {
        SecureField(
            "MDBList-Schlüssel", text: $keyInput,
            prompt: Text("MDBList-Schlüssel").foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        )
        .font(TextRole.body.font)
        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
        .tint(DesignTokens.accent(for: colorScheme))
        .autocorrectionDisabled()
        .focused($focus, equals: .keyField)
        .disabled(isBusy)
        .onSubmit { startConnect() }
        .padding(.horizontal, Spacing.s24)
        .padding(.vertical, Spacing.s16)
        .background(
            DesignTokens.background(for: colorScheme), in: RoundedRectangle(cornerRadius: Radius.tv.card)
        )
    }

    private var connectButton: some View {
        Button {
            startConnect()
        } label: {
            TVActionRowLabel(
                title: connectTitle, symbol: connectSymbol, placement: .card, isWorking: isConnecting
            )
        }
        .tvActionRowButtonStyle()
        .focused($focus, equals: .connect)
        .disabled(isBusy || keyInput.isEmpty)
    }

    private var connectTitle: LocalizedStringKey {
        if isConnecting { return "Schlüssel wird geprüft…" }
        return message?.offersRetry == true ? "Erneut versuchen" : "Verbinden"
    }

    private var connectSymbol: String {
        message?.offersRetry == true ? "arrow.clockwise" : "link"
    }

    private func actionButton(
        _ title: LocalizedStringKey, target: FocusTarget, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            TVActionRowLabel(title: title, placement: .card)
        }
        .tvActionRowButtonStyle()
        .focused($focus, equals: target)
        .disabled(isBusy)
    }

    // MARK: - Abläufe

    private func beginEntering(_ target: FocusTarget) {
        message = nil
        isEnteringKey = true
        focus = target
    }

    private func open() async {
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

    /// Stille Auffrischung. Sie ist selbst eine Aktion (entwertet ältere Lesungen), läuft aber **nicht**, solange
    /// Verbinden oder Trennen läuft: Diese lesen den Zustand an ihrem Ende selbst und dürften sonst von einer
    /// Auffrischung entwertet werden.
    private func refreshStatus() async {
        guard !isBusy, !Task.isCancelled else { return }
        await applyStatus(gate.begin())
    }

    /// Liest den Zustand und schreibt ihn nur, wenn die Aktion `id` noch die aktuelle ist und die Aufgabe nicht
    /// abgebrochen wurde — auch der Rücklauf, der auf den Dienst-Actor gewartet hat.
    private func applyStatus(_ id: Int) async {
        guard let service else {
            if gate.accepts(id) { status = .unavailable }
            return
        }
        let current = await service.status()
        guard gate.accepts(id), !Task.isCancelled else { return }
        status = current
    }

    private func startConnect() {
        guard let service, !isBusy, !keyInput.isEmpty else { return }
        let input = keyInput
        isBusy = true
        isConnecting = true
        message = nil
        let id = gate.begin()
        connectTask = Task {
            let outcome = await service.connect(input)
            guard !Task.isCancelled, gate.accepts(id) else { return }
            isConnecting = false
            isBusy = false
            message = MDBListSettingsMessage(outcome)
            if case .connected = outcome {
                keyInput = ""
                isEnteringKey = false
            }
            await applyStatus(id)
        }
    }

    /// **Festlegung: „MDBList trennen“ ist nach der Bestätigung eine dauerhafte Aktion.** Der Dienst
    /// führt sie zu Ende, auch wenn die Karte inzwischen verschwunden ist — der Nutzer hat sie bestätigt, und
    /// `MDBListService.disconnect()` ist bewusst nicht abbrechbar (iPhone und iPad nutzen es ebenso). Darum wird
    /// diese Aufgabe **nicht** gehalten und nicht beim Verlassen abgebrochen; **nur der UI-Rücklauf** wird verworfen,
    /// wenn seine Aktionskennung nicht mehr die aktuelle ist. Belegt durch `MDBListDurableDisconnectTests` (ein
    /// abgebrochener Aufrufer löscht den Schlüssel trotzdem) und `MDBListActionGate`-Tests (kein UI-Zustand).
    private func startDisconnect() {
        guard let service, !isBusy else { return }
        isBusy = true
        message = nil
        let id = gate.begin()
        Task {
            let outcome = await service.disconnect()
            guard gate.accepts(id) else { return }
            isBusy = false
            message = MDBListSettingsMessage(outcome)
            if outcome == .disconnected {
                keyInput = ""
                isEnteringKey = false
            }
            await applyStatus(id)
        }
    }

    /// Fokusführung: Nach jedem Zustandswechsel steht der Fokus auf dem passenden Knopf der neuen Zeilen,
    /// nie im Leeren. Verbunden → „MDBList trennen“ (der einzige Knopf); getrennt → „Vom iPhone übertragen“.
    private func moveFocus(from old: MDBListConnectionStatus, to new: MDBListConnectionStatus) {
        switch new {
        case .connected:
            if case .connected = old { return }
            focus = .disconnect
        case .notConnected:
            if old != .notConnected { focus = .transfer }
        case .rejected:
            focus = .enterNewKey
        case .unavailable:
            focus = nil
        }
    }
}

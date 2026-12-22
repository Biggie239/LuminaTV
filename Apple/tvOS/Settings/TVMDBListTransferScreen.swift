import SwiftUI
import IPTVDesignSystem
import IPTVMetadata
import IPTVPairing

/// **„Vom iPhone übertragen“ für den MDBList-Schlüssel** (B-909 PR 4, Plan 8.2) — Vollbild-Empfang einer
/// Schlüssel-Sitzung (QR-Fassung 3). Bettet `TVPairingEntryCard` im Modus `.mdblistKey` zentriert ein.
///
/// **Empfang an der Vertrauensgrenze:** Die entschlüsselte Nutzlast läuft durch `MDBListKeyTransfer.receive` —
/// Art, Länge und Zeichen werden geprüft, dann ruft `MDBListService.connect` den kostenlosen Kontoabruf und
/// speichert **erst danach** gerätelokal im Schlüsselbund. Die Nutzlast bleibt eine lokale Variable (M7-Regel
/// der Karte) und wird nie in `@State` gehalten. Schlägt etwas fehl, zeigt die Karte „Übertragung
/// fehlgeschlagen“-artig den Grund (dieselben Sätze wie die Einstellungen) und „Code neu anzeigen“.
///
/// Nach Erfolg schließt sich der Bildschirm nach einem kurzen „Übertragen“ von selbst — über den Abschluss der
/// Karten-Sitzung (`TVPairingEntryCard.onReceived`), der bei „Code neu anzeigen“ und Verlassen entfällt. Der Fokus
/// kehrt auf die Karte in „Metadaten“ zurück.
struct TVMDBListTransferScreen: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.mdblistService) private var service

    /// Reload-Token (wie `TVDraftReceiveScreen`): Ein Erhöhen mountet die Karte neu und erzeugt eine frische
    /// Sitzung mit neuem Schlüsselpaar, QR und Kurzcode.
    @State private var reloadToken = 0
    /// **Sitzungskennung**: „Code neu anzeigen“ entwertet die Sitzung **sofort und
    /// synchron** — nicht erst, wenn SwiftUI die alte Karte abgebaut und ihre Aufgabe abgebrochen hat. Die Karte
    /// bekommt die Kennung ihrer Sitzung mit; Übernahme und Schließen prüfen sie direkt davor.
    @State private var sessionGate = MDBListActionGate()
    /// **Laufender Kontoabruf samt Übernahme**: Die Sitzungskennung entwertet nur die
    /// Anzeige. Damit eine ersetzte oder abgebrochene Sitzung auch **nichts mehr speichert**, läuft der Abruf in
    /// einer eigenen Aufgabe, die „Code neu anzeigen“, „Abbrechen“ und das Verlassen **synchron** abbrechen.
    /// `MDBListService.connect` prüft den Abbruch im synchronen Schreibabschnitt; danach wird nichts übernommen.
    @State private var connectTask: Task<MDBListKeyTransfer.Result, Never>?
    /// Fokus-Anker: Ein per `NavigationStack` gepushtes Ziel ohne fokussierbaren Inhalt nähme der Menü-Taste
    /// den Rückweg und verließe LuminaTV zum Home-Bildschirm (B-569). „Abbrechen“ ist standardfokussiert.
    @FocusState private var isCancelFocused: Bool

    var body: some View {
        VStack(spacing: Spacing.s32) {
            Text("Vom iPhone übertragen")
                .font(TextRole.pageTitle.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .accessibilityAddTraits(.isHeader)

            // Die Kennung wird hier erfasst, bevor die Karte startet; die Closures tragen sie mit.
            let session = sessionGate.current
            TVPairingEntryCard(
                mode: .mdblistKey, showsInlineReload: false,
                onReceived: { finish(session: session) },
                onReceive: { try await handleReceived($0, session: session) }
            )
                .frame(maxWidth: 640) // raster-ausnahme: Breite der Karte wie `TVDraftReceiveScreen`
                .id(reloadToken)

            footer
        }
        .padding(Spacing.s48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .leinwandScreenBackground(colorScheme)
        .defaultFocus($isCancelFocused, true)
        .onDisappear { cancelConnect() }
    }

    private var footer: some View {
        DialogButtonStack {
            footerButton("Code neu anzeigen") {
                sessionGate.begin() // entwertet die laufende Sitzung sofort
                cancelConnect() // und verhindert, dass ihr Abruf noch speichert
                reloadToken += 1
            }
            footerButton("Abbrechen") {
                cancelConnect()
                dismiss()
            }
                .focused($isCancelFocused)
        }
        .focusSection()
        .padding(.top, Spacing.s8)
    }

    private func footerButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            DialogButtonLabel(title: title)
        }
        .dialogButtonStyle()
        .accessibilityLabel(Text(title))
    }

    /// Bricht einen laufenden Abruf ab; liegt die Übernahme schon hinter ihm, bleibt sie bestehen.
    private func cancelConnect() {
        connectTask?.cancel()
        connectTask = nil
    }

    /// Schließen nur für die noch aktuelle Sitzung.
    private func finish(session: Int) {
        guard sessionGate.accepts(session) else { return }
        dismiss()
    }

    /// `payload` ist eine lokale Parameter-Variable: prüfen, verbinden, fallen lassen. Wirft bei jedem
    /// Misserfolg, damit die Karte nur bei echtem Erfolg „Übertragen“ zeigt.
    private func handleReceived(_ payload: PairingDraftPayload, session: Int) async throws {
        // Beim Eintritt: Eine Sitzung, die inzwischen neu angezeigt wurde, übernimmt nichts mehr.
        guard sessionGate.accepts(session) else { throw CancellationError() }
        guard let service else {
            throw PairingApplyFailure(message: MDBListSettingsMessage.unreachable.localizedText())
        }
        let task = Task { await MDBListKeyTransfer.receive(payload) { await service.connect($0) } }
        connectTask = task
        let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if sessionGate.accepts(session) { connectTask = nil }
        // Auch nach dem Warten auf den Dienst: Ein Ergebnis für eine ersetzte Sitzung wird nicht gezeigt.
        guard sessionGate.accepts(session) else { throw CancellationError() }
        switch result {
        case .connected:
            // Der Abschluss („Übertragen“ kurz zeigen, dann zurück auf die Karte) gehört der Karten-Sitzung
            // (`onReceived`): Ein verspäteter Timer dieses Bildschirms könnte sonst eine neu angezeigte Sitzung
            // schließen.
            return
        case .refused(let message):
            throw PairingApplyFailure(message: message.localizedText())
        case .superseded:
            // Ein Trennen oder neues Verbinden kam dazwischen: nichts wurde übernommen. Die Sitzung ist
            // verbraucht, also nicht stumm weiter den toten QR zeigen, sondern „Code neu anzeigen“ anbieten.
            throw PairingApplyFailure(message: String(localized: "Zugangsdaten konnten nicht übernommen werden."))
        }
    }
}

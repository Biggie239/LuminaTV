import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// **Das Adressfeld mit Hinweisen und „Adresse prüfen“** (B-905 PR 6c, Plan §24.6): geteilt von „Quelle hinzufügen“ und
/// „Adresse ändern“. Die Adresse lebt nur im Entwurf (`EPGAddressDraft`) im Speicher der Seite; nie im Protokoll.
struct EPGAddressFieldsSection: View {
    let draft: EPGAddressDraft
    /// Während des Sicherns ist das Feld gesperrt (`EPGSourceFormLogic.fieldsAreLocked`).
    let isLocked: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Section {
            TextField(text: Binding(get: { draft.text }, set: { draft.edit($0) }), prompt: Text(verbatim: "https://…")) {
                Text(EPGSourcesText.addressFieldLabel)
            }
            .keyboardType(.URL)
            .textContentType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .disabled(isLocked)
            if EPGSourceFormLogic.isPlainHTTP(draft.text) {
                Label {
                    Text("Unverschlüsselte Verbindung. Zugangsdaten werden im Klartext übertragen.")
                } icon: {
                    Image(systemName: "lock.open")
                }
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
            Button { draft.startProbe() } label: {
                SettingsActionRowLabel(title: EPGSourcesText.checkAddress, leadingSymbol: "network")
            }
            .leinwandFocusableButtonStyle()
            .settingsActionRowInsets()
            .disabled(draft.probeState == .running || draft.text.trimmingCharacters(in: .whitespaces).isEmpty)
            probeRow
        } footer: {
            // Der freigegebene Satz (E10), wörtlich.
            Text(EPGSourcesText.addressDisclosure)
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
        .onChange(of: draft.probeState) { _, state in
            if case .done(let outcome) = state, let text = Self.probeString(outcome) {
                AccessibilityNotification.Announcement(text).post()
            }
        }
    }

    @ViewBuilder
    private var probeRow: some View {
        switch draft.probeState {
        case .idle:
            EmptyView()
        case .running:
            HStack(spacing: Spacing.s8) {
                ProgressView()
                Text(EPGSourcesText.probing)
            }
            .font(.footnote)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .accessibilityElement(children: .combine)
        case .done(let outcome):
            if let symbol = Self.symbol(outcome) {
                Label { Self.probeText(outcome) } icon: { Image(systemName: symbol) }
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
        }
    }

    /// Symbol und Text sagen das Ergebnis; Farbe trägt nichts allein.
    private static func symbol(_ outcome: EPGAddressProbeOutcome) -> String? {
        switch outcome {
        case .skipped: nil
        case .reachable: "checkmark.circle"
        case .unreachable: "exclamationmark.circle"
        case .invalidInput: "xmark.circle"
        case .insecureRedirect: "lock.open"
        }
    }

    private static func probeText(_ outcome: EPGAddressProbeOutcome) -> Text {
        switch outcome {
        case .skipped: Text(verbatim: "")
        case .reachable: Text(EPGSourcesText.probeReachable)
        case .unreachable: Text(EPGSourcesText.probeUnreachable)
        case .invalidInput: Text(EPGSourcesText.probeInvalid)
        case .insecureRedirect: Text(EPGSourcesText.probeInsecureRedirect)
        }
    }

    private static func probeString(_ outcome: EPGAddressProbeOutcome) -> String? {
        switch outcome {
        case .skipped: nil
        case .reachable: String(localized: "Die Adresse ist erreichbar.")
        case .unreachable: String(localized: "Die Adresse ist derzeit nicht erreichbar. Sichern ist trotzdem möglich.")
        case .invalidInput: String(localized: "Die Adresse ist ungültig.")
        case .insecureRedirect:
            String(localized: "Die Adresse leitet auf eine unverschlüsselte Verbindung um und wird nicht geladen.")
        }
    }
}

/// **„XMLTV-Adresse hinzufügen“** (B-905 PR 6c, Plan §24.6 F-01 bis F-10): ein Push, dessen Ziel am Scaffold der Liste hängt
/// (B-412). Name wahlweise (leer → lokalisierter Vorgabename, nie aus der Adresse), Adresse mit URL-Tastatur, „Adresse
/// prüfen“ und „Sichern“. Bei fünf aktiven Quellen ist „Sichern“ gesperrt, mit Hinweis.
///
/// **Der Schreibauftrag gehört dem Schreibmodell, nicht dieser Ansicht** (U4): Ein Zurück während des Sicherns bricht nichts ab
/// (G-4); das Formular schließt erst, wenn der Auftrag zurückgekehrt ist. „Sichern“ wartet nie auf die Probe (F-10).
struct EPGSourceAddScreen: View {
    let write: EPGSourceWriteModel
    /// Zahl der eigenen Quellen — der Vorgabename ist „Eigene Quelle n+1“.
    let ownCount: Int
    /// Zahl der aktiven Quellen — bei fünf ist „Sichern“ gesperrt.
    let activeCount: Int

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var draft = EPGAddressDraft()
    @State private var name = ""
    /// Die Kennung dieses sichtbaren Besuchs (neu bei jedem Erscheinen).
    @State private var session = EPGFormSession()

    var body: some View {
        let canSave = EPGSourceFormLogic.canSaveNew(address: draft.text, activeCount: activeCount, isBusy: write.isBusy)
        let isLocked = EPGSourceFormLogic.fieldsAreLocked(isBusy: write.isBusy)
        SettingsPageScaffold(title: EPGSourcesText.addSource) {
            Section {
                TextField(text: $name, prompt: Text(EPGSourcesText.defaultName(ownCount + 1))) { Text("Name") }
                    .disabled(isLocked)
            }
            .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
            EPGAddressFieldsSection(draft: draft, isLocked: isLocked)
            Section {
                Button {
                    save()
                } label: {
                    SettingsActionRowLabel(title: "Sichern", leadingSymbol: "checkmark.circle")
                }
                .leinwandFocusableButtonStyle()
                .settingsActionRowInsets()
                .disabled(!canSave)
                if activeCount >= EPGSourceFormLogic.maxActive {
                    Label { Text(EPGSourcesText.limitReached) } icon: { Image(systemName: "pause.circle") }
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                }
                EPGFormNoticeRow(write: write, session: session)
            }
            .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
        }
        .onAppear {
            let visit = EPGFormSession()
            session = visit
            write.formDidAppear(visit)
        }
        .onDisappear {
            write.formDidDisappear(session)
            // Die Probe endet (kein Befund), die Entwurfsadresse verlässt den Speicher (F-20). Ein laufendes Sichern hat
            // seine Adresse als Wert und läuft weiter.
            draft.clear()
        }
    }

    private func save() {
        guard EPGSourceFormLogic.canSaveNew(address: draft.text, activeCount: activeCount, isBusy: write.isBusy) else { return }
        let finalName = EPGSourceFormLogic.newSourceName(entered: name, position: ownCount + 1)
        let draft = draft
        let dismiss = dismiss
        write.create(name: finalName, address: draft.text, session: session) {
            draft.clear()
            dismiss()
        }
    }
}

/// Die Meldungszeile eines Formulars (V-5): Symbol und Text, nie nur Farbe; wird angesagt, sobald sie erscheint.
struct EPGFormNoticeRow: View {
    let write: EPGSourceWriteModel
    /// Der Besuch dieses Formulars: Es zeigt nur die Meldung seines eigenen Vorgangs.
    let session: EPGFormSession
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let notice = write.formNotice(for: session) {
            Label {
                notice.message.text.multilineTextAlignment(.leading)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(DesignTokens.statusRed(for: colorScheme))
            }
            .font(.footnote)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .accessibilityElement(children: .combine)
            .onAppear { AccessibilityNotification.Announcement(notice.message.string).post() }
        }
    }
}

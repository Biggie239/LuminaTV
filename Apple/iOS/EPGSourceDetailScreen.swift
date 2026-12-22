import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// **Die Details einer Zeile der Liste „TV-Programm“** (B-905 PR 6c, Plan §24.6): Name, Adresse (eigene Seite), Intervall,
/// „Jetzt synchronisieren“/„Abbrechen“ und „Quelle löschen…“. Eine Anbieter-Zeile zeigt nur Intervall und Abruf; eine
/// Altfeld-Zeile verhält sich wie eine eigene Quelle, **jede echte Änderung übernimmt** — ein bloßer Abruf nie (N-11).
///
/// **Eine Wahrheit (U1):** Die Zeile entsteht synchron aus denselben drei `@Query` ohne Bedingung wie die Liste; das Intervall
/// zeigt immer den gespeicherten Wert. **Entwurf (U5):** Nur der Name hat einen Entwurf; ein unberührtes Feld folgt dem Stand,
/// ein bearbeitetes behält die Eingabe. **Verschwindet die Quelle** (anderswo gelöscht), schließt das Formular, und die Liste
/// nennt es (F-13). Die gespeicherte Adresse wird nie angezeigt oder gelesen (N-5).
struct EPGSourceDetailScreen: View {
    let rowID: UUID
    let write: EPGSourceWriteModel

    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Query private var sources: [Source]
    @Query private var changes: [EPGSourceChange]
    @Query private var metas: [CachedSourceMeta]
    @State private var model = EPGSourcesModel()
    @State private var draft = EPGSourceDetailDraft()
    @State private var showsAddress = false
    @State private var confirmsDelete = false
    /// Dieses Formular hat das Löschen ausgelöst: Verschwindet die Quelle, ist es **keine** Löschung anderswo.
    @State private var deletedHere = false
    /// Die Kennung dieses **sichtbaren Besuchs**; jedes Erscheinen — auch der Rückweg von der Adressseite — bekommt eine neue.
    @State private var session = EPGFormSession()
    @State private var lastKind: EPGSourceRow.Kind?

    var body: some View {
        let state = EPGSourceListState.build(
            sources: sources, changes: changes, metas: metas, addresses: model.addresses
        )
        let row = (state.providerRows + state.ownRows).first { $0.id == rowID }
        let status = row.flatMap { row in
            EPGSourceRowStatus.resolve(row: row, run: row.target.flatMap { model.statuses[$0] })
        }
        SettingsPageScaffold(title: EPGSourcesText.details) {
            if let row {
                content(row: row, status: status)
            }
        }
        .navigationDestination(isPresented: $showsAddress) {
            if let row { EPGSourceAddressScreen(row: row, write: write) }
        }
        .confirmationDialog(
            EPGSourcesText.deleteConfirmation, isPresented: $confirmsDelete, titleVisibility: .visible
        ) {
            if let row {
                Button("Löschen", role: .destructive) { delete(row) }
            }
            Button("Abbrechen", role: .cancel) {}
        }
        .task {
            model.attach(container: modelContext.container)
            model.requestAddressRead()
            await model.observeStatus()
        }
        .onAppear {
            let visit = EPGFormSession()
            session = visit
            write.formDidAppear(visit)
        }
        .onDisappear {
            write.formDidDisappear(session)
            model.stop()
        }
        .onChange(of: state.rowIDs) { model.requestAddressRead() }
        .onChange(of: model.statuses) { model.requestAddressRead() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.requestAddressRead() }
        }
        .onChange(of: row?.kind, initial: true) { _, kind in
            if let kind { lastKind = kind }
        }
        // Verschwindet die Quelle, schließt das Formular (F-13); anderswo gelöscht → die Liste nennt es.
        .onChange(of: row == nil) { _, isGone in
            let closure = EPGSourceFormLogic.closure(isGone: isGone, hasSeenRow: lastKind != nil, deletedHere: deletedHere)
            guard closure != .stay else { return }
            if closure == .closeAndReport, let kind = lastKind { write.reportDeletedElsewhere(kind: kind) }
            dismiss()
        }
    }

    // MARK: - Inhalt

    @ViewBuilder
    private func content(row: EPGSourceRow, status: EPGSourceRowStatus?) -> some View {
        // Fehlt die Adresse einer Altfeld-Zeile auf diesem Gerät, sind nur Löschen und „Adresse eingeben“ möglich (A-5).
        let editable = row.kind != .legacy || row.address != .missing
        Section {
            EPGFormNoticeRow(write: write, session: session)
            if row.kind == .provider {
                row.titleText
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            } else {
                nameField(row: row, editable: editable)
            }
            if let status { EPGSourceStatusLine(status: status) }
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))

        if row.kind != .provider {
            Section {
                addressButton(row: row)
            } footer: {
                Text(EPGSourcesText.addressNotShown)
            }
            .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
        }

        Section {
            Picker(selection: intervalBinding(row)) {
                Text(EPGSourcesText.every6Hours).tag(6)
                Text(EPGSourcesText.every12Hours).tag(12)
                Text(EPGSourcesText.every24Hours).tag(24)
                Text(EPGSourcesText.every48Hours).tag(48)
                Text(EPGSourcesText.manualOnly).tag(0)
            } label: {
                Text(EPGSourcesText.intervalHeader)
            }
            .disabled(write.isBusy || !editable)
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))

        // Eine unwirksame Quelle hat kein Ziel: kein Abruf (F-17).
        if row.target != nil {
            Section { syncButton(row: row, status: status) }
                .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
        }

        if row.kind != .provider {
            Section {
                Button(role: .destructive) { confirmsDelete = true } label: {
                    SettingsActionRowLabel(title: EPGSourcesText.deleteSource, leadingSymbol: "trash", isDestructive: true)
                }
                .leinwandFocusableButtonStyle()
                .settingsActionRowInsets()
                .disabled(write.isBusy)
            }
            .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
        }
    }

    private func addressButton(row: EPGSourceRow) -> some View {
        Button { showsAddress = true } label: {
            SettingsActionRowLabel(
                title: row.address == .missing ? EPGSourcesText.enterAddress : EPGSourcesText.changeAddress,
                leadingSymbol: "link"
            )
        }
        .leinwandFocusableButtonStyle()
        .settingsActionRowInsets()
        .disabled(write.isBusy)
    }

    @ViewBuilder
    private func nameField(row: EPGSourceRow, editable: Bool) -> some View {
        let stored = row.kind == .legacy ? row.titleString : row.name
        let shown = EPGSourceFormLogic.shownName(edited: draft.editedName, stored: stored)
        TextField(
            text: Binding(get: { shown }, set: { draft.editName($0) }),
            prompt: Text(EPGSourcesText.defaultName(max(row.position, 1)))
        ) { Text("Name") }
            .disabled(!editable || EPGSourceFormLogic.fieldsAreLocked(isBusy: write.isBusy))
        if let toSave = EPGSourceFormLogic.nameToSave(edited: draft.editedName, stored: stored) {
            Button {
                let draft = draft
                write.rename(row: row, name: toSave, session: session) { draft.nameSaved(submitted: toSave) }
            } label: {
                SettingsActionRowLabel(title: "Sichern", leadingSymbol: "checkmark.circle")
            }
            .leinwandFocusableButtonStyle()
            .settingsActionRowInsets()
            .disabled(write.isBusy)
        }
    }

    /// Das Intervall zeigt immer den gespeicherten Wert (U1, F-15); ohne Zeile gilt die Vorgabe von 12 Stunden.
    private func intervalBinding(_ row: EPGSourceRow) -> Binding<Int> {
        Binding(
            get: { EPGSourceFormLogic.shownInterval(of: row) },
            set: { write.setInterval(row: row, hours: $0, session: session) }
        )
    }

    /// „Jetzt synchronisieren“ — oder „Abbrechen“, solange das Statusbrett „wartet“ oder „läuft“ meldet (U7).
    @ViewBuilder
    private func syncButton(row: EPGSourceRow, status: EPGSourceRowStatus?) -> some View {
        switch status?.phase {
        case .waiting, .running:
            Button { write.cancelSync(row: row) } label: {
                SettingsActionRowLabel(title: "Abbrechen", leadingSymbol: "xmark.circle")
            }
            .leinwandFocusableButtonStyle()
            .settingsActionRowInsets()
        default:
            Button { write.sync(row: row, session: session) } label: {
                SettingsActionRowLabel(title: EPGSourcesText.syncSingle, leadingSymbol: "arrow.clockwise")
            }
            .leinwandFocusableButtonStyle()
            .settingsActionRowInsets()
        }
    }

    private func delete(_ row: EPGSourceRow) {
        deletedHere = true
        let dismiss = dismiss
        // Ein abgewiesener oder gescheiterter Löschversuch nimmt die Vormerkung zurück (AR-8): Wird die Quelle später
        // anderswo gelöscht, nennt die Liste es wieder.
        write.delete(row: row, session: session, onSuccess: { dismiss() }, onFailure: { deletedHere = false })
    }
}

/// **„Adresse ändern“ / „Adresse eingeben“** (B-905 PR 6c, N-5): eine eigene Seite mit leerem Feld — die gespeicherte Adresse
/// wird nie gelesen oder angezeigt. Ein Wechsel startet sofort den Abruf der neuen Adresse (N-6, A-3).
struct EPGSourceAddressScreen: View {
    let row: EPGSourceRow
    let write: EPGSourceWriteModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var draft = EPGAddressDraft()
    @State private var session = EPGFormSession()

    var body: some View {
        SettingsPageScaffold(title: row.address == .missing ? EPGSourcesText.enterAddress : EPGSourcesText.changeAddress) {
            EPGAddressFieldsSection(draft: draft, isLocked: EPGSourceFormLogic.fieldsAreLocked(isBusy: write.isBusy))
            Section {
                Button { save() } label: {
                    SettingsActionRowLabel(title: "Sichern", leadingSymbol: "checkmark.circle")
                }
                .leinwandFocusableButtonStyle()
                .settingsActionRowInsets()
                .disabled(!EPGSourceFormLogic.canSaveAddress(address: draft.text, isBusy: write.isBusy))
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
            draft.clear()
        }
    }

    private func save() {
        guard EPGSourceFormLogic.canSaveAddress(address: draft.text, isBusy: write.isBusy) else { return }
        let draft = draft
        let dismiss = dismiss
        write.setAddress(row: row, address: draft.text, session: session) {
            draft.clear()
            dismiss()
        }
    }
}

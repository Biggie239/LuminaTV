import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// **Detailseite einer Zeile des Bereichs „TV-Programm“ auf Apple TV** (B-905 PR 7b, Plan §25.7/§25.8):
/// Statuskarte (nie Fokusziel, V-12), Schalter (V-05), Intervall mit fünf Häkchen-Zeilen (V-07),
/// „Jetzt synchronisieren“/„Abbrechen“ (V-06/V-07), „Nach oben/unten“ mit „Platz n von m“ (V-08)
/// und „Quelle löschen…“ mit vorfokussiertem „Abbrechen“ (V-09).
///
/// **Push an der Shell (B-412):** hängt an `TVSettingsSplitView` unter `.tvProgrammeDetail(UUID)`.
/// **Eine Wahrheit (U1/T6):** Schalter und Intervall folgen ausschließlich `@Query`, nie optimistisch.
/// Marker-Altfelder und Anbieter mit Marker-Altfeld bieten nur die erlaubten Aktionen samt Hinweis
/// „Am iPhone oder iPad ändern“ (V-06, P7-N3).
struct TVEPGSourceDetailScreen: View {
    let rowID: UUID
    let model: EPGSourcesModel
    let write: EPGSourceWriteModel
    /// Hängt Unterseiten (z. B. „Adresse eingeben/ändern“, PR 7c) an den Shell-Pfad an (B-412).
    let navigate: (TVSettingsRoute) -> Void
    /// Übergibt der Liste nach eigener oder fremder Löschung das gewünschte Fokusziel (V-09).
    let onFinishWithFocus: (EPGSourceTVRules.PendingFocus) -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(ParentalControlModel.self) private var parentalControl
    @Query private var sources: [Source]
    @Query private var changes: [EPGSourceChange]
    @Query private var metas: [CachedSourceMeta]

    @State private var confirmsDelete = false
    /// Dieses Formular hat das Löschen ausgelöst: Verschwindet die Quelle, ist es keine Fremdlöschung (F-13).
    @State private var deletedHere = false
    /// Vorgemerktes Fokusziel nach Löschung, reihenfolgeunabhängig vor dem einmaligen Schließen übergeben.
    @State private var pendingDeleteFocus: EPGSourceTVRules.PendingFocus?
    /// Höchstens ein `dismiss()` je Besuch.
    @State private var hasDismissed = false
    @State private var session = EPGFormSession()
    @State private var lastKind: EPGSourceRow.Kind?
    /// Bestätigte Position und Richtung des letzten Verschiebeversuchs (nie aus `pendingOrder`).
    @State private var reorderAttempt: ReorderAttempt?
    @FocusState private var reorderFocus: EPGSourceTVRules.ReorderFocusAction?

    private struct ReorderAttempt: Equatable {
        let action: EPGSourceTVRules.ReorderFocusAction
        let previousConfirmedPosition: Int
    }

    var body: some View {
        let state = EPGSourceListState.build(
            sources: sources, changes: changes, metas: metas, addresses: model.addresses
        )
        let ownRows = EPGSourceReorderPlan.applying(pending: write.pendingOrder, to: state.ownRows)
        let allRows = state.providerRows + ownRows
        let row = allRows.first { $0.id == rowID }
        let status = row.flatMap { row in
            EPGSourceRowStatus.resolve(row: row, run: row.target.flatMap { model.statuses[$0] })
        }
        let actions = row.map { EPGSourceTVRules.detailActions(for: $0, ownRows: ownRows) }
        // Bestätigte Aktionen/Position direkt aus `@Query` (`state.ownRows`), ohne `pendingOrder`.
        let confirmedActions = state.ownRows.first { $0.id == rowID }.map {
            EPGSourceTVRules.detailActions(for: $0, ownRows: state.ownRows)
        }

        Group {
            if let row, let actions {
                detailContent(
                    row: row, status: status, actions: actions,
                    confirmedPosition: confirmedActions?.position, ownRows: ownRows
                )
            } else {
                Color.clear
                    .leinwandScreenBackground(colorScheme)
            }
        }
        .alert(EPGSourcesText.deleteConfirmation, isPresented: $confirmsDelete) {
            // V-09: „Abbrechen“ zuerst deklariert → auf tvOS vorfokussiert; „Löschen“ darunter.
            Button("Abbrechen", role: .cancel) {}
            if let row {
                Button("Löschen", role: .destructive) {
                    delete(row, ownRows: state.ownRows, providerRows: state.providerRows)
                }
            }
        }
        .task {
            model.attach(container: modelContext.container)
            write.attach(container: modelContext.container, proceed: parentalControl.sourceWriteProceed)
            model.requestAddressRead()
        }
        .onAppear {
            let visit = EPGFormSession()
            session = visit
            write.formDidAppear(visit)
            model.requestAddressRead()
        }
        .onDisappear {
            write.formDidDisappear(session)
        }
        .onChange(of: state.rowIDs) { model.requestAddressRead() }
        .onChange(of: EPGSourceWriteModel.pendingOrderTrigger(of: state)) { write.rowsDidChange() }
        .onChange(of: model.statuses) { model.requestAddressRead() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.requestAddressRead() }
        }
        .onChange(of: row?.kind, initial: true) { _, kind in
            if let kind { lastKind = kind }
        }
        // V-10: Eindeutiger Abschluss für eigene und fremde Löschung, reihenfolgeunabhängig.
        .onChange(of: row == nil) { _, isGone in
            let closure = EPGSourceFormLogic.closure(
                isGone: isGone, hasSeenRow: lastKind != nil, deletedHere: deletedHere
            )
            guard closure != .stay else { return }
            if closure == .closeAndReport, let kind = lastKind {
                write.reportDeletedElsewhere(kind: kind)
                let fallback = state.ownRows.first?.id ?? state.providerRows.last?.id
                finishAfterDelete(
                    .afterDelete(deletedID: rowID, preferredNeighbourID: fallback, fallbackID: nil)
                )
            } else if let pending = pendingDeleteFocus {
                finishAfterDelete(pending)
            } else {
                dismissOnce()
            }
        }
        // VoiceOver-Ansage und Randfokus ausschließlich aus dem bestätigten `@Query`-Stand.
        .onChange(of: confirmedActions?.position) { _, newPos in
            applyConfirmedReorderIfReady(confirmedActions: confirmedActions, newPosition: newPos)
        }
        .onChange(of: write.isBusy) { _, busy in
            guard !busy else { return }
            if write.formNotice(for: session) != nil {
                // Abgewiesene oder gescheiterte Umsortierung: keine Platzansage, kein Fokuswechsel.
                reorderAttempt = nil
                return
            }
            applyConfirmedReorderIfReady(confirmedActions: confirmedActions, newPosition: confirmedActions?.position)
        }
        // Beginn und Ende eines Einzelabrufs auch im sichtbaren Detail ansagen (Fortschritt stumm).
        .onChange(of: status) { old, new in
            guard let row, let announcement = EPGSourceRowStatus.announcement(from: old, to: new) else { return }
            let text: String
            switch announcement {
            case .started: text = String(localized: "Wird aktualisiert …")
            case .ended: text = new?.phase.announcementText(updatedAt: EPGSourcesText.relative)
                ?? String(localized: "Noch nicht geladen")
            }
            AccessibilityNotification.Announcement("\(row.titleString), \(text)").post()
        }
        .onChange(of: write.notice) { _, notice in
            if let notice, notice.scope == .form(session) {
                AccessibilityNotification.Announcement(notice.message.string).post()
            }
        }
    }

    // MARK: - Inhalt

    private func detailContent(
        row: EPGSourceRow,
        status: EPGSourceRowStatus?,
        actions: EPGSourceTVRules.DetailActions,
        confirmedPosition: Int?,
        ownRows: [EPGSourceRow]
    ) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s20) {
                row.titleText
                    .font(TextRole.pageTitle.font)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, Spacing.s8)

                if let notice = write.formNotice(for: session) {
                    TVEPGNoticeCard(message: notice.message)
                }

                // V-12: Statuskarte ist nie ein Fokusziel.
                statusCard(row: row, status: status)

                if actions.showsChangeOnPhoneHint {
                    changeOnPhoneHintCard
                }

                if actions.canToggle {
                    toggleCard(row: row)
                }

                if actions.canEditAddress {
                    addressCard(row: row)
                        .padding(.top, Spacing.s12)
                }

                if actions.canTransferFromIPhone {
                    transferFromIPhoneCard(row: row)
                }

                if actions.canEditInterval {
                    sectionCaption(EPGSourcesText.intervalHeader)
                        .padding(.top, Spacing.s12)
                    intervalRows(for: row)
                }

                if actions.canSync {
                    syncCard(row: row, status: status)
                        .padding(.top, Spacing.s12)
                }

                if actions.showsReorder, let position = actions.position {
                    sectionCaption(EPGSourcesText.position(position, of: actions.totalOwnCount))
                        .padding(.top, Spacing.s12)
                    reorderCards(
                        row: row, actions: actions, confirmedPosition: confirmedPosition, ownRows: ownRows
                    )
                }

                if actions.canDelete {
                    deleteCard
                        .padding(.top, Spacing.s12)
                }
            }
            .padding(.horizontal, Spacing.s80)
            .padding(.vertical, Spacing.s48)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .leinwandScreenBackground(colorScheme)
    }
}

private extension TVEPGSourceDetailScreen {
    // MARK: - Karten

    private func statusCard(row: EPGSourceRow, status: EPGSourceRowStatus?) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s12) {
            if let note = row.note {
                note.text
                    .font(TextRole.meta.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
            if let status {
                TVEPGSourceStatusView(status: status)
            } else {
                Text(row.isOn ? "Ein" : "Aus")
                    .font(TextRole.lineTitle.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
        }
        .padding(.horizontal, Spacing.s32)
        .padding(.vertical, Spacing.s24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            DesignTokens.elevatedBackground(for: colorScheme),
            in: RoundedRectangle(cornerRadius: Radius.tv.surface)
        )
        .accessibilityElement(children: .combine)
    }

    private var changeOnPhoneHintCard: some View {
        HStack(spacing: Spacing.s16) {
            Image(systemName: "iphone")
                .font(TextRole.lineTitle.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .accessibilityHidden(true)
            Text(EPGSourcesText.changeOnPhone)
                .font(TextRole.body.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        }
        .padding(.horizontal, Spacing.s32)
        .padding(.vertical, Spacing.s24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            DesignTokens.elevatedBackground(for: colorScheme),
            in: RoundedRectangle(cornerRadius: Radius.tv.surface)
        )
        .accessibilityElement(children: .combine)
    }

    /// V-05: Schalter folgt immer `@Query` (nie optimistisch). Häkchen als Zustandssignal.
    private func toggleCard(row: EPGSourceRow) -> some View {
        Button {
            if row.kind == .provider {
                write.setProviderEnabled(row: row, enabled: !row.isOn, scope: .form(session))
            } else {
                write.setEnabled(row: row, enabled: !row.isOn, scope: .form(session))
            }
        } label: {
            TVSelectionRowLabel(title: Text(row.isOn ? "Ein" : "Aus"), isSelected: row.isOn)
                .opacity(write.isBusy ? DesignTokens.disabledCardOpacity : 1)
        }
        .tvActionRowButtonStyle()
        .disabled(write.isBusy)
        .accessibilityLabel(row.titleText)
        .accessibilityValue(Text(row.isOn ? "Ein" : "Aus"))
        .accessibilityAddTraits(.isToggle)
    }

    /// E-05 (PR 7c): Öffnet die eigene Adressseite mit stets leerem Feld (N-5).
    private func addressCard(row: EPGSourceRow) -> some View {
        let label = row.address == .missing ? EPGSourcesText.enterAddress : EPGSourcesText.changeAddress
        return VStack(alignment: .leading, spacing: Spacing.s8) {
            Button {
                navigate(.tvProgrammeAddress(row.id))
            } label: {
                TVActionRowLabel(title: label, symbol: "key")
            }
            .tvActionRowButtonStyle()
            .disabled(write.isBusy)

            Text(EPGSourcesText.addressNotShown)
                .font(TextRole.meta.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .padding(.horizontal, Spacing.s32)
        }
    }

    /// B-905 PR 8 (§6.3): Nur bei fehlender Adresse auf diesem Apple TV.
    private func transferFromIPhoneCard(row: EPGSourceRow) -> some View {
        Button { navigate(.tvProgrammeTransfer(row.id)) } label: {
            TVActionRowLabel(title: "Vom iPhone übertragen", symbol: "qrcode")
        }
        .tvActionRowButtonStyle()
        .disabled(write.isBusy)
    }

    private static let intervalOptions: [(hours: Int, label: LocalizedStringKey)] = [
        (6, EPGSourcesText.every6Hours),
        (12, EPGSourcesText.every12Hours),
        (24, EPGSourcesText.every24Hours),
        (48, EPGSourcesText.every48Hours),
        (0, EPGSourcesText.manualOnly)
    ]

    @ViewBuilder
    private func intervalRows(for row: EPGSourceRow) -> some View {
        let selected = EPGSourceFormLogic.shownInterval(of: row)
        ForEach(Self.intervalOptions, id: \.hours) { option in
            let isSelected = selected == option.hours
            Button {
                write.setInterval(row: row, hours: option.hours, session: session)
            } label: {
                TVSelectionRowLabel(title: Text(option.label), isSelected: isSelected)
                    .opacity(write.isBusy ? DesignTokens.disabledCardOpacity : 1)
            }
            .tvActionRowButtonStyle()
            .disabled(write.isBusy)
            .accessibilityLabel(Text(option.label))
            .accessibilityValue(isSelected ? Text("Ausgewählt") : Text(""))
        }
    }

    @ViewBuilder
    private func syncCard(row: EPGSourceRow, status: EPGSourceRowStatus?) -> some View {
        let isRunning: Bool = {
            switch status?.phase {
            case .waiting, .running: true
            default: false
            }
        }()
        Button {
            if isRunning {
                write.cancelSync(row: row)
            } else {
                write.sync(row: row, session: session)
            }
        } label: {
            TVActionRowLabel(
                title: isRunning ? LocalizedStringKey("Abbrechen") : EPGSourcesText.syncSingle,
                symbol: isRunning ? "xmark.circle" : "arrow.triangle.2.circlepath"
            )
        }
        .tvActionRowButtonStyle()
    }

    @ViewBuilder
    private func reorderCards(
        row: EPGSourceRow,
        actions: EPGSourceTVRules.DetailActions,
        confirmedPosition: Int?,
        ownRows: [EPGSourceRow]
    ) -> some View {
        let upDisabled = write.isBusy || !actions.canMoveUp
        let downDisabled = write.isBusy || !actions.canMoveDown

        Button {
            if let pos = confirmedPosition {
                reorderAttempt = ReorderAttempt(action: .moveUp, previousConfirmedPosition: pos)
            }
            write.moveUp(rows: ownRows, id: row.id, scope: .form(session))
        } label: {
            TVActionRowLabel(title: EPGSourcesText.moveUp, symbol: "arrow.up")
        }
        .tvActionRowButtonStyle()
        .disabled(upDisabled)
        .focused($reorderFocus, equals: .moveUp)

        Button {
            if let pos = confirmedPosition {
                reorderAttempt = ReorderAttempt(action: .moveDown, previousConfirmedPosition: pos)
            }
            write.moveDown(rows: ownRows, id: row.id, scope: .form(session))
        } label: {
            TVActionRowLabel(title: EPGSourcesText.moveDown, symbol: "arrow.down")
        }
        .tvActionRowButtonStyle()
        .disabled(downDisabled)
        .focused($reorderFocus, equals: .moveDown)
    }

    private var deleteCard: some View {
        Button(role: .destructive) {
            confirmsDelete = true
        } label: {
            TVActionRowLabel(title: EPGSourcesText.deleteSource, symbol: "trash", role: .destructive)
        }
        .tvActionRowButtonStyle()
        .disabled(write.isBusy)
    }

    private func sectionCaption(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(TextRole.small.font)
            .tracking(TextRole.smallTracking)
            .textCase(.uppercase)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: - Löschen und Umsortieren

    private func applyConfirmedReorderIfReady(
        confirmedActions: EPGSourceTVRules.DetailActions?,
        newPosition: Int?
    ) {
        guard !write.isBusy, let attempt = reorderAttempt, let confirmedActions else { return }
        let effect = EPGSourceTVRules.confirmedReorderEffect(
            attempted: attempt.action,
            previousConfirmedPosition: attempt.previousConfirmedPosition,
            currentConfirmedPosition: newPosition,
            canMoveUp: confirmedActions.canMoveUp,
            canMoveDown: confirmedActions.canMoveDown
        )
        guard let announced = effect.announcedPosition else { return }
        reorderAttempt = nil
        AccessibilityNotification.Announcement(
            EPGSourcesText.positionString(announced, of: confirmedActions.totalOwnCount)
        ).post()
        reorderFocus = effect.nextFocus
    }

    private func delete(_ row: EPGSourceRow, ownRows: [EPGSourceRow], providerRows: [EPGSourceRow]) {
        deletedHere = true
        let neighbour = EPGSourceTVRules.neighbourCardID(afterDeleting: row.id, in: ownRows.map(\.id))
        let fallback = providerRows.last?.id
        let pending = EPGSourceTVRules.PendingFocus.afterDelete(
            deletedID: row.id, preferredNeighbourID: neighbour, fallbackID: fallback
        )
        pendingDeleteFocus = pending
        // AR-8: Ein abgewiesener oder gescheiterter Löschversuch nimmt die Vormerkung zurück.
        write.delete(
            row: row,
            session: session,
            onSuccess: { finishAfterDelete(pending) },
            onFailure: {
                deletedHere = false
                pendingDeleteFocus = nil
            }
        )
    }

    private func finishAfterDelete(_ pending: EPGSourceTVRules.PendingFocus) {
        guard !hasDismissed else { return }
        onFinishWithFocus(pending)
        dismissOnce()
    }

    private func dismissOnce() {
        guard !hasDismissed else { return }
        hasDismissed = true
        dismiss()
    }
}

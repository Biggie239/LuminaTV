import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// **Bereich „TV-Programm“ im tvOS-Einstellungen-Split-View** (B-905 PR 7b, Plan §25.7/§25.8):
/// Abschnitte „Playlists“ und „Eigene Quellen“ als Karten, darunter die Aktionskarte „Alle jetzt
/// synchronisieren“ (P7-V2) und Fußnoten. Die Karte „XMLTV-Adresse hinzufügen“ kommt in PR 7c.
///
/// **Eine Wahrheit (U1/T6):** Alles Angezeigte entsteht synchron aus drei `@Query` ohne Bedingung,
/// dem zuletzt angenommenen Adress-Schnappschuss und dem Statusbrett (`EPGSourcesModel`, im Besitz
/// der Shell). Jede Handlung geht über `EPGSourceWriteModel`. Fokus folgt nur dem bestätigten
/// Stand aus `@Query` (T6).
/// Fokusziele im TV-Programm-Pane (direkt an den `Button`-Elementen gebunden).
typealias TVProgrammeFocusTarget = EPGSourceTVRules.FocusTarget

struct TVSettingsTVProgrammePane: View {
    let model: EPGSourcesModel
    let write: EPGSourceWriteModel
    /// Ob das Pane vorn liegt (`navigationPath.isEmpty`): auf tvOS feuern `onDisappear`/`onAppear`
    /// am NavigationStack-Root nicht zuverlässig synchron zum Push/Pop.
    var isFront: Bool = true
    /// Gewünschtes Fokusziel nach Rückkehr aus dem Detail (V-04), nach Neuanlage (AT-5) oder Löschen (V-09).
    /// Wird erst angewandt, wenn das Pane vorn liegt und `@Query` den Stand bestätigt (T6).
    @Binding var pendingFocus: EPGSourceTVRules.PendingFocus?
    @FocusState.Binding var focusedRailArea: SettingsArea?
    let isActiveVisit: () -> Bool
    let navigate: (TVSettingsRoute) -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(ParentalControlModel.self) private var parentalControl
    @Query private var sources: [Source]
    @Query private var changes: [EPGSourceChange]
    @Query private var metas: [CachedSourceMeta]
    @State private var isVisible = false
    @State private var isFrontState = true
    @State private var liveRowIDs: Set<UUID> = []
    @State private var focusTask: Task<Void, Never>?
    @State private var focusRetry: EPGSourceTVRules.FocusRetry?
    @FocusState private var focusedTarget: TVProgrammeFocusTarget?

    var body: some View {
        let state = EPGSourceListState.build(
            sources: sources, changes: changes, metas: metas, addresses: model.addresses
        )
        let ownRows = EPGSourceReorderPlan.applying(pending: write.pendingOrder, to: state.ownRows)
        let allRows = state.providerRows + ownRows
        let deletedEntryIDs = Set(
            changes.compactMap { $0.kindRaw == EPGChangeKind.delete.rawValue ? $0.entryID : nil }
        )
        let statuses = Dictionary(allRows.compactMap { row in
            EPGSourceRowStatus.resolve(row: row, run: row.target.flatMap { model.statuses[$0] }).map { (row.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
        let isSyncing = statuses.values.contains { status in
            switch status.phase {
            case .waiting, .running: true
            default: false
            }
        }

        ScrollViewReader { scrollProxy in
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.s20) {
                    sectionCaption(EPGSourcesText.playlistsHeader)
                    noticeCard(.playlists)
                    ForEach(state.providerRows) { row in
                        sourceCard(row, status: statuses[row.id])
                    }
                    footnote(EPGSourcesText.playlistsFooter)

                    sectionCaption(EPGSourcesText.ownSourcesHeader)
                        .padding(.top, Spacing.s12)
                    noticeCard(.ownSources)
                    if ownRows.isEmpty {
                        Text(EPGSourcesText.emptyOwnSources)
                            .font(TextRole.meta.font)
                            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                            .padding(.horizontal, Spacing.s32)
                            .padding(.vertical, Spacing.s12)
                    } else {
                        ForEach(ownRows) { row in
                            sourceCard(row, status: statuses[row.id])
                        }
                    }
                    footnote(EPGSourcesText.ownSourcesFooter)

                    // P7-V2: Aktionskarten unter den Listen, damit der erste Fokus nichts auslöst.
                    noticeCard(.actions)
                    syncAllCard(isSyncing: isSyncing)
                        .id(TVProgrammeFocusTarget.syncAll)
                        .padding(.top, Spacing.s12)
                    addSourceCard
                    footnote(EPGSourcesText.selectToOpenDetails)
                }
                .padding(.horizontal, Spacing.s32)
                .padding(.bottom, Spacing.s24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onAppear {
                isVisible = true
                isFrontState = isFront
                liveRowIDs = Set(allRows.map(\.id))
                applyPendingFocus(in: allRows, deletedEntryIDs: deletedEntryIDs, scrollProxy: scrollProxy)
            }
            .onDisappear {
                isVisible = false
                cancelFocusTask()
                write.stop()
            }
            .onChange(of: isFront, initial: true) { _, front in
                isFrontState = front
                if front {
                    applyPendingFocus(in: allRows, deletedEntryIDs: deletedEntryIDs, scrollProxy: scrollProxy)
                } else {
                    cancelFocusTask()
                }
            }
            .onChange(of: state.rowIDs, initial: true) { _, ids in
                liveRowIDs = Set(ids)
                model.requestAddressRead()
                applyPendingFocus(in: allRows, deletedEntryIDs: deletedEntryIDs, scrollProxy: scrollProxy)
            }
            .onChange(of: deletedEntryIDs) {
                if isFrontState { applyPendingFocus(in: allRows, deletedEntryIDs: deletedEntryIDs, scrollProxy: scrollProxy) }
            }
            .onChange(of: pendingFocus) {
                if isFrontState { applyPendingFocus(in: allRows, deletedEntryIDs: deletedEntryIDs, scrollProxy: scrollProxy) }
            }
            .onChange(of: focusedRailArea) { _, area in
                if area != nil, isActiveVisit() { discardFocusReturn() }
            }
            .onChange(of: focusedTarget) { old, current in
                guard isActiveVisit() else { return }
                if let retry = focusRetry {
                    if !retry.canContinue(after: .bindingChanged(current)) {
                        discardFocusReturn()
                    }
                } else if let pending = pendingFocus {
                    // Solange die Zeile fehlt, darf der Ursprung von der Pop-Animation zurückkommen.
                    // Eine andere Karte oder das Verlassen dieses Ursprungs beendet das Warten.
                    if current.map(pending.acceptsFocus) == false || (current == nil && old != nil) {
                        discardFocusReturn()
                    }
                }
            }
        }
        .task {
            model.attach(container: modelContext.container)
            write.attach(container: modelContext.container, proceed: parentalControl.sourceWriteProceed)
            model.requestAddressRead()
        }
        .onChange(of: EPGSourceWriteModel.pendingOrderTrigger(of: state)) {
            write.rowsDidChange()
        }
        .onChange(of: model.statuses) {
            model.requestAddressRead()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.requestAddressRead() }
        }
        // V-12: VoiceOver sagt nur Beginn und Ende eines Abrufs an, nie den Fortschritt; nur solange das Pane sichtbar ist.
        .onChange(of: statuses) { old, new in
            guard isVisible else { return }
            announce(from: old, to: new, rows: allRows)
        }
        .onChange(of: write.notice) { _, notice in
            guard isVisible, let notice else { return }
            AccessibilityNotification.Announcement(notice.message.string).post()
        }
    }
}

private extension TVSettingsTVProgrammePane {
    // MARK: - Aktionen und Fokus

    private func openDetail(for row: EPGSourceRow) {
        cancelFocusTask()
        pendingFocus = .returnTo(row.id)
        navigate(.tvProgrammeDetail(row.id))
    }

    private func cancelFocusTask() {
        focusTask?.cancel()
        focusTask = nil
        focusRetry = nil
    }

    private func discardFocusReturn() {
        pendingFocus = nil
        cancelFocusTask()
    }

    private func targetStillExists(_ target: TVProgrammeFocusTarget) -> Bool {
        switch target {
        case .row(let id): liveRowIDs.contains(id)
        case .syncAll, .addSource: true
        }
    }

    /// T6 / PR 7c: Fokus folgt erst dem bestätigten Stand aus `@Query`.
    /// Der optionale Nachsetz-Task ist an diese eine Rückkehr gebunden und bricht bei Zielbestätigung,
    /// Nutzerbewegung, neuem Auftrag, fehlender Zielkarte oder Verlassen sofort ab.
    private func applyPendingFocus(
        in rows: [EPGSourceRow], deletedEntryIDs: Set<UUID>, scrollProxy: ScrollViewProxy
    ) {
        guard isFrontState, isActiveVisit(), let pending = pendingFocus else { return }
        // Auch ein wartender Auftrag verfällt bei einem Wechsel in die Rail.
        guard focusedRailArea == nil else {
            discardFocusReturn()
            return
        }
        cancelFocusTask()
        let target: TVProgrammeFocusTarget
        switch EPGSourceTVRules.resolvePendingFocus(
            pending, currentRowIDs: rows.map(\.id), deletedEntryIDs: deletedEntryIDs
        ) {
        case .wait:
            return
        case .row(let id):
            target = .row(id)
        case .syncAll:
            target = .syncAll
        }
        let retry = EPGSourceTVRules.FocusRetry(origin: pending.origin, target: target)
        focusRetry = retry
        pendingFocus = nil
        scrollProxy.scrollTo(target, anchor: .center)
        focusedTarget = target
        scheduleFocusRetry(retry, scrollProxy: scrollProxy)
    }

    private func scheduleFocusRetry(_ retry: EPGSourceTVRules.FocusRetry, scrollProxy: ScrollViewProxy) {
        let target = retry.target
        // Der NavigationStack kann während der Pop-Animation den Ausgangsfokus wiederherstellen.
        focusTask = Task { @MainActor in
            defer {
                if focusRetry?.id == retry.id {
                    focusTask = nil
                    focusRetry = nil
                }
            }
            for delay in [400, 350] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard canApply(retry) else { return }
                guard focusedTarget != target else { continue }
                scrollProxy.scrollTo(target, anchor: .center)
                focusedTarget = nil
                await Task.yield()
                guard canApply(retry) else { return }
                guard focusedTarget != target else { return }
                focusedTarget = target
            }
        }
    }

    private func canApply(_ retry: EPGSourceTVRules.FocusRetry) -> Bool {
        !Task.isCancelled && pendingFocus == nil && targetStillExists(retry.target)
            && retry.canContinue(after: .bindingChanged(focusedTarget)) && retry.canApply(
            currentID: focusRetry?.id,
            isPaneActive: isVisible && isActiveVisit(),
            isRailFocused: focusedRailArea != nil
        )
    }

    private func confirmFocus(_ id: UUID) {
        guard isActiveVisit(), let retry = focusRetry,
              !retry.canContinue(after: .controlConfirmed(id)) else { return }
        cancelFocusTask()
    }

    private func confirmationID(for target: TVProgrammeFocusTarget) -> UUID? {
        guard let retry = focusRetry, retry.target == target else { return nil }
        return retry.id
    }

    private func sourceCard(_ row: EPGSourceRow, status: EPGSourceRowStatus?) -> some View {
        let target = TVProgrammeFocusTarget.row(row.id)
        return TVEPGSourceCard(
            row: row, status: status, focusedTarget: $focusedTarget,
            confirmationID: confirmationID(for: target), onConfirmFocus: confirmFocus,
            onSelect: { openDetail(for: row) }
        )
        .id(target)
    }

    private var activePlaylist: UUID? {
        ActiveSourceResolver.resolve(
            storedID: ActiveSourceStore.storedID(), among: sources.map { SourceSnapshot(copying: $0) }
        )
    }

    // MARK: - Bausteine

    private func sectionCaption(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(TextRole.small.font)
            .tracking(TextRole.smallTracking)
            .textCase(.uppercase)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .accessibilityAddTraits(.isHeader)
    }

    private func footnote(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(TextRole.meta.font)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .padding(.horizontal, Spacing.s32)
            .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func noticeCard(_ scope: EPGSourceWriteModel.Scope) -> some View {
        if let notice = write.notice, notice.scope == scope {
            TVEPGNoticeCard(message: notice.message)
        }
    }

    func syncAllCard(isSyncing: Bool) -> some View {
        Button {
            write.syncAll(activePlaylist: activePlaylist)
        } label: {
            TVActionRowLabel(title: EPGSourcesText.syncAll, symbol: "arrow.triangle.2.circlepath")
                .modifier(TVProgrammeFocusConfirmation(id: confirmationID(for: .syncAll), onConfirm: confirmFocus))
        }
        .tvActionRowButtonStyle()
        .disabled(isSyncing)
        .focused($focusedTarget, equals: .syncAll)
    }

    var addSourceCard: some View {
        Button {
            discardFocusReturn()
            navigate(.tvProgrammeAdd)
        } label: {
            TVActionRowLabel(title: EPGSourcesText.addSource, symbol: "plus.circle")
        }
        .tvActionRowButtonStyle()
        .focused($focusedTarget, equals: .addSource)
    }

    func announce(
        from old: [UUID: EPGSourceRowStatus], to new: [UUID: EPGSourceRowStatus], rows: [EPGSourceRow]
    ) {
        for row in rows {
            guard let announcement = EPGSourceRowStatus.announcement(from: old[row.id], to: new[row.id]) else { continue }
            let text: String
            switch announcement {
            case .started: text = String(localized: "Wird aktualisiert …")
            case .ended: text = new[row.id]?.phase.announcementText(updatedAt: EPGSourcesText.relative)
                ?? String(localized: "Noch nicht geladen")
            }
            AccessibilityNotification.Announcement("\(row.titleString), \(text)").post()
        }
    }
}

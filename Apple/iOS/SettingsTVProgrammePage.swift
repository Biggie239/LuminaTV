import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// **„TV-Programm“** (B-905 PR 6a/6b, Plan §24.4/§24.5): alle Programmquellen mit Status und den Handlungen der Liste.
/// Oben die Aktionszeile „Alle jetzt synchronisieren“, darunter die Playlists mit dem Programm ihres Anbieters und die
/// eigenen Quellen samt nicht übernommenen Marker-Altfeldern. Die Seite gibt es nur in einem Build, der die Quellen-Liste
/// anbietet (`SettingsPage.pages(in:epgSourcesOffered:)`), und hinter demselben Jugendschutz-Tor wie „Quellen“ (N-4).
///
/// **Eine Wahrheit (U1):** Alles Angezeigte entsteht synchron aus drei `@Query` ohne Bedingung (B-742), dem zuletzt
/// angenommenen Adress-Schnappschuss und dem zuletzt gelesenen Laufstatus (`EPGSourcesModel`). Es gibt keinen Schalterstand;
/// einzige Ausnahme ist die gezogene Reihenfolge bis zum bestätigten Ergebnis (`EPGSourceWriteModel.pendingOrder`).
/// **Schreiben (U4):** Jede Handlung geht über `EPGSourceWriteModel` und die Fassade `EPGSourceActions`; diese Seite
/// ändert nie eine Zeile und liest nie eine Adresse. Ziele hängen nie an Zeilen (B-412); die Seite hat keine.
struct SettingsTVProgrammePage: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(ParentalControlModel.self) private var parentalControl
    @Query private var sources: [Source]
    @Query private var changes: [EPGSourceChange]
    @Query private var metas: [CachedSourceMeta]
    @State private var model = EPGSourcesModel()
    @State private var write = EPGSourceWriteModel()
    /// Die Ziele der Unterseiten (B-412: am Scaffold, nie an einer Zeile): „Hinzufügen“ und die Details einer Zeile.
    @State private var isAddingSource = false
    @State private var detailRowID: UUID?

    var body: some View {
        let state = EPGSourceListState.build(
            sources: sources, changes: changes, metas: metas, addresses: model.addresses
        )
        let rows = state.providerRows + state.ownRows
        // Die gezogene Folge gilt nur für die eigenen Quellen und nur bis zum bestätigten Ergebnis.
        let ownRows = EPGSourceReorderPlan.applying(pending: write.pendingOrder, to: state.ownRows)
        let statuses = Dictionary(rows.compactMap { row in
            EPGSourceRowStatus.resolve(row: row, run: row.target.flatMap { model.statuses[$0] }).map { (row.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
        // „Läuft“ und „wartet“ kommen nur vom Statusbrett (U7), nie aus dem Rückgabewert eines Abrufs.
        let isSyncing = statuses.values.contains { status in
            switch status.phase {
            case .waiting, .running: true
            default: false
            }
        }
        SettingsPageScaffold(title: EPGSourcesText.pageTitle) {
            Section {
                Button {
                    write.syncAll(activePlaylist: activePlaylist)
                } label: {
                    SettingsActionRowLabel(title: EPGSourcesText.syncAll, leadingSymbol: "arrow.triangle.2.circlepath")
                }
                .leinwandFocusableButtonStyle()
                .settingsActionRowInsets()
                .disabled(isSyncing)
                Button {
                    isAddingSource = true
                } label: {
                    SettingsActionRowLabel(title: EPGSourcesText.addSource, leadingSymbol: "plus.circle")
                }
                .leinwandFocusableButtonStyle()
                .settingsActionRowInsets()
                noticeRow(.actions)
            }
            .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))

            Section {
                noticeRow(.playlists)
                ForEach(state.providerRows) { row in
                    EPGSourceRowView(
                        row: row, status: statuses[row.id], isDisabled: write.isBusy,
                        onToggle: { write.setProviderEnabled(row: row, enabled: $0) },
                        onOpen: { detailRowID = row.id }
                    )
                }
            } header: {
                Text(EPGSourcesText.playlistsHeader)
            } footer: {
                Text(EPGSourcesText.playlistsFooter)
            }
            .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))

            Section {
                noticeRow(.ownSources)
                if ownRows.isEmpty {
                    Text(EPGSourcesText.emptyOwnSources)
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                } else {
                    ForEach(ownRows) { row in
                        EPGSourceRowView(
                            row: row, status: statuses[row.id], isDisabled: write.isBusy,
                            onToggle: { write.setEnabled(row: row, enabled: $0) },
                            onMoveUp: !write.isBusy && EPGSourceReorderPlan.canMoveUp(rows: ownRows, id: row.id)
                                ? { write.moveUp(rows: ownRows, id: row.id) } : nil,
                            onMoveDown: !write.isBusy && EPGSourceReorderPlan.canMoveDown(rows: ownRows, id: row.id)
                                ? { write.moveDown(rows: ownRows, id: row.id) } : nil,
                            onOpen: { detailRowID = row.id }
                        )
                    }
                    .onMove { source, destination in write.drop(rows: ownRows, from: source, to: destination) }
                    .moveDisabled(write.isBusy)
                }
            } header: {
                Text(EPGSourcesText.ownSourcesHeader)
            } footer: {
                Text(EPGSourcesText.ownSourcesFooter)
            }
            .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
        }
        .navigationDestination(isPresented: $isAddingSource) {
            EPGSourceAddScreen(
                write: write, ownCount: state.ownRows.filter { $0.kind == .own }.count,
                activeCount: EPGSourceFormLogic.activeCount(state)
            )
        }
        .navigationDestination(item: $detailRowID) { id in
            EPGSourceDetailScreen(rowID: id, write: write)
        }
        .toolbar {
            // Nur mit etwas zum Umordnen; „Bearbeiten“ zeigt die Ziehgriffe (`.onMove`).
            if ownRows.count > 1 {
                ToolbarItem(placement: .primaryAction) { EditButton() }
                    .duoVisibilityPriority(.high)
            }
        }
        .task {
            model.attach(container: modelContext.container)
            write.attach(container: modelContext.container, proceed: parentalControl.sourceWriteProceed)
            model.requestAddressRead()
            await model.observeStatus()
        }
        .onDisappear {
            model.stop()
            write.stop()
        }
        // Auslöser der Adresslesung (U2): neue Zeilenkennungen, ein Statuswechsel, der Vordergrund.
        .onChange(of: state.rowIDs) { model.requestAddressRead() }
        // Das Ende der gezogenen Folge hängt an Kennung und Art der eigenen Zeilen: Eine Übernahme ändert nur die Art.
        .onChange(of: EPGSourceWriteModel.pendingOrderTrigger(of: state)) { write.rowsDidChange() }
        .onChange(of: model.statuses) { model.requestAddressRead() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.requestAddressRead() }
        }
        .refreshable { await model.refreshAddresses() }
        // VoiceOver (U-10): nur Beginn und Ende eines Abrufs, nie der Fortschritt.
        .onChange(of: statuses) { old, new in announce(from: old, to: new, rows: rows) }
        // Eine Meldung wird angesagt, sobald sie erscheint (V-5).
        .onChange(of: write.notice) { _, notice in
            if let notice { AccessibilityNotification.Announcement(notice.message.string).post() }
        }
    }

    /// Die aktive Playlist für „Alle jetzt“: gespeicherte Wahl, sonst die älteste (wie überall). Nur gelesen.
    private var activePlaylist: UUID? {
        ActiveSourceResolver.resolve(
            storedID: ActiveSourceStore.storedID(), among: sources.map { SourceSnapshot(copying: $0) }
        )
    }

    /// Die Meldungszeile im Abschnitt der Handlung (V-5): Symbol und Text, nie nur Farbe.
    @ViewBuilder
    private func noticeRow(_ scope: EPGSourceWriteModel.Scope) -> some View {
        if let notice = write.notice, notice.scope == scope {
            Label {
                notice.message.text.multilineTextAlignment(.leading)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(DesignTokens.statusRed(for: colorScheme))
            }
            .font(.footnote)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .accessibilityElement(children: .combine)
        }
    }

    private func announce(
        from old: [UUID: EPGSourceRowStatus], to new: [UUID: EPGSourceRowStatus], rows: [EPGSourceRow]
    ) {
        for row in rows {
            guard let announcement = EPGSourceRowStatus.announcement(from: old[row.id], to: new[row.id]) else { continue }
            let text: String
            switch announcement {
            case .started: text = String(localized: "Wird aktualisiert …")
            case .ended: text = new[row.id]?.phase.announcementText(updatedAt: EPGSourceRowView.relative)
                ?? String(localized: "Noch nicht geladen")
            }
            AccessibilityNotification.Announcement("\(row.titleString), \(text)").post()
        }
    }
}

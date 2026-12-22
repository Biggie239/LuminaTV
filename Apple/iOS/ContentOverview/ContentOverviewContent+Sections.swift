import SwiftUI
import IPTVDesignSystem
import IPTVModels
import IPTVSync

// Abschnitte der Seite „Inhalt“ (B-906 PR D): Sammelknöpfe, Sitzungszeile, gesperrte Sender, veraltete Sperren
// und die Zeilen. Der Rahmen und die Zustände ohne Liste stehen in `ContentOverviewPage.swift`.
extension ContentOverviewContent {
    // MARK: - Sammelknöpfe

    /// Zwei **gleich breite** Knöpfe gleichen Gewichts nebeneinander, ab den Bedienungshilfe-Größen
    /// untereinander und weiter gleich breit (Nutzerentscheid 2026-11-28). Beide im Sekundärstil der Leinwand.
    var bulkSection: some View {
        let isBusy = store.isRunningBulk || store.isWriting
        return Section {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: Spacing.s8) { bulkButtons(isBusy: isBusy) }
            } else {
                HStack(spacing: Spacing.s8) { bulkButtons(isBusy: isBusy) }
            }
        } footer: {
            footerNote
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
    }

    @ViewBuilder
    func bulkButtons(isBusy: Bool) -> some View {
        ForEach([ContentOverviewBulkIntent.showAll, .hideAll]) { intent in
            let enabled = intent.isEnabled(
                totalCount: store.totalCount(for: target), hiddenCount: store.hiddenCount(for: target),
                allowsWriting: store.allowsWriting(for: target), isBusy: isBusy
            )
            Button {
                // Die Rückfrage hält genau die Kategorien fest, die sie nennt (Schlüsselsatz der sichtbaren Zeilen).
                Task {
                    // Auch hier gegen den jetzigen Sperrstand: Kam das Ergebnis nach einem Wechsel an, kein Dialog.
                    if let confirmation = await store.bulkConfirmation(hides: intent.hides, expecting: liveTarget),
                       confirmation.readEpoch == parentalControl.lockEpoch {
                        pendingBulk = BulkRequest(intent: intent, confirmation: confirmation)
                    }
                }
            } label: {
                Text(intent.buttonTitle)
            }
            .buttonStyle(ContentOverviewBulkButtonStyle())
            .disabled(!enabled)
            // Abgeschaltet: abgeblendet (Token der deaktivierten Karten, lesbar und erkennbar) und für VoiceOver
            // „nicht verfügbar“ — den Zustand trägt `.disabled`, nicht die Farbe.
            .opacity(enabled ? 1 : DesignTokens.disabledCardOpacity)
        }
    }

    /// Ein Satz zu den Wegen der Daten; vor der PIN zusätzlich der Hinweis, dass Sperren eine PIN brauchen.
    @ViewBuilder
    var footerNote: some View {
        VStack(alignment: .leading, spacing: Spacing.s8) {
            ForEach(ContentOverviewNote.notes(access: access, isProvisional: store.isProvisional(for: target)), id: \.self) { note in
                Text(note.text)
            }
        }
        .font(.footnote)
    }

    var bulkTitle: String {
        pendingBulk.map { $0.intent.confirmationTitle(count: $0.confirmation.count) } ?? ""
    }

    /// Die Rückfrage gilt nur für Quelle und Bereich, in denen sie gestellt wurde, und nur, solange geschrieben
    /// werden darf. Sonst (Wechsel, Wieder-Sperren, Import) verschwindet sie im selben Durchlauf. Was geschrieben
    /// wird, begrenzt ohnehin der Schlüsselsatz der Bestätigung.
    var bulkPresented: Binding<Bool> {
        Binding(
            get: {
                pendingBulk?.isValid(
                    sourceID: sourceID, kind: kind, allowsWriting: store.allowsWriting(for: target), lockEpoch: parentalControl.lockEpoch
                ) ?? false
            },
            set: { if !$0 { pendingBulk = nil } }
        )
    }

    var failurePresented: Binding<Bool> {
        Binding(get: { store.actionFailure != nil }, set: { if !$0 { store.dismissActionFailure() } })
    }

    // MARK: - Sitzungszeile

    /// Mit PIN und gesperrter Sitzung steht **immer** „Sperren anzeigen und bearbeiten“ da, unabhängig davon, ob
    /// etwas gesperrt ist; nach der PIN steht an derselben Stelle „Wieder sperren“.
    @ViewBuilder
    func sessionRowSection(access: ContentOverviewAccess) -> some View {
        if access.showsSessionRow {
            Section {
                if access.isSessionOpen {
                    Button { parentalControl.relock() } label: {
                        Label("Wieder sperren", systemImage: "lock.fill")
                            .frame(maxWidth: .infinity, minHeight: ControlMetrics.phone.minTarget.height, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .leinwandFocusableButtonStyle()
                    .accessibilityHint(Text("Verbirgt gesperrte Inhalte wieder"))
                } else {
                    Button { pinMode = .unlock } label: {
                        Label("Sperren anzeigen und bearbeiten", systemImage: "lock.fill")
                            .frame(maxWidth: .infinity, minHeight: ControlMetrics.phone.minTarget.height, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .leinwandFocusableButtonStyle()
                    .accessibilityHint(Text("Fragt nach der PIN"))
                }
            }
            .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
        }
    }

    // MARK: - Gesperrte Sender

    /// Nur in offener Sitzung und nur im Bereich LiveTV; auch mit null Einträgen.
    var lockedChannelsSection: some View {
        let count = parentalControl.lockList.lockedChannels.filter { $0.sourceID == sourceID }.count
        return Section {
            Button { showsLockedChannels = true } label: {
                HStack(spacing: Spacing.s12) {
                    Text("Gesperrte Sender")
                        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: Spacing.s8)
                    Text(CountedText.stations(count))
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: ControlMetrics.phone.minTarget.height)
                .contentShape(.rect)
            }
            .leinwandFocusableButtonStyle()
            .accessibilityElement(children: .combine)
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
    }

    // MARK: - Veraltete Sperren

    @ViewBuilder
    var staleNoticeSection: some View {
        let stale = store.staleLockedGroups(for: target)
        if !stale.isEmpty {
            Section {
                Text(ParentalStaleNotice.text(count: stale.count))
            } footer: {
                Text("Der Anbieter hat sie vermutlich umbenannt. Die Sperre greift dort nicht mehr. Entferne sie am Ende der Liste.")
                    .font(.footnote)
            }
            .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
        }
    }

    @ViewBuilder
    var staleRowsSection: some View {
        let stale = store.staleLockedGroups(for: target)
        if !stale.isEmpty {
            Section {
                ForEach(stale, id: \.self) { key in
                    StaleLockRow(key: key, canRemove: parentalControl.canEditLockList) {
                        // Am Schreibbeginn im Task gegen Quelle, Bereich und den noch gültigen Eintrag geprüft (Store).
                        Task { await store.removeStaleLock(key, expecting: liveTarget) }
                    }
                }
            }
            .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
        }
    }

    // MARK: - Zeilen

    @ViewBuilder
    func rowsSections(mode: ContentOverviewAccess.LockMode) -> some View {
        let rows = store.rows(for: target)
        switch store.listState(for: target) {
        case .loading:
            Section { ProgressView().frame(maxWidth: .infinity) }
                .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
        case .failed:
            Section {
                rowButton("Erneut versuchen") { Task { await store.load(job) } }
            } footer: {
                Text("Die Kategorien konnten nicht geladen werden.").font(.footnote)
            }
            .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
        case .empty:
            Section {
                Text("Keine Kategorien in diesem Bereich")
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .frame(minHeight: ControlMetrics.phone.minTarget.height)
            }
            .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
        case .rows(let readFailed):
            if readFailed {
                Section {
                    rowButton("Erneut versuchen") { Task { await store.load(job) } }
                } footer: {
                    Text("Die Liste konnte nicht aktualisiert werden.").font(.footnote)
                }
                .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
            }
            Section {
                ForEach(rows) { row in
                    ContentOverviewRowView(
                        row: row, kind: kind, mode: mode, allowsWriting: store.allowsWriting(for: target),
                        onToggleHidden: { Task { await store.setHidden(!row.isHidden, for: row, expecting: liveTarget) } },
                        onLockTap: { lockTapped(row) }
                    )
                    .onAppear {
                        if row.id == rows.last?.id, store.hasMore(for: target) { Task { await store.loadMore() } }
                    }
                }
                if store.isLoadingMore {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
        }
    }

    /// Entscheidet am **jetzigen** Sperrstand, nicht an dem der Darstellung: Ein Tipp nach dem Wieder-Sperren
    /// öffnet die PIN, statt zu schreiben. Die Sperre selbst setzt der Speicher erst nach nochmaliger Prüfung.
    func lockTapped(_ row: ContentOverviewRow) {
        guard case .content(let mode) = ContentOverviewAccess.resolve(model: parentalControl) else { return }
        switch ContentOverviewLockTap.resolve(mode: mode, isLockClosed: ContentOverviewRowText.isLockClosed(row)) {
        case .none: break
        case .presentPIN(let pinMode): self.pinMode = pinMode
        case .setUpPIN:
            // Die Antwort der Gerätecode-Prüfung abwarten: `nil` heißt „noch offen“, nicht „kein Gerätecode“.
            Task {
                let isSet: Bool
                if let known = passcodeIsSet { isSet = known } else { isSet = await parentalControl.devicePasscodeIsSet() }
                passcodeIsSet = isSet
                if isSet { pinMode = .setUp } else { showsPasscodeNotice = true }
            }
        case .close: Task { await store.closeLock(row, expecting: liveTarget) }
        case .open: Task { await store.openLock(row, expecting: liveTarget) }
        }
    }

    /// Textzeile als Knopf (wie auf der Jugendschutz-Seite): Beschriftung und Trefferfläche liegen im Label
    /// (`SettingsActionRowLabel`, E8b).
    func rowButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SettingsActionRowLabel(title: title)
        }
        .leinwandFocusableButtonStyle()
        .settingsActionRowInsets()
    }
}

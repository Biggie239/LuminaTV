import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync

// Abschnitte der Seite „Inhalt“ auf dem Apple TV (B-906 PR E): Sammelknöpfe, Sitzungszeile, gesperrte Sender,
// veraltete Sperren und die Zeilen. Rahmen, Zustände ohne Liste und Umschalter stehen in
// `TVContentOverviewScreen.swift`.
extension TVContentOverviewContent {
    // MARK: - Sammelknöpfe

    /// Zwei **gleich breite** Knöpfe gleichen Gewichts nebeneinander (Nutzerentscheid 2026-11-28), beide als
    /// neutrale Aktionszeile (`TVActionRowLabel`, E8). Kein `.disabled`: ohne Wirkung sind sie abgeblendet und
    /// für VoiceOver „Nicht verfügbar“.
    var bulkButtons: some View {
        let isBusy = store.isRunningBulk || store.isWriting
        return HStack(spacing: Spacing.s16) {
            ForEach([ContentOverviewBulkIntent.showAll, .hideAll]) { intent in
                let enabled = intent.isEnabled(
                    totalCount: store.totalCount(for: target), hiddenCount: store.hiddenCount(for: target),
                    allowsWriting: store.allowsWriting(for: target), isBusy: isBusy
                )
                let target = ContentOverviewFocusTarget.bulk(intent)
                Button {
                    guard enabled else { return }
                    startBulk(intent)
                } label: {
                    TVActionRowLabel(title: intent.buttonTitle)
                }
                .tvActionRowButtonStyle()
                .focused($focus, equals: target)
                .opacity(enabled ? 1 : DesignTokens.disabledCardOpacity)
                .accessibilityHint(enabled ? Text(verbatim: "") : Text("Nicht verfügbar"))
                .accessibilityIdentifier(target.identifier)
            }
        }
        .focusSection()
    }

    /// Die Rückfrage hält genau die Kategorien fest, die sie nennt (Schlüsselsatz der sichtbaren Zeilen).
    func startBulk(_ intent: ContentOverviewBulkIntent) {
        Task {
            // Auch hier gegen den jetzigen Sperrstand: Kam das Ergebnis nach einem Wechsel an, kein Dialog.
            if let confirmation = await store.bulkConfirmation(hides: intent.hides, expecting: liveTarget),
               confirmation.readEpoch == parentalControl.lockEpoch {
                pendingBulk = ContentOverviewBulkRequest(intent: intent, confirmation: confirmation)
            }
        }
    }

    var bulkTitle: String {
        pendingBulk.map { $0.intent.confirmationTitle(count: $0.confirmation.count) } ?? ""
    }

    /// Die Rückfrage gilt nur für Quelle und Bereich, in denen sie gestellt wurde, und nur, solange geschrieben
    /// werden darf. Sonst (Wechsel, Wieder-Sperren, Import) verschwindet sie im selben Durchlauf.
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

    /// Mit PIN und gesperrter Sitzung steht **immer** „Sperren anzeigen und bearbeiten“ da, unabhängig davon, ob etwas
    /// gesperrt ist; nach der PIN steht an derselben Stelle „Wieder sperren“. **Ein** Knopf mit **einer** Kennung in
    /// beiden Zuständen: So bleibt der Fokus nach der PIN auf der Stelle.
    @ViewBuilder
    var sessionRow: some View {
        if access.showsSessionRow {
            let isOpen = access.isSessionOpen
            let title: LocalizedStringKey = isOpen ? "Wieder sperren" : "Sperren anzeigen und bearbeiten"
            let hint: LocalizedStringKey = isOpen ? "Verbirgt gesperrte Inhalte wieder" : "Fragt nach der PIN"
            Button {
                if parentalControl.session == .unlocked { parentalControl.relock() } else { pinMode = .unlock }
            } label: {
                cardLabel { Label(title, systemImage: "lock.fill") }
            }
            .tvFocus(radius: Radius.tv.card)
            .focused($focus, equals: .sessionRow)
            .accessibilityHint(Text(hint))
            .accessibilityIdentifier(ContentOverviewFocusTarget.sessionRow.identifier)
        }
    }

    /// Setzt den Fokus nach der PIN-Eingabe auf die Sitzungszeile zurück — **nur wenn er verloren ist** (`nil`). Liegt er
    /// auf einem Chip, einem Auge oder einem anderen Ziel, hat jemand (oder das System) gewählt; das wird nie
    /// überstimmt, weder nach 250 ms noch nach weiteren 600 ms (der Neuaufbau der Liste nach der PIN kann den Fokus
    /// verlieren). Regeln: `ContentOverviewFocusRestore`. Jede neue Wahl, ein Bereichswechsel, ein Sitzungswechsel und
    /// das Verlassen der Ansicht beenden die Rückstellung **vor** dem nächsten Versuch (`cancelFocusRestore`).
    func restoreSessionFocus() {
        cancelFocusRestore()
        let session = parentalControl.sessionEpoch
        restoreTask = Task { @MainActor in
            for delay in [250, 600] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                if Task.isCancelled { return }
                if ContentOverviewFocusRestore.shouldApply(
                    currentFocus: focus,
                    session: .init(
                        startedIn: session, current: parentalControl.sessionEpoch, isOpen: parentalControl.isSessionOpen
                    ),
                    isCancelled: Task.isCancelled
                ) {
                    focus = .sessionRow
                }
            }
        }
    }

    func cancelFocusRestore() {
        restoreTask?.cancel()
        restoreTask = nil
    }

    // MARK: - Gesperrte Sender

    /// Nur in offener Sitzung und nur im Bereich LiveTV; auch mit null Einträgen.
    @ViewBuilder
    var lockedChannelsRow: some View {
        if let sourceID {
            let count = parentalControl.lockList.lockedChannels.filter { $0.sourceID == sourceID }.count
            Button {
                if let openLockedChannels { openLockedChannels(sourceID) } else { showsLockedChannels = true }
            } label: {
                cardLabel {
                    HStack(spacing: Spacing.s16) {
                        Text("Gesperrte Sender")
                        Spacer(minLength: Spacing.s16)
                        Text(CountedText.stations(count))
                            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                        Image(systemName: "chevron.right")
                            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                            .accessibilityHidden(true)
                    }
                }
            }
            .tvFocus(radius: Radius.tv.card)
            .focused($focus, equals: .lockedChannels)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(ContentOverviewFocusTarget.lockedChannels.identifier)
        }
    }

    // MARK: - Veraltete Sperren

    @ViewBuilder
    var staleNotice: some View {
        let stale = store.staleLockedGroups(for: target)
        if !stale.isEmpty {
            Text(ParentalStaleNotice.text(count: stale.count))
                .font(TextRole.description.font(isTV: true))
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .accessibilityAddTraits(.isHeader)
            footnote("Der Anbieter hat sie vermutlich umbenannt. Die Sperre greift dort nicht mehr. Entferne sie am Ende der Liste.")
        }
    }

    @ViewBuilder
    var staleRows: some View {
        ForEach(store.staleLockedGroups(for: target), id: \.self) { key in
            TVStaleLockRow(key: key, canRemove: parentalControl.canEditLockList, focus: $focus) {
                // Am Schreibbeginn im Task gegen Quelle, Bereich und den noch gültigen Eintrag geprüft (Store).
                Task { await store.removeStaleLock(key, expecting: liveTarget) }
            }
        }
    }

    // MARK: - Zeilen

    @ViewBuilder
    func rowsContent(mode: ContentOverviewAccess.LockMode) -> some View {
        let rows = store.rows(for: target)
        switch store.listState(for: target) {
        case .loading:
            // Ein Ziel für den Fokus, solange die Zeilen laden: Der Fokus bleibt auf dem Chip, die Ansicht wird
            // nie zum Endpunkt (B-551/B-553).
            ProgressView().frame(maxWidth: .infinity).focusable()
        case .failed:
            actionCard("Erneut versuchen") { Task { await store.load(job) } }
            footnote("Die Kategorien konnten nicht geladen werden.")
        case .empty:
            footnote("Keine Kategorien in diesem Bereich")
        case .rows(let readFailed):
            if readFailed {
                actionCard("Erneut versuchen") { Task { await store.load(job) } }
                footnote("Die Liste konnte nicht aktualisiert werden.")
            }
            LazyVStack(alignment: .leading, spacing: Spacing.s16) {
                ForEach(rows) { row in
                    TVContentOverviewRowView(
                        row: row, kind: kind, mode: mode, allowsWriting: store.allowsWriting(for: target), focus: $focus,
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
        }
    }

    /// Entscheidet am **jetzigen** Sperrstand, nicht an dem der Darstellung: Ein Druck nach dem Wieder-Sperren öffnet
    /// die PIN, statt zu schreiben. Die Sperre selbst setzt der Speicher erst nach nochmaliger Prüfung.
    func lockTapped(_ row: ContentOverviewRow) {
        guard case .content(let mode) = ContentOverviewAccess.resolve(model: parentalControl) else { return }
        // Was als „Nicht verfügbar“ angesagt wird (vorläufige Zahlen, Bereichswechsel, unlesbare Liste), tut auch nichts.
        guard store.allowsWriting(for: target), mode != .openListUnreadable else { return }
        switch ContentOverviewLockTap.resolve(mode: mode, isLockClosed: ContentOverviewRowText.isLockClosed(row)) {
        case .none: break
        case .presentPIN(let pinMode): self.pinMode = pinMode
        // Auf dem Apple TV braucht die PIN keinen Gerätecode (`TVDeviceOwnerAuthenticator`).
        case .setUpPIN: pinMode = .setUp
        case .close: Task { await store.closeLock(row, expecting: liveTarget) }
        case .open: Task { await store.openLock(row, expecting: liveTarget) }
        }
    }

    // MARK: - Bausteine

    func actionCard(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) { TVActionRowLabel(title: title) }
            .tvActionRowButtonStyle()
    }

    func cardLabel<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .font(TextRole.lineTitle.font(isTV: true))
            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            .padding(.horizontal, Spacing.s32)
            .padding(.vertical, Spacing.s24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DesignTokens.elevatedBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: Radius.tv.card))
    }

    func footnote(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(TextRole.meta.font(isTV: true))
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .padding(.horizontal, Spacing.s32)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
    }
}

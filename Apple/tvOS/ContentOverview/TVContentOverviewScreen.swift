import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// **Seite „Inhalt“ für Apple TV** (B-906 PR E, Plan 5.3): alle Kategorien der aktiven Quelle, getrennt nach
/// LiveTV, Filme und Serien, je Zeile mit Auge (ausblenden, über iCloud) und Schloss (sperren, nur auf diesem
/// Gerät). Dieselbe Ansicht als **Pane** im Split-View der Einstellungen und als **Vollbild** (aus dem Kopf von
/// Filme, Serien und LiveTV sowie aus „Sperren verwalten“; die Menü-Taste schließt).
///
/// Die Seite ist **nur die Oberfläche**: Zeilen, Zahlen und alle Schreibwege gehören dem Paketspeicher
/// (`ContentOverviewStore`), die Regeln für Zugang, Texte und Rückfragen den gemeinsamen Bausteinen aus
/// `Apple/Shared/ContentOverview/`. Hier steht nur, was der Fokus braucht.
///
/// - Umschalter als Chips: **gewählt per Klick**, nie schon beim Überstreichen (sonst lüde jeder Fokusdurchgang neu).
/// - Je Zeile zwei Fokusziele (Auge, Schloss); der Titel ist keins. Nur der Bernstein-Ring (B-754).
/// - Beim Umschalten bleibt der Fokus auf dem Chip: Kopf und Knöpfe stehen außerhalb jeder Verzweigung der
///   Liste, nur die Zeilen darunter wechseln (B-551/B-553).
/// - Nach der PIN bleibt der Fokus auf „Wieder sperren“ (eine Taste, stabile Kennung `.sessionRow`).
struct TVContentOverviewScreen: View {
    enum Placement { case pane, fullScreen }

    let entry: ContentOverviewEntry
    let placement: Placement
    /// Schiebt „Gesperrte Sender“ auf; `nil`: Die Ansicht trägt das Ziel selbst (Vollbild aus dem Tab-Kopf).
    let openLockedChannels: ((UUID) -> Void)?

    @Environment(\.modelContext) private var modelContext
    @Environment(ParentalControlModel.self) private var parentalControl
    @Environment(SourceSwitchCoordinator.self) private var sourceSwitchCoordinator
    @AppStorage(ActiveSourceStore.defaultsKey) private var activeSourceIDRaw = ""
    /// Der Speicher entsteht beim ersten Erscheinen (die Umgebung steht im `init` noch nicht bereit) und lebt so
    /// lange wie die Ansicht.
    @State private var store: ContentOverviewStore?
    @State private var kind: ChannelKind

    init(entry: ContentOverviewEntry, placement: Placement, openLockedChannels: ((UUID) -> Void)?) {
        self.entry = entry
        self.placement = placement
        self.openLockedChannels = openLockedChannels
        _kind = State(initialValue: entry.initialKind())
    }

    var body: some View {
        // Muster `ContentOverviewPage`: Ein geänderter Filter des `@Query` im Kind wird nicht von selbst nachgezogen,
        // deshalb `.id(active)`.
        let active = sourceSwitchCoordinator.effectiveSourceID(committedSourceID: UUID(uuidString: activeSourceIDRaw))
        Group {
            if let store {
                TVContentOverviewContent(
                    store: store, sourceID: active, kind: $kind, placement: placement,
                    openLockedChannels: openLockedChannels
                )
                .id(active)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .focusable()
            }
        }
        .task {
            if store == nil {
                store = .production(container: modelContext.container, locking: parentalControl)
            }
        }
    }
}

/// Der eigentliche Inhalt, gebunden an eine aktive Quelle (für den Filter der Ausblendungen).
struct TVContentOverviewContent: View {
    let store: ContentOverviewStore
    let sourceID: UUID?
    @Binding var kind: ChannelKind
    let placement: TVContentOverviewScreen.Placement
    let openLockedChannels: ((UUID) -> Void)?

    @Environment(ParentalControlModel.self) var parentalControl
    @Environment(ImportFlowController.self) var importController
    @Environment(SourceSwitchCoordinator.self) var sourceSwitchCoordinator
    @Environment(AppRouter.self) var router
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.dismiss) var dismiss
    @Query(sort: [SortDescriptor(\Source.createdAt)]) var sources: [Source]
    /// Nur Kennungen als Änderungskennung (iCloud-Änderungen am Ausblenden laden die Seite neu).
    @Query var hiddenRows: [HiddenGroup]
    /// Ändert sich, wenn ein Bereich in „Mediathek › Bereiche“ ein- oder ausgeblendet wird (B-877).
    @AppStorage(ContentSectionVisibility.revisionKey) var sectionRevision = 0

    @FocusState var focus: ContentOverviewFocusTarget?
    @State var pinMode: ParentalPINMode?
    /// Die offene Rückfrage samt der Anzeige, auf die sie sich bezieht.
    @State var pendingBulk: ContentOverviewBulkRequest?
    @State var showsLockedChannels = false
    /// Die laufende Fokus-Rückstellung nach der PIN (höchstens eine).
    @State var restoreTask: Task<Void, Never>?

    init(
        store: ContentOverviewStore, sourceID: UUID?, kind: Binding<ChannelKind>,
        placement: TVContentOverviewScreen.Placement, openLockedChannels: ((UUID) -> Void)?
    ) {
        self.store = store
        self.sourceID = sourceID
        _kind = kind
        self.placement = placement
        self.openLockedChannels = openLockedChannels
        let filterID = sourceID ?? ActiveSourceStore.noActiveSourceSentinel
        _hiddenRows = Query(filter: #Predicate<HiddenGroup> { $0.sourceID == filterID })
    }

    var access: ContentOverviewAccess { ContentOverviewAccess.resolve(model: parentalControl) }

    var importVisible: Bool { importController.isPresented || sourceSwitchCoordinator.isPresented }

    /// Wohin die Ansicht **jetzt** schaut. Jede Lesestelle und jede Aktion fragt mit diesem Ziel; der Store zeigt und
    /// schreibt nur, wenn sein Stand dazu gehört (Bereichswechsel vor dem Nachziehen des Auftrags).
    var target: ContentOverviewStore.Target { .init(sourceID: sourceID, kind: kind) }

    /// Das Ziel **im Moment des Schreibens**: Bereich und wirksame Quelle werden im Task gelesen,
    /// nicht beim Aufbau der Zeile. Alle schreibenden Aktionen (Auge, Schloss, Sammelrückfrage, Entfernen) fragen damit.
    @MainActor var liveTarget: ContentOverviewStore.Target {
        .init(sourceID: sourceSwitchCoordinator.liveEffectiveSourceID(), kind: kind)
    }

    var job: ContentOverviewStore.Job {
        ContentOverviewJobFactory.job(
            sourceID: sourceID, kind: kind, epoch: parentalControl.lockEpoch, importVisible: importVisible,
            hiddenIDs: hiddenRows.map(\.id)
        )
    }

    /// Auftrag und Zugang zusammen: Ändert sich eines, wird neu gelesen oder alles verworfen.
    private struct LoadKey: Equatable {
        let job: ContentOverviewStore.Job
        let allowsListing: Bool
    }

    var body: some View {
        let access = access
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s24) {
                heading
                switch access {
                case .loading:
                    ProgressView().frame(maxWidth: .infinity).focusable()
                case .unavailable:
                    neutralContent(
                        text: "Der Schlüsselbund antwortet gerade nicht. Zur Sicherheit bleibt die Seite gesperrt.",
                        offersPIN: false
                    )
                case .lockedUnreadable:
                    neutralContent(
                        text: "Die Sperrliste lässt sich nicht lesen oder stammt von einer neueren Version der App. Zur Sicherheit bleibt alles gesperrt.",
                        offersPIN: true
                    )
                case .content(let mode):
                    listing(mode: mode)
                }
            }
            .padding(.horizontal, placement == .pane ? Spacing.s32 : Spacing.s80)
            .padding(.top, placement == .pane ? 0 : Spacing.s40)
            .padding(.bottom, Spacing.s24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .defaultFocus($focus, .chip(kind))
        .modifier(FullScreenBackground(isActive: placement == .fullScreen))
        .restartingTask(id: LoadKey(job: job, allowsListing: access.allowsListing)) {
            if access.allowsListing {
                await store.load(job)
            } else {
                store.reset()
            }
        }
        .parentalUnlockPresentation(item: $pinMode)
        .modifier(LockedChannelsDestination(
            isActive: openLockedChannels == nil, isPresented: $showsLockedChannels, sourceID: sourceID
        ))
        // Eine echte Rückfrage in der Bildmitte (Nutzerentscheid 2026-11-28).
        .alert(bulkTitle, isPresented: bulkPresented, presenting: pendingBulk) { request in
            Button(request.intent.buttonTitle, role: request.intent.hides ? .destructive : nil) {
                // Quelle und Bereich stimmen noch? Dann schreibt das Repository höchstens, was die Bestätigung nannte.
                guard request.matchesTarget(sourceID: sourceID, kind: kind) else { return }
                Task { await store.setAllHidden(confirmed: request.confirmation) }
            }
            Button("Abbrechen", role: .cancel) {}
        } message: { request in
            Text(request.intent.message(kindTitle: ContentOverviewKind.localizedTitle(request.confirmation.kind)))
        }
        .alert(
            store.actionFailure?.alertTitle ?? "Änderung nicht gespeichert", isPresented: failurePresented
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.actionFailure?.message ?? "Die Änderung konnte nicht gespeichert werden.")
        }
        // Wieder gesperrt oder die Epoche gewechselt: Eine offene Rückfrage nannte Zahlen von vorher.
        .onChange(of: parentalControl.lockEpoch) { pendingBulk = nil }
        .onChange(of: kind) { pendingBulk = nil }
        // Sperrt die Sitzung (Hintergrund), räumt die Ansicht ihr eigenes Ziel selbst ab.
        .onChange(of: parentalControl.session) { _, session in
            if session != .unlocked { showsLockedChannels = false }
        }
        // Nach der PIN bleibt der Fokus auf der Sitzungszeile („Wieder sperren“ an derselben Stelle).
        .onChange(of: pinMode) { old, new in
            guard old != nil, new == nil, parentalControl.isSessionOpen else { return }
            restoreSessionFocus()
        }
        // Jede andere Fokuswahl (auch vor dem ersten Versuch), ein Bereichswechsel, ein Wechsel der Sitzung und das
        // Verlassen der Ansicht beenden die Rückstellung.
        .onChange(of: focus) { _, new in
            if let new, new != .sessionRow { cancelFocusRestore() }
        }
        .onChange(of: kind) { cancelFocusRestore() }
        .onChange(of: parentalControl.sessionEpoch) { cancelFocusRestore() }
        .onChange(of: parentalControl.session) { _, session in
            if session != .unlocked { cancelFocusRestore() }
        }
        .onDisappear { cancelFocusRestore() }
        // Vollbild: Die Menü-Taste schließt die Ansicht auch dann, wenn der Fokus auf einer Aktion liegt (B-553).
        .modifier(MenuDismiss(isActive: placement == .fullScreen, dismiss: { dismiss() }))
    }

    // MARK: - Kopf

    @ViewBuilder
    private var heading: some View {
        switch placement {
        case .pane:
            Text("Inhalt")
                .font(TextRole.small.font(isTV: true))
                .tracking(TextRole.smallTracking)
                .textCase(.uppercase)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .accessibilityAddTraits(.isHeader)
        case .fullScreen:
            Text("Inhalt")
                .font(TextRole.pageTitle.font(isTV: true))
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .lineLimit(1)
                .minimumScaleFactor(TextRole.displayMinimumScaleFactor)
                .accessibilityAddTraits(.isHeader)
        }
    }

    // MARK: - Zustände ohne Liste

    /// Neutrale Fläche: Sie nennt nichts über Gesperrtes (kein Name, keine Zahl) und bietet das Nachlesen an.
    @ViewBuilder
    private func neutralContent(text: LocalizedStringKey, offersPIN: Bool) -> some View {
        actionCard("Erneut versuchen") { Task { await parentalControl.load() } }
        if offersPIN { sessionRow }
        footnote(text)
    }

    // MARK: - Liste

    @ViewBuilder
    private func listing(mode: ContentOverviewAccess.LockMode) -> some View {
        if sources.isEmpty {
            noSourceContent
        } else if sourceID == nil || importVisible {
            updatingContent
        } else {
            kindChips
            if isKindSectionHidden {
                // swiftlint:disable:next line_length
                footnote("Der Bereich \(String(ContentOverviewKind.localizedTitle(kind))) ist auf diesem Gerät ausgeblendet. Einblenden unter Einstellungen › Mediathek › Bereiche.")
            }
            bulkButtons
            ForEach(ContentOverviewNote.notes(access: access, isProvisional: store.isProvisional(for: target)), id: \.self) { note in
                footnote(note.text)
            }
            sessionRow
            if kind == .live, mode.revealsLockState { lockedChannelsRow }
            staleNotice
            rowsContent(mode: mode)
            staleRows
        }
    }

    private var noSourceContent: some View {
        ContentUnavailableView {
            Label("Keine Quelle", systemImage: "tray")
        } description: {
            Text("Füge eine Quelle hinzu, um ihre Kategorien zu verwalten.")
        } actions: {
            DialogButtonStack {
                Button { router.openAddSource() } label: {
                    DialogButtonLabel(title: "Quelle hinzufügen")
                }
                .dialogButtonStyle()
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var updatingContent: some View {
        ContentUnavailableView {
            Label("Katalog wird aktualisiert", systemImage: "arrow.triangle.2.circlepath")
        } description: {
            Text("Die Kategorien erscheinen, sobald die Aktualisierung fertig ist.")
        }
        .frame(maxWidth: .infinity)
        // Ein Ziel für den Fokus, damit die Ansicht kein Endpunkt wird (B-553).
        .focusable()
    }

    // MARK: - Umschalter

    /// Drei Chips; gewählt wird per Klick. Der gewählte trägt Füllung, Gewicht und die Eigenschaft „ausgewählt“.
    private var kindChips: some View {
        HStack(spacing: Spacing.s16) {
            ForEach(ContentOverviewKind.order, id: \.self) { option in
                let isSelected = kind == option
                let target = ContentOverviewFocusTarget.chip(option)
                Button { kind = option } label: {
                    Text(ContentOverviewKind.title(option))
                        .fontWeight(isSelected ? .semibold : .regular)
                }
                .buttonStyle(.leinwandChip(isSelected: isSelected))
                .focused($focus, equals: target)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityIdentifier(target.identifier)
            }
        }
        .focusSection()
    }

    /// Liest die Revision, damit die Anzeige nach einer Änderung in „Mediathek › Bereiche“ nachzieht.
    private var isKindSectionHidden: Bool {
        _ = sectionRevision
        return ContentOverviewKind.isSectionHidden(kind)
    }
}

// MARK: - Kleine Modifier

/// Vollbild: eigener Boden. Ein Aufbau, nur der Wert wechselt (kein `if` um den Modifier).
private struct FullScreenBackground: ViewModifier {
    let isActive: Bool
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.background {
            if isActive { DesignTokens.background(for: colorScheme).ignoresSafeArea() }
        }
    }
}

/// Die Menü-Taste schließt die Ansicht (nur im Vollbild; im Pane gehört sie dem Split-View).
private struct MenuDismiss: ViewModifier {
    let isActive: Bool
    let dismiss: () -> Void

    func body(content: Content) -> some View {
        content.onExitCommand(perform: isActive ? dismiss : nil)
    }
}

/// Das Ziel „Gesperrte Sender“ für das Vollbild aus dem Tab-Kopf. Im Pane und im geschobenen Ziel der Shell trägt
/// die Shell es (B-412), hier ist es dann aus.
private struct LockedChannelsDestination: ViewModifier {
    let isActive: Bool
    @Binding var isPresented: Bool
    let sourceID: UUID?

    func body(content: Content) -> some View {
        content.navigationDestination(isPresented: isActive ? $isPresented : .constant(false)) {
            if let sourceID { TVLockedChannelsScreen(sourceID: sourceID) }
        }
    }
}

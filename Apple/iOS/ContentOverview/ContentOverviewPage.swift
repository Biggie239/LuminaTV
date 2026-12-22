import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// **Seite „Inhalt“ für iPhone und iPad** (B-906 PR D, Plan 5.1/5.2/5.4): alle Kategorien der aktiven Quelle,
/// getrennt nach LiveTV, Filme und Serien, je Zeile mit Auge (ausblenden, über iCloud) und Schloss (sperren,
/// nur auf diesem Gerät).
///
/// Die Seite ist **nur die Oberfläche**: Zeilen, Zahlen und alle Schreibwege gehören dem Paketspeicher
/// (`ContentOverviewStore`). Er filtert nach der Lese-Epoche, verwirft Antworten ersetzter Aufträge und
/// prüft die Sperre am Schreiben. Die Seite fragt nur den Sperrstand des Modells (`ContentOverviewAccess`)
/// und gibt nie etwas aus, das der Speicher nicht gezeigt hat.
///
/// Erreichbar auf zwei Wegen, immer als **Push** (Zurück führt dorthin zurück): als Kachel in den
/// Einstellungen und über „Inhalt verwalten“ im Kopf von Filme, Serien und LiveTV (vorgewählt mit dem Bereich
/// des Tabs) sowie über „Sperren verwalten“ auf der Jugendschutz-Seite.
struct ContentOverviewPage: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(ParentalControlModel.self) private var parentalControl
    @Environment(SourceSwitchCoordinator.self) private var sourceSwitchCoordinator
    @AppStorage(ActiveSourceStore.defaultsKey) private var activeSourceIDRaw = ""
    /// Der Speicher entsteht beim ersten Erscheinen (die Umgebung steht im `init` noch nicht bereit) und
    /// lebt so lange wie die Seite.
    @State private var store: ContentOverviewStore?
    @State private var kind: ChannelKind

    init(entry: ContentOverviewEntry) {
        _kind = State(initialValue: entry.initialKind())
    }

    var body: some View {
        // Muster `CatalogGridScreen`: Ein geänderter Filter des `@Query` im Kind wird nicht von selbst
        // nachgezogen, deshalb `.id(active)`.
        let active = sourceSwitchCoordinator.effectiveSourceID(committedSourceID: UUID(uuidString: activeSourceIDRaw))
        Group {
            if let store {
                ContentOverviewContent(store: store, sourceID: active, kind: $kind)
                    .id(active)
            } else {
                SettingsPageScaffold(title: "Inhalt") {
                    Section { ProgressView().frame(maxWidth: .infinity) }
                }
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
struct ContentOverviewContent: View {
    let store: ContentOverviewStore
    let sourceID: UUID?
    @Binding var kind: ChannelKind

    @Environment(ParentalControlModel.self) var parentalControl
    @Environment(ImportFlowController.self) var importController
    @Environment(SourceSwitchCoordinator.self) var sourceSwitchCoordinator
    @Environment(AppRouter.self) var router
    @Environment(\.modelContext) var modelContext
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @Query(sort: [SortDescriptor(\Source.createdAt)]) var sources: [Source]
    /// Nur Kennungen als Änderungskennung (iCloud-Änderungen am Ausblenden laden die Seite neu).
    @Query var hiddenRows: [HiddenGroup]
    /// Ändert sich, wenn ein Bereich in „Mediathek › Bereiche“ ein- oder ausgeblendet wird (B-877).
    @AppStorage(ContentSectionVisibility.revisionKey) var sectionRevision = 0

    @State var pinMode: ParentalPINMode?
    /// Die offene Rückfrage samt der Anzeige, auf die sie sich bezieht.
    @State var pendingBulk: BulkRequest?
    @State var showsLockedChannels = false
    @State var passcodeIsSet: Bool?
    @State var showsPasscodeNotice = false

    init(store: ContentOverviewStore, sourceID: UUID?, kind: Binding<ChannelKind>) {
        self.store = store
        self.sourceID = sourceID
        _kind = kind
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

    /// Eine Sammelrückfrage: Richtung plus die Bindung an Quelle, Art und angezeigte Epoche (geteilt mit Apple TV).
    typealias BulkRequest = ContentOverviewBulkRequest

    /// Auftrag und Zugang zusammen: Ändert sich eines, wird neu gelesen oder alles verworfen.
    private struct LoadKey: Equatable {
        let job: ContentOverviewStore.Job
        let allowsListing: Bool
    }

    var body: some View {
        let access = access
        SettingsPageScaffold(title: "Inhalt") {
            switch access {
            case .loading:
                Section { ProgressView().frame(maxWidth: .infinity) }
                    .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
            case .unavailable:
                neutralSection(
                    text: "Der Schlüsselbund antwortet gerade nicht. Zur Sicherheit bleibt die Seite gesperrt.",
                    offersPIN: false
                )
            case .lockedUnreadable:
                neutralSection(
                    text: "Die Sperrliste lässt sich nicht lesen oder stammt von einer neueren Version der App. Zur Sicherheit bleibt alles gesperrt.",
                    offersPIN: true
                )
            case .content(let mode):
                listing(mode: mode)
            }
        }
        .restartingTask(id: LoadKey(job: job, allowsListing: access.allowsListing)) {
            if access.allowsListing {
                await store.load(job)
            } else {
                store.reset()
            }
        }
        .task { passcodeIsSet = await parentalControl.devicePasscodeIsSet() }
        .parentalUnlockPresentation(item: $pinMode)
        .navigationDestination(isPresented: $showsLockedChannels) {
            if let sourceID { LockedChannelsScreen(sourceID: sourceID) }
        }
        // Eine echte Rückfrage in der Bildmitte (Nutzerentscheid 2026-11-28), kein Popover über Titel und Umschalter.
        .alert(bulkTitle, isPresented: bulkPresented, presenting: pendingBulk) { request in
            Button(request.intent.buttonTitle, role: request.intent.hides ? .destructive : nil) {
                // Quelle und Bereich stimmen noch? Dann schreibt das Repository höchstens, was die Bestätigung nannte.
                guard request.confirmation.sourceID == sourceID, request.confirmation.kind == kind else { return }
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
        .alert("Gerätecode nötig", isPresented: $showsPasscodeNotice) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Zum Einrichten braucht dieses Gerät einen Gerätecode. Lege ihn in den iOS-Einstellungen unter „Face ID & Code“ fest.")
        }
        // Wieder gesperrt oder die Epoche gewechselt: Eine offene Rückfrage nannte Zahlen von vorher.
        .onChange(of: parentalControl.lockEpoch) { pendingBulk = nil }
        .onChange(of: kind) { pendingBulk = nil }
        // Sperrt die Sitzung (Hintergrund), räumt die Seite ihr Ziel selbst ab.
        .onChange(of: parentalControl.session) { _, session in
            if session != .unlocked { showsLockedChannels = false }
        }
    }

    // MARK: - Zustände ohne Liste

    /// Neutrale Fläche: Sie nennt nichts über Gesperrtes (kein Name, keine Zahl) und bietet das Nachlesen an.
    func neutralSection(text: LocalizedStringKey, offersPIN: Bool) -> some View {
        Group {
            Section {
                rowButton("Erneut versuchen") { Task { await parentalControl.load() } }
            } footer: {
                Text(text).font(.footnote)
            }
            if offersPIN {
                sessionRowSection(access: .lockedUnreadable)
            }
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
    }

    // MARK: - Liste

    @ViewBuilder
    func listing(mode: ContentOverviewAccess.LockMode) -> some View {
        if sources.isEmpty {
            noSourceSection
        } else if sourceID == nil || importVisible {
            updatingSection
        } else {
            kindSection
            bulkSection
            sessionRowSection(access: .content(mode))
            if kind == .live, mode.revealsLockState { lockedChannelsSection }
            staleNoticeSection
            rowsSections(mode: mode)
            staleRowsSection
        }
    }

    var noSourceSection: some View {
        Section {
            ContentUnavailableView {
                Label("Keine Quelle", systemImage: "tray")
            } description: {
                Text("Füge eine Quelle hinzu, um ihre Kategorien zu verwalten.")
            } actions: {
                Button("Quelle hinzufügen") { router.openAddSource() }
                    .dialogButtonStyle()
            }
        }
        .listRowBackground(Color.clear)
    }

    var updatingSection: some View {
        Section {
            ContentUnavailableView {
                Label("Katalog wird aktualisiert", systemImage: "arrow.triangle.2.circlepath")
            } description: {
                Text("Die Kategorien erscheinen, sobald die Aktualisierung fertig ist.")
            }
        }
        .listRowBackground(Color.clear)
    }

    // MARK: - Umschalter

    /// Segmentsteuerung; ab den Bedienungshilfe-Größen eine Menü-Auswahl (sonst würden die Segmente abgeschnitten).
    var kindSection: some View {
        Section {
            if dynamicTypeSize.isAccessibilitySize {
                Picker("Bereich", selection: $kind) { kindOptions }
                    .pickerStyle(.menu)
                    .frame(minHeight: ControlMetrics.phone.minTarget.height)
            } else {
                Picker("Bereich", selection: $kind) { kindOptions }
                    .pickerStyle(.segmented)
                    .labelsHidden()
            }
        } footer: {
            if isKindSectionHidden {
                // swiftlint:disable:next line_length
                Text("Der Bereich \(String(ContentOverviewKind.localizedTitle(kind))) ist auf diesem Gerät ausgeblendet. Einblenden unter Einstellungen › Mediathek › Bereiche.")
                    .font(.footnote)
            }
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
    }

    /// Liest die Revision, damit die Anzeige nach einer Änderung in „Mediathek › Bereiche“ nachzieht.
    var isKindSectionHidden: Bool {
        _ = sectionRevision
        return ContentOverviewKind.isSectionHidden(kind)
    }

    @ViewBuilder
    var kindOptions: some View {
        ForEach(ContentOverviewKind.order, id: \.self) { option in
            Text(ContentOverviewKind.title(option)).tag(option)
        }
    }
}

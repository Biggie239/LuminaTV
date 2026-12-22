import Foundation
import IPTVPlayerSession
import IPTVDesignSystem
import IPTVModels
import IPTVSync
import Network
import os
import SwiftData
import IPTVDownloads

struct DownloadAppActivity {
    var active = false
    var revision: UInt64 = 0
    var phase: DownloadAppPhase { DownloadAppPhase(isActive: active, revision: revision) }
}

private struct ExistingDownloadPipeline {
    let coordinator: DownloadCoordinator
    let transport: URLSessionDownloadTransport
    let activity: DownloadAppActivity
    /// Wie der vorherige Lauf endete — entscheidet, ob sein Ereignisstrom erneuert werden darf
    /// (B-719). `nil` heißt: Es gab noch keinen.
    let previousOutcome: DownloadRunOutcome?
}

/// Der Ladehelfer lieferte keinen Container (verweigert oder gescheitert) — B-897.
private struct DownloadContainerUnavailable: Error {}

private struct PublishedDownloadPipeline {
    let pending: [DownloadSessionPool: @Sendable () -> Void]
    let waiters: [CheckedContinuation<DownloadCoordinator?, Never>]
    let activity: DownloadAppActivity
}

/// Die Komposition der Download-Funktion im App-Target (B-624-Neuentwurf, PR 3).
/// **Genau eine Instanz je Prozess.** Zwei Instanzen bedeuteten zwei Sitzungen mit derselben
/// Kennung, und das ist undefiniertes Verhalten — deshalb ein Singleton statt einer Fabrik.
/// Der Dienst ist zugleich der einzige UI-Einstieg zum Coordinator: Er entscheidet nichts über
/// Downloads, sondern baut die Pipeline, hält sie am Leben und drückt Netzänderungen hinein.
final class DownloadService: @unchecked Sendable {
    static let shared = DownloadService()

    @MainActor static let liveProgress = DownloadLiveProgress()
    @MainActor static let migrationPresentation = DownloadMigrationPresentation()

    struct State {
        var coordinator: DownloadCoordinator?
        var transport: URLSessionDownloadTransport?
        var pipeline: (runID: UUID, task: Task<Void, Never>)?
        var monitor: NWPathMonitor?
        var pendingCompletions: [DownloadSessionPool: @Sendable () -> Void] = [:]
        var readyWaiters: [CheckedContinuation<DownloadCoordinator?, Never>] = []
        var appActivity = DownloadAppActivity()
        /// Wie oft dieser Prozess einen beendeten Lauf schon von sich aus neu angestoßen hat
        /// (B-719). Gedeckelt, siehe `pipelineStopped`; zurückgesetzt, sobald die App wieder aktiv
        /// wird — dann ist ein frischer Anlauf durch eine echte Nutzerabsicht gerechtfertigt.
        var unpromptedRestarts = 0
        /// Höchstens ein ausstehender Wiederanlauf gleichzeitig.
        var restartTask: Task<Void, Never>?
        /// Wie der zuletzt beendete Lauf ausging (B-719). Der Wiederanlauf liest daran ab, ob der
        /// Ereignisstrom noch ungelesenen Inhalt trägt und deshalb überleben muss.
        var lastRunOutcome: DownloadRunOutcome?
        /// B-860: Der Adapter zum Geräteabgleich wurde für diesen Koordinator verdrahtet.
        var presenceAdapterStarted = false
    }

    let state = OSAllocatedUnfairLock(initialState: State())
    /// **Die Netzlage als Quelle** (B-719). Der Pfadmonitor schreibt sie nieder, der Koordinator
    /// liest sie beim Entscheiden. Sie liegt bewusst neben `state` und überlebt einen
    /// Pipeline-Neuaufbau: Die Nummern zählen prozessweit weiter, während ein frischer Koordinator
    /// bei null anfängt und die erste Beobachtung nach seinem Start deshalb immer annimmt.
    let networkObservations = DownloadNetworkObservationBox()
    private init() {}

    /// Vorschaubilder liegen bewusst neben der Pipeline (B-677): Ein fehlgeschlagenes Bild darf
    /// nie einen fertigen Film gefährden. Die Ablage gehört deshalb der App-Schicht.
    let artworkStore = DownloadArtworkStore(root: DownloadService.downloadsRoot)
    let retryDiagnostics = DownloadRetryDiagnostics(store: FileDownloadRetryTraceStore(
        fileURL: FileDownloadRetryTraceStore.fileURL(in: DownloadService.downloadsRoot)
    ))
    /// B-728: nicht mehr `private` — der App-Reset braucht diese Wurzel als Löschziel
    /// (`DirectoryTreeReset`). App-Target-Sichtbarkeit reicht, die Komposition ist iOS-seitig.
    static let downloadsRoot: URL =
        URL.applicationSupportDirectory.appending(path: "Downloads", directoryHint: .isDirectory)

    /// Baut die Pipeline **immer nur einmal gleichzeitig** — nicht einmal für immer.
    /// Beide Wege führen hierher: der normale Vordergrundstart und der System-Relaunch für die
    /// Hintergrund-Vollzugsmeldung; letzterer erreicht keinen SwiftUI-View-Baum.
    /// **Der Merker wird abgeräumt, sobald der Aufbau endet**. Zuvor blieb der
    /// beendete Aufbau als Wert stehen und jeder spätere Anlass bekam ihn zurück: Endete `start()`
    /// vorzeitig, baute im selben Prozess niemand mehr auf. Gehaltene Vollzugsmeldungen blieben
    /// unquittiert, Downloads liefen nicht mehr an — Stillstand bis zum nächsten Kaltstart.
    ///
    /// **B-897:** Der Erstaufbau lädt den Container nur über `loadContainerUnlessResetPending` —
    /// liegt ein Reset-Zettel, der im Vordergrund eine Entscheidung verlangt, entsteht nichts.
    ///
    /// „Einmal gleichzeitig" statt „einmal überhaupt" ist der ganze Unterschied — und die
    /// Doppel-Instanz-Grenze bleibt gewahrt, weil ein zweiter Anlauf den **bestehenden** Transport
    /// weiterverwendet (siehe `runPipeline(runID:)`).
    func ensureStarted() {
        state.withLock { state in
            startPipelineIfNeeded(state: &state)
        }
    }

    /// **Meldet dem Koordinator, ob die App im Vordergrund ist** (B-684).
    ///
    /// Ein Auftrag aus dem Hintergrund (nicht: „ohne Fokus", Grenze in `IPTVPlayeriOSApp`) gilt
    /// als aufschiebbar; beim Zurückkommen holt der Koordinator ihn nach. Vor dem Aufbau hält
    /// der Dienst den jüngsten Pegel; die Nummer steigt nur bei geänderter gemappter Lage, damit
    /// `.inactive` keine Hintergrund-Epoche eröffnet.
    func setAppActive(_ active: Bool) {
        let activation = state.withLock { state -> DownloadActivation? in
            guard state.appActivity.active != active else { return nil }
            state.appActivity.revision &+= 1
            state.appActivity.active = active
            // **Der Deckel gilt je Ruhephase, nicht je Prozess** (B-719): Wer die App wieder in den
            // Vordergrund holt, liefert den echten Anlass, den die unaufgeforderten Anläufe nur
            // ersetzen sollten. Ohne diesen Rücksetzer bliebe ein Gerät, das seine drei Versuche
            // nachts verbraucht hat, für den Rest des Prozesses ohne Selbstheilung.
            //
            // **Und der Rücksetzer allein genügt nicht**: Ein zurückgesetztes Budget
            // baut nichts auf. Der Wurzel-`.task` in `IPTVPlayeriOSApp` läuft beim Erscheinen der
            // View, nicht bei jedem Vordergrundwechsel — nach verbrauchtem Budget stünden die
            // Zeilen also weiter, bis zufällig eine andere Absicht den Koordinator anfordert.
            // Genau die Erholung, die der Absatz darüber verspricht, wird deshalb hier auch
            // ausgelöst.
            var resumesExhaustedPipeline = false
            if active {
                resumesExhaustedPipeline = state.unpromptedRestarts > 0 && state.pipeline == nil
                state.unpromptedRestarts = 0
            }
            return DownloadActivation(
                coordinator: state.coordinator,
                activity: state.appActivity,
                resumesExhaustedPipeline: resumesExhaustedPipeline
            )
        }
        guard let activation else { return }
        // Außerhalb der Sperre: `ensureStarted` nimmt dieselbe, nicht wiedereintrittsfähige Sperre.
        if activation.resumesExhaustedPipeline { ensureStarted() }
        guard let coordinator = activation.coordinator else { return }
        Task {
            await coordinator.setAppActive(
                activation.activity.active, revision: activation.activity.revision
            )
        }
    }

    func startPipelineIfNeeded(state: inout State) {
        guard state.pipeline == nil else { return }
        let runID = UUID()
        state.pipeline = (runID, Task { [weak self] in await self?.runPipeline(runID: runID) })
    }

    private func runPipeline(runID: UUID) async {
        if let existing = state.withLock({ state -> ExistingDownloadPipeline? in
            guard let coordinator = state.coordinator, let transport = state.transport else {
                return nil
            }
            return ExistingDownloadPipeline(
                coordinator: coordinator, transport: transport, activity: state.appActivity,
                previousOutcome: state.lastRunOutcome
            )
        }) {
            // **Der Strom überlebt genau einen Fall** (B-719): Endete der Vorlauf am
            // Startabgleich, hat er nie aus ihm gelesen — und was ungelesen darin liegt, wäre nach
            // einem `prepareForNewPipeline` verloren. Nachgereicht werden nur Sitzungs-Schlussmarker;
            // ein gepuffertes `transferFailed` fiele aus, und seine Zeile bliebe als „unterbrochen"
            // auf einem Beweis sitzen, den niemand mehr liefert.
            //
            // In jedem anderen Fall MUSS erneuert werden: Der Vorlauf hat bereits gelesen, und ein
            // zweiter Konsument auf demselben Strom ist ausdrücklich verboten.
            if existing.previousOutcome != .stoppedBeforeConsumingEvents {
                existing.transport.prepareForNewPipeline()
            }
            await existing.coordinator.setAppActive(
                existing.activity.active, revision: existing.activity.revision
            )
            let waiters = state.withLock { state -> [CheckedContinuation<DownloadCoordinator?, Never>] in
                let waiters = state.readyWaiters
                state.readyWaiters = []
                return waiters
            }
            for waiter in waiters { waiter.resume(returning: existing.coordinator) }
            await existing.coordinator.run(
                onStopped: { [weak self] outcome in
                    self?.pipelineStopped(runID: runID, outcome: outcome)
                }
            )
            return
        }
        await startInitialPipeline(runID: runID)
    }

    private func startInitialPipeline(runID: UUID) async {
        // B-897: Das Reset-Tor sitzt im Ladehelfer — auch der Weg ohne Oberfläche fragt den Zettel.
        guard case .loaded(let container) = await loadContainerUnlessResetPending() else {
            await abandonInitialStart(runID: runID)
            return
        }
        let root = Self.downloadsRoot
        let fileStore = DownloadFileStore(root: root)
        // **Der Transport wird je Prozess genau einmal gebaut.** Ein zweiter Anlauf übernimmt den
        // bestehenden und lässt sich nur eine frische Meldetür geben: Zwei Hintergrund-Sitzungen
        // mit derselben Kennung wären undefiniertes Verhalten, und die laufenden Systemaufträge
        // sollen von einem Neuaufbau ohnehin nichts merken.
        let transport = prepareTransport(fileStore: fileStore)
        do {
            try await migrateStorage(container: container, transport: transport, root: root)
        } catch {
            await abandonInitialStart(runID: runID)
            await MainActor.run {
                Self.migrationPresentation.phase = .failed(.migration)
            }
            return
        }
        // Der geteilte Resolver gehört dem Main-Actor; er wird von dort geholt und danach nur
        // noch als `Sendable`-Naht weitergereicht.
        let resolver = await MainActor.run { PlayerSessionModel.sharedResolver }
        let coordinator = DownloadCoordinator(
            registry: DownloadRegistry(modelContainer: container),
            fileStore: fileStore,
            transport: transport,
            // Die bestehende geteilte Instanz: Ein Download-Refetch und ein Player-Refetch
            // derselben Quelle koaleszieren im Aktor — gewollt, weil viele Anbieter nur eine
            // Verbindung zulassen (B-209-Muster).
            resolver: resolver,
            sources: SourceRepository(modelContainer: container), connectionLimits: Self.makeConnectionLimits(container: container),
            // Der Heilweg aus B-676: Die Vorauflösung braucht dieselbe Client-Kennung wie die
            // Hintergrund-Sitzungen, sonst fragt sie etwas anderes als der Transfer danach (B-654).
            redirects: URLSessionRedirectProbe(),
            // Die Lage an der Quelle statt als zugestellter Pegel (B-684) — siehe `DownloadAppPhase`.
            appPhase: { [state] in state.withLock { $0.appActivity.phase } },
            // Dieselbe Bauart für die Netzlage (B-719): Der Monitor schreibt hier nur nieder, der
            // Koordinator liest beim Entscheiden. Klasse und Nummer kommen als ein Zugriff — zwei
            // Einzelablesungen ergäben ein Paar, das zu keiner der beiden Beobachtungen gehört.
            networkClass: networkObservations.query,
            // B-678: Der Balken wird von hier gespeist; die Datenbank schreibt nur noch grob mit.
            progressSink: await MainActor.run { Self.liveProgress },
            retryDiagnostics: retryDiagnostics,
            clientName: AppClientIdentity.name,
            clientVersion: AppClientIdentity.version
        )
        let published = await publish(coordinator: coordinator, transport: transport)
        await coordinator.setAppActive(
            published.activity.active, revision: published.activity.revision
        )
        for waiter in published.waiters { waiter.resume(returning: coordinator) }
        for (pool, handler) in published.pending {
            transport.storeBackgroundCompletion(pool: pool, handler: handler)
        }

        startNetworkMonitor(coordinator: coordinator)
        // B-860: Eigener Download → Präsenz und Fremdbelegung → Koordinator (siehe `+Presence`).
        startPresenceAdapter(coordinator: coordinator)
        // Unstrukturiert und prozesslang, mit begründetem Lifecycle: Es gibt keinen
        // strukturierten Eigentümer, der einen Hintergrund-Relaunch überlebt. Die Ownership liegt
        // dokumentiert hier beim Singleton.
        await coordinator.run(onStopped: { [weak self] outcome in
            self?.pipelineStopped(runID: runID, outcome: outcome)
        })
    }

    private func prepareTransport(fileStore: DownloadFileStore) -> URLSessionDownloadTransport {
        // B-897: Prüfen und Bauen in EINEM Sperrabschnitt — seit auch der Reset-Abbruch einen
        // Transport bauen darf (`cancelAllBackgroundTransfers`), entstünden sonst zwei Sitzungen
        // mit derselben Kennung.
        let (transport, existed) = state.withLock { state -> (URLSessionDownloadTransport, Bool) in
            if let existing = state.transport { return (existing, true) }
            let created = URLSessionDownloadTransport(fileStore: fileStore)
            state.transport = created
            return (created, false)
        }
        if existed { transport.prepareForNewPipeline() }
        return transport
    }

    private func migrateStorage(
        container: ModelContainer,
        transport: URLSessionDownloadTransport,
        root: URL
    ) async throws {
        let migration = try await DownloadStorageMigrator(modelContainer: container).run(
            cancelLegacyTasks: { await transport.cancelAllLegacyTasks() },
            removeDownloadArtifacts: { try DownloadArtifactReset(root: root).removeAll() }
        )
        await MainActor.run {
            Self.migrationPresentation.phase = migration.noticePending ? .notice : .ready
        }
    }

    func retryMigration() {
        Task { [weak self] in
            let operation = await MainActor.run {
                let operation = Self.migrationPresentation.phase.retryOperation ?? .migration
                Self.migrationPresentation.phase = .running
                return operation
            }
            switch operation {
            case .migration:
                self?.ensureStarted()
            case .noticeAcknowledgement:
                await self?.acknowledgeMigrationNoticeNow()
            }
        }
    }

    func acknowledgeMigrationNotice() {
        Task { [weak self] in
            await MainActor.run { Self.migrationPresentation.phase = .running }
            await self?.acknowledgeMigrationNoticeNow()
        }
    }

    private func acknowledgeMigrationNoticeNow() async {
        do {
            // B-897: Bei liegendem Zettel bleibt die Quittung wiederholbar, statt die Datenbank zu öffnen.
            guard case .loaded(let container) = await loadContainerUnlessResetPending() else {
                throw DownloadContainerUnavailable()
            }
            try await DownloadStorageMigrator(modelContainer: container).acknowledgeNotice()
            await MainActor.run { Self.migrationPresentation.phase = .ready }
        } catch {
            await MainActor.run {
                Self.migrationPresentation.phase = .failed(.noticeAcknowledgement)
            }
        }
    }

    /// B-859: Schutz (Sperre, Wache, Abbruch-Erkennung) nur bei gelesener Verbindungsgrenze 1.
    private static func makeConnectionLimits(container: ModelContainer) -> ConnectionLimitResolver {
        ConnectionLimitResolver(
            modelContainer: container, store: SourceCredentialStore.live(), transport: .live
        )
    }

    private func publish(
        coordinator: DownloadCoordinator, transport: URLSessionDownloadTransport
    ) async -> PublishedDownloadPipeline {
        await retryDiagnostics.replayPersistedTraces()
        return state.withLock { state in
            state.transport = transport
            state.coordinator = coordinator
            let pending = state.pendingCompletions
            state.pendingCompletions = [:]
            let waiters = state.readyWaiters
            state.readyWaiters = []
            return PublishedDownloadPipeline(
                pending: pending, waiters: waiters, activity: state.appActivity
            )
        }
    }
}

/// **Die Netzlage als eigener Abschnitt** — sie ist die einzige Naht des Dienstes, die nicht die
/// Pipeline aufbaut, sondern nur beobachtet und weiterreicht.
extension DownloadService {

    /// `isConstrained` bleibt bewusst außen vor: Der Datensparmodus ist eine Bitte des Nutzers,
    /// keine teure Verbindung — ihn wie Mobilfunk zu behandeln hielte Downloads im WLAN an.
    private func startNetworkMonitor(coordinator: DownloadCoordinator) {
        let monitor = NWPathMonitor()
        let pathDiagnostics = DownloadPathDiagnostics()
        monitor.pathUpdateHandler = { path in
            let networkClass: DownloadNetworkClass = if path.status != .satisfied {
                .offline
            } else if path.isExpensive {
                .expensive
            } else {
                .unrestricted
            }
            // **Die Ableitung bleibt unverändert; nur ihre Eingabe wird sichtbar** (B-683). Am
            // 2026-08-08 stand `unrestricted` im Protokoll, während das Gerät über 5G lief — aus
            // der Klasse allein ist nicht zu erkennen, ob das System etwas anderes meldet als die
            // Statusleiste oder ob die Ableitung danebenliegt. Die Unterdrückung unveränderter
            // Meldungen sitzt im Paket, nicht hier.
            pathDiagnostics.observe(
                DownloadPathFacts(
                    satisfied: path.status == .satisfied,
                    expensive: path.isExpensive,
                    constrained: path.isConstrained,
                    cellular: path.usesInterfaceType(.cellular),
                    wifi: path.usesInterfaceType(.wifi),
                    wired: path.usesInterfaceType(.wiredEthernet),
                    other: path.usesInterfaceType(.other)
                ),
                derived: networkClass
            )
            // **Erst niederschreiben, dann anstoßen** (B-719). Die Nummer
            // entsteht hier, weil dieser Rückruf auf einer seriellen Reihe läuft — nur an dieser
            // Stelle steht die Reihenfolge der Beobachtungen überhaupt fest.
            //
            // Der Task trägt bewusst **keinen Wert** mehr. Er sagt nur „es gibt etwas Neues"; was
            // gilt, liest der Koordinator beim Entscheiden selbst aus dieser Box. Vorher fuhr der
            // Wert mit, und eine Meldung „immer noch WLAN", die vor dem Wechsel erzeugt wurde und
            // nach dem Transportfehler ankam, widerlegte den Nachzügler-Merker — die Zeile blieb
            // dauerhaft „Fehlgeschlagen". Begründung bei `DownloadCoordinator.refreshNetworkClass`.
            self.networkObservations.record(networkClass)
            Task { await coordinator.refreshNetworkClass() }
        }
        monitor.start(queue: DispatchQueue(label: "de.lokalwerk.iptv.downloads.path"))
        state.withLock { $0.monitor = monitor }
    }
}

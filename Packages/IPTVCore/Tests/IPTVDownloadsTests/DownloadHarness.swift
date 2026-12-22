import Foundation
import IPTVModels
import Testing
@testable import IPTVSync
@testable import IPTVDownloads

// MARK: - Aufbau

/// Alles, was ein Coordinator-Test braucht — an einer Stelle, damit die Tests von ihrem
/// Gegenstand handeln statt von ihrer Verkabelung.
struct DownloadHarness {
    let root: URL
    /// Die Store-Datei — nur gesetzt, wenn dieser Aufbau einen echten Kaltstart tragen soll.
    let storeURL: URL?
    let registry: DownloadRegistry
    let fileStore: any DownloadFileStoring
    let transport: DownloadTransportFake
    let resolver: ResolverFake
    let sources: SourceProviderFake
    let deadlines: DeadlineSchedulerFake
    /// Der Wecker der Zugangs-Wache (B-859), getrennt von `deadlines`: So behalten die vielen
    /// Fristen-Tests ihre Zählung, und nur die Wachen-Tests sehen diesen Wecker. Nur der
    /// Hauptaufbau reicht ihn dem Koordinator herein — und nur mit `contentionWatch: true`; ohne
    /// diese Zusage bleibt die Wache aus, und die älteren Fristen-Suiten sehen das Verhalten vor B-859.
    let contentionDeadlines: DeadlineSchedulerFake
    let redirects: RedirectProbeFake
    let synthesizer: AddressSynthesizerFake
    let progress: ProgressSinkSpy
    /// Die App-Lage als **Quelle** — produktiv der sperrgeschuetzte Zustand des Dienstes (B-684).
    /// Sie steht bewusst neben dem zugestellten Pegel im Koordinator: Genau ihr Auseinanderlaufen
    /// ist der Fall, den die Start-Pipeline richtig einordnen muss.
    let appPhase: DownloadAppPhaseSourceFake
    /// Die Netzlage als **Quelle** (B-719). Produktiv die Box, die der Pfadmonitor beschreibt und
    /// der Koordinator beim Entscheiden liest. Ein Test, der die Meldungsordnung prueft, setzt sie
    /// und stoesst danach `refreshNetworkClass()` an — genau in dieser Reihenfolge.
    let networkSource: DownloadNetworkObservationBox
    /// Die stellbare Uhr — nur die Haltbarkeit des Nachzuegler-Merkers haengt an ihr (B-719).
    let clock: DownloadTestClock
    let coordinator: DownloadCoordinator
    /// B-859: Skript für die Verbindungsgrenze je Quelle; ohne Eintrag gilt „Grenze 1, eigenes Konto".
    let limits = ConnectionLimitProviderFake()

    /// `persistentStore: true` legt den Store als Datei an, damit ein späterer `coldStartOf`
    /// wirklich neu öffnen kann. Vorgabe bleibt der schnellere Arbeitsspeicher-Store.
    init(
        persistentStore: Bool = false,
        contentionWatch: Bool = false,
        fileStore override: ((DownloadFileStore) -> any DownloadFileStoring)? = nil,
        retryDiagnostics: DownloadRetryDiagnostics? = nil,
        // B-860: Die Wanduhr, aus der die gemeldete Startzeit des eigenen Transfers stammt.
        wallClock: (@Sendable () -> Date)? = nil
    ) throws {
        root = try makeTemporaryDirectory()
        let real = DownloadFileStore(root: root)
        fileStore = override?(real) ?? real
        let store = persistentStore ? root.appending(path: "downloads.store") : nil
        storeURL = store
        let reg = DownloadRegistry(
            modelContainer: try store.map { try makeDownloadContainer(at: $0) }
                ?? makeDownloadContainer()
        )
        registry = reg
        transport = DownloadTransportFake()
        resolver = ResolverFake()
        sources = SourceProviderFake()
        deadlines = DeadlineSchedulerFake()
        let contention = DeadlineSchedulerFake()
        contentionDeadlines = contention
        redirects = RedirectProbeFake()
        synthesizer = AddressSynthesizerFake()
        progress = ProgressSinkSpy()
        let phase = DownloadAppPhaseSourceFake()
        appPhase = phase
        let network = DownloadNetworkObservationBox()
        networkSource = network
        let uhr = DownloadTestClock()
        clock = uhr
        coordinator = DownloadCoordinator(
            registry: registry, fileStore: fileStore, transport: transport,
            resolver: resolver, sources: sources, connectionLimits: limits, deadlines: deadlines,
            redirects: redirects, synthesizer: synthesizer,
            appPhase: { phase.current() }, networkClass: network.query,
            contentionDeadlines: contentionWatch ? contention : nil, now: uhr.now,
            wallClock: wallClock,
            // Der interne Aufbau, weil nur er die stellbare Uhr nimmt; die Loeschnaht ist
            // dieselbe, die der oeffentliche Initialisierer selbst verdrahtet.
            removalRequest: { id in try await reg.requestRemoval(id: id) },
            progressSink: progress, retryDiagnostics: retryDiagnostics
        )
    }

    /// **Ein echter zweiter Prozesslauf auf derselben Store-Datei und Ablage** (B-684/B-699).
    ///
    /// Alles, was einen Kaltstart überlebt, wird übernommen: die gespeicherten Zeilen und die
    /// Dateien. Alles, was im Prozess lebte, entsteht neu — allen voran der Transport, dessen
    /// Auftragsliste der Test dann so setzt, wie das System sie nach dem Neustart vorfände.
    /// Dafür entstehen ein frischer Container und eine frische Registry auf derselben Store-Datei.
    ///
    /// Der Unterschied zu `reusing:` ist der ganze Zweck: Dort lebt der SwiftData-Kontext weiter,
    /// und eine Änderung, die nie gespeichert wurde, wäre trotzdem sichtbar. Hier wird der Store
    /// wirklich neu geöffnet — nur was auf der Platte steht, kommt zurück. Genau das braucht eine
    /// Zusicherung, die „auch über einen Neustart hinweg" behauptet.
    ///
    /// Auch die Dateiablage entsteht neu: Ein zweiter Prozesslauf erbt keinen Dekorator, sondern
    /// findet dieselben Verzeichnisse vor.
    init(coldStartOf vorlauf: DownloadHarness) throws {
        let store = try #require(
            vorlauf.storeURL,
            "Ein Kaltstart braucht einen dateibasierten Store: DownloadHarness(persistentStore: true)."
        )
        root = vorlauf.root
        storeURL = store
        fileStore = DownloadFileStore(root: root)
        let reg = DownloadRegistry(modelContainer: try makeDownloadContainer(at: store))
        registry = reg
        transport = DownloadTransportFake()
        resolver = ResolverFake()
        sources = vorlauf.sources
        deadlines = DeadlineSchedulerFake()
        contentionDeadlines = DeadlineSchedulerFake()
        redirects = RedirectProbeFake()
        synthesizer = AddressSynthesizerFake()
        progress = ProgressSinkSpy()
        let phase = DownloadAppPhaseSourceFake()
        appPhase = phase
        let network = DownloadNetworkObservationBox()
        networkSource = network
        let uhr = DownloadTestClock()
        clock = uhr
        coordinator = DownloadCoordinator(
            registry: registry, fileStore: fileStore, transport: transport,
            resolver: resolver, sources: sources, deadlines: deadlines,
            redirects: redirects, synthesizer: synthesizer,
            appPhase: { phase.current() }, networkClass: network.query, now: uhr.now,
            // Der interne Aufbau, weil nur er die stellbare Uhr nimmt; die Loeschnaht ist
            // dieselbe, die der oeffentliche Initialisierer selbst verdrahtet.
            removalRequest: { id in try await reg.requestRemoval(id: id) },
            progressSink: progress
        )
    }

    /// **Ein zweiter Coordinator auf derselben Registry.** Bewusst KEIN Speicher-Kaltstart: Der
    /// SwiftData-Kontext lebt weiter. Für Lebenszyklus-Fragen ist das die richtige Auflösung; wer
    /// Dauerhaftigkeit belegen will, nimmt `coldStartOf:`.
    ///
    /// **Die Netzlage-Quelle wird geerbt** (B-719): Produktiv gehoert die Box dem Dienst und
    /// ueberlebt einen Pipeline-Neuaufbau; nur der Koordinator entsteht neu. Eine frische Box
    /// waere hier der Kaltstart, und den bildet `coldStartOf:` ab.
    init(reusing vorlauf: DownloadHarness) throws {
        root = vorlauf.root
        storeURL = vorlauf.storeURL
        fileStore = vorlauf.fileStore
        let reg = vorlauf.registry
        registry = reg
        transport = DownloadTransportFake()
        resolver = ResolverFake()
        sources = vorlauf.sources
        deadlines = DeadlineSchedulerFake()
        contentionDeadlines = DeadlineSchedulerFake()
        redirects = RedirectProbeFake()
        synthesizer = AddressSynthesizerFake()
        progress = ProgressSinkSpy()
        let phase = DownloadAppPhaseSourceFake()
        appPhase = phase
        let network = vorlauf.networkSource
        networkSource = network
        let uhr = vorlauf.clock
        clock = uhr
        coordinator = DownloadCoordinator(
            registry: registry, fileStore: fileStore, transport: transport,
            resolver: resolver, sources: sources, deadlines: deadlines,
            redirects: redirects, synthesizer: synthesizer,
            appPhase: { phase.current() }, networkClass: network.query, now: uhr.now,
            // Der interne Aufbau, weil nur er die stellbare Uhr nimmt; die Loeschnaht ist
            // dieselbe, die der oeffentliche Initialisierer selbst verdrahtet.
            removalRequest: { id in try await reg.requestRemoval(id: id) },
            progressSink: progress
        )
    }

    /// **Meldet die Lage der App wie die echte App-Grenze**: erst die Quelle, dann die Zustellung.
    ///
    /// Beide zusammen, weil sie produktiv auch zusammengehoeren — der Dienst setzt seinen Zustand
    /// unter der Sperre und stoesst die Zustellung an. Wer nur eines von beiden bewegen will,
    /// nimmt `appPhase.set(active:)` und laesst die Zustellung aus; genau so entsteht das Fenster
    /// zwischen Zustand und Zustellung.
    func setAppActive(_ active: Bool, on target: DownloadCoordinator? = nil) async {
        appPhase.set(active: active)
        let phase = appPhase.current()
        await (target ?? coordinator).setAppActive(active, revision: phase.revision)
    }

    /// **Ein Koordinator auf derselben Verkabelung, aber mit gestelltem Korrektur-Schreibweg.**
    ///
    /// Die Netzwechsel-Korrektur ist kein terminales Systemereignis; dass ihr Fehlschlag nichts
    /// sperrt, laesst sich nur an einem fehlbaren Schreibschritt belegen (B-719). Die
    /// Naht ist dieselbe Bauart wie die vorhandene fuer den finalen Loeschschritt.
    func coordinator(
        failureCorrection: @escaping DownloadCoordinator.FailureCorrectionOperation
    ) -> DownloadCoordinator {
        let reg = registry
        let phase = appPhase
        return DownloadCoordinator(
            registry: reg, fileStore: fileStore, transport: transport,
            resolver: resolver, sources: sources, deadlines: deadlines,
            redirects: redirects, synthesizer: synthesizer,
            appPhase: { phase.current() }, networkClass: networkSource.query,
            now: clock.now, failureCorrection: failureCorrection,
            removalRequest: { id in try await reg.requestRemoval(id: id) },
            progressSink: progress
        )
    }

    /// **Meldet die Netzlage wie die echte App-Grenze**: erst niederschreiben, dann anstoßen.
    ///
    /// Wer nur eines von beiden bewegen will, nimmt `networkSource.record(_:)` bzw.
    /// `coordinator.refreshNetworkClass()` einzeln — genau daraus bestehen die Rennen um die
    /// Meldungsordnung (B-719).
    func observeNetworkClass(
        _ networkClass: DownloadNetworkClass, on target: DownloadCoordinator? = nil
    ) async {
        networkSource.record(networkClass)
        await (target ?? coordinator).refreshNetworkClass()
    }

    /// **Bringt eine mobilfunk-freigegebene Zeile bis in den laufenden Transfer** und gibt sie
    /// samt Versuchskennung zurück — der gemeinsame Ausgangspunkt der Netzwechsel-Tests.
    ///
    /// `allowsCellular: true` ist fest, weil diese Fälle den teuren Pfad brauchen. Eine Zeile
    /// ohne Mobilfunk-Freigabe dürfte dort gar nicht erst starten — dann prüfte der Test die
    /// Netzfreigabe statt des Netzwechsels. Andere Suiten behalten ihre eigenen Starter.
    func startCellularDownload(
        on networkClass: DownloadNetworkClass
    ) async throws -> (row: DownloadSnapshot, attempt: UUID) {
        // Ein Download beginnt im Vordergrund. Die Stillstandsfristen urteilen seit B-920 nur
        // über ein Fenster, das die App durchgehend aktiv gesehen hat.
        await setAppActive(true)
        let row = try await enqueue(allowsCellular: true)
        await coordinator.networkClassChanged(networkClass)
        await coordinator.schedulePass()
        var attemptID: UUID?
        await waitUntil("Download startet") {
            guard let snapshot = try? await self.snapshot(row.id),
                  snapshot.status == .downloading else { return false }
            attemptID = snapshot.currentAttemptID
            return true
        }
        return (row, try #require(attemptID))
    }

    /// Legt eine wartende Zeile an, deren Quelle der Provider kennt.
    @discardableResult
    func enqueue(
        streamID: String = "movie-1",
        sourceID: UUID = UUID(),
        allowsCellular: Bool = false,
        containerExtension: String? = "mp4"
    ) async throws -> DownloadSnapshot {
        await sources.register(sourceID)
        return try await registry.enqueue(
            streamID: streamID, sourceID: sourceID, kind: .vod, displayTitle: "Film",
            containerExtension: containerExtension, allowsCellular: allowsCellular
        )
    }

    /// Legt eine Datei in die Zwischenablage — das, was der Transport synchron getan hätte.
    func stage(_ attemptID: UUID, byteCount: Int = 4_000) throws {
        let incoming = root.appending(path: "incoming-\(UUID().uuidString)")
        try Data((0..<byteCount).map { UInt8($0 % 251) }).write(to: incoming)
        try fileStore.stage(from: incoming, attemptID: attemptID)
    }

    /// Wartet, bis `run()` seinen **eigenen** Startdurchlauf hinter sich hat (B-983).
    ///
    /// `run()` stößt nach dem Startabgleich selbst einen Durchlauf an, nebenläufig zum Test. Hat er die
    /// gesperrten Quellen schon gelesen, bevor der Test seine Zeile anlegt, beansprucht er sie mit diesem
    /// veralteten Stand. Die App fängt das vor `transport.begin` ab und parkt die Zeile; ein Test über die
    /// Auswahl im Claim prüfte dann aber einen anderen Weg. Die Quittung kommt erst nach dem Startdurchlauf.
    func awaitStartupPass(sourceLocation: SourceLocation = #_sourceLocation) async {
        transport.emit(.backgroundEventsFinished(pool: .allowsCellular))
        await waitUntil("Der Startdurchlauf ist durch", sourceLocation: sourceLocation) {
            await transport.calls.contains(.acknowledge(.allowsCellular))
        }
    }

    func snapshot(_ id: UUID) async throws -> DownloadSnapshot? {
        try await registry.download(id: id)
    }

    /// Fährt eine Zeile über die eine Tür bis in den Zustand „auf dem teuren Pfad zurückgestellt"
    /// (B-676 PR A) — ohne Coordinator, damit die Prüfung der Auswahlregel von der Überwachung
    /// unabhängig bleibt.
    func stallOnCellular(_ id: UUID) async throws {
        let attemptID = UUID()
        _ = try await registry.apply(.claimed(attemptID: attemptID), to: id)
        _ = try await registry.apply(
            .taskStarted(attemptID: attemptID, expectedByteCount: nil), to: id
        )
        _ = try await registry.apply(.firstByteDeadlineExpired(attemptID: attemptID, confirmsStall: true), to: id)
        _ = try await registry.apply(.taskCancelled(attemptID: attemptID), to: id)
    }

    /// **Die Invariante der Fehlerklasse, als Prüfung statt als Einzelfall.**
    ///
    /// Nach Abklingen aller Arbeit darf keine Zeile in einem belegenden Zustand zurückbleiben,
    /// ohne dass ein lebender Systemauftrag sie je beenden könnte. Genau das war wiederholt der
    /// Schaden: Die Zeile wartete auf eine Meldung, die niemand versprochen hatte, und
    /// hielt dabei den einzigen Transfer-Platz besetzt.
    ///
    /// Der Wert dieser Prüfung liegt darin, dass sie **künftige** Ausstiege derselben Klasse
    /// aufdeckt, statt die bekannten fünf nachzustellen. Sie gehört ans Ende jedes Tests, der den
    /// Coordinator zur Ruhe kommen lässt.
    func expectNoStalledOccupiedRows(
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let alive = await transport.aliveAttemptIDs()
        let liveIDs = Set(alive.values.joined())
        for row in try await registry.all() {
            guard DownloadTransition.settlementAuthority(for: row.status) == .liveTask
                    || row.status == .removing || row.status == .cancelling else { continue }
            guard let attemptID = row.currentAttemptID, liveIDs.contains(attemptID) else {
                Issue.record(
                    """
                    Zeile \(row.displayTitle) steht in \(row.status.rawValue) und belegt den \
                    Transfer-Platz, aber kein lebender Auftrag kann sie je beenden.
                    """,
                    sourceLocation: sourceLocation
                )
                continue
            }
        }
    }
}

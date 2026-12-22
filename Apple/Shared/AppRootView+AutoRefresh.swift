import Foundation
import SwiftData
import SwiftUI
import Synchronization
import IPTVModels
import IPTVProviders
import IPTVSync

private let autoRefreshLogger = Log.autoRefresh

/// B-773/B-774: Kaltstart und Rückkehr in den Vordergrund als zweiter Auslöser des Entscheiders
/// aus `SourceSwitchCoordinator+AutoRefresh.swift` — der Wechsel-Auslöser sitzt dort direkt am
/// Koordinator, dieser hier braucht zusätzlich `scenePhase` und die Quellenliste, die nur
/// `AppRootView` beisammen hat. Eigene Datei aus demselben Grund wie
/// `AppRootView+PlaylistResume.swift`: Der Baum existiert erst nach der Reset-Freigabe, und die
/// Datei hält `AppRootView.swift` unter der SwiftLint-Zeilengrenze.
extension AppRootView {
    /// B-773/B-774: Kaltstart und Rückkehr in den Vordergrund sind hier EIN Auslöser
    /// (Entscheidung d) — `isActive` unterscheidet nur, ob überhaupt geprüft werden darf.
    struct AutoRefreshTriggerID: Equatable {
        let committedSourceID: UUID?
        let isActive: Bool
        let sourceIDs: [UUID]
        /// Startbild, Onboarding und Reset-Vollbild sperren den Baum — sobald er wieder bedienbar
        /// ist, wird neu geprüft.
        let isTreeEnabled: Bool
        /// Die Startseite der aktiven Quelle steht (`SourceSwitchCoordinator.preparedHomeSourceID`).
        let isHomePrepared: Bool
    }

    /// Ob die Startseite dieser Quelle in diesem Prozess schon fertig aufgebaut gemeldet hat.
    func isHomePrepared(for committedSourceID: UUID?) -> Bool {
        RefreshOfferGate.isHomePrepared(
            preparedHomeSourceID: sourceSwitchCoordinator.preparedHomeSourceID,
            committedSourceID: committedSourceID,
            isHomeVisible: ContentSectionVisibility.isVisible(.home)
        )
    }

    /// B-773/B-774: die Guards aus Plan §3.3 — kein Vollbild steht, es gibt eine aktive Quelle,
    /// und (nur tvOS) kein anstehender Bühne-Klick (Entscheidung g): Ein schnellerer Start-Check
    /// dürfte den Link nicht stumm verschlucken, bevor `AppRouter` ihn konsumiert.
    ///
    /// **Erneut geprüft nach dem Lesen** (Kanalzahl, Zeitstempel, Netz — alles asynchron): Startet
    /// währenddessen ein Wechsel oder ein manueller Import, wäre eine jetzt noch angewandte
    /// Entscheidung auf einem überholten Stand. Dieselbe Vorsicht wie am Wechsel-Auslöser
    /// (`SourceSwitchCoordinator+Stages.swift`, dortiger `operationID`-Check) — hier ohne eigenen
    /// Generationszähler, weil `AutoRefreshFreshnessCheck.isStillValid` unten dieselbe Frage aus
    /// bereits vorhandenen, live gelesenen Werten beantwortet (Begründung dort).
    ///
    /// `committedSourceID`/`hasPendingTopShelfLink` kommen vom Aufrufer — bei beiden Auslösern
    /// (Vordergrund/Kaltstart UND, seit B-777, Nachholen nach Playerschluss) aus demselben
    /// `autoRefreshTriggerWatch(on:...)` unten. `committedSourceID` ist absichtlich eine
    /// Klammer statt eines einfachen Werts — Regression (PR #458): Ein Wert, der beim
    /// Funktionsaufruf einmalig ausgewertet wird, ist nach den `await`s unten genauso veraltet wie
    /// die erfasste `sourceID`. Der Aufruf `committedSourceID()` NACH den `await`s liest dagegen
    /// erneut aus dem `@AppStorage`-Speicher hinter `committedActiveSourceID` — live, unabhängig
    /// davon, wie alt die Kopie von `self` ist, die dieser Funktionsaufruf hält. Auf iOS ist
    /// `hasPendingTopShelfLink` immer `false` — den Bühne-Klick gibt es nur auf tvOS.
    func evaluateAutomaticRefreshIfNeeded(
        committedSourceID: () -> UUID?, hasPendingTopShelfLink: Bool
    ) async {
        // **Erst fragen, wenn die App auf Start geladen ist** (Gerätebefund 2026-10-13): Dieser
        // Baum existiert schon unter Startbild, Onboarding und Reset-Vollbild — ohne die beiden
        // Bedingungen erschien die Rückfrage dort, über einer fremden Fläche und unbedienbar.
        // Bei der Rückkehr in den Vordergrund sind beide längst erfüllt; die Frage kommt dann wie
        // bisher dort, wo der Nutzer gerade ist.
        guard isTreeEnabled, isHomePrepared(for: committedSourceID()) else { return }
        guard scenePhase == .active,
              !importFlowController.isPresented,
              !sourceSwitchCoordinator.isPresented,
              !hasPendingTopShelfLink else { return }
        guard let sourceID = committedSourceID(),
              let source = allSources.first(where: { $0.id == sourceID }) else { return }
        let snapshot = SourceSnapshot(copying: source)
        let evaluation = await sourceSwitchCoordinator.automaticRefreshPlan(
            source: snapshot, sourceID: sourceID, container: modelContext.container, trigger: .appForeground, evaluationContext: sourceSwitchWindowID
        )
        guard !importFlowController.isPresented, !sourceSwitchCoordinator.isPresented,
              AutoRefreshFreshnessCheck.isStillValid(
                  capturedSourceID: sourceID,
                  currentCommittedSourceID: committedSourceID(),
                  currentSourceIDs: allSources.map(\.id),
                  isCancelled: Task.isCancelled || !RestartingTaskRun.isCurrentRun
              ) else { return }
        sourceSwitchCoordinator.applyAutomaticRefreshEvaluation(evaluation, source: snapshot)
    }
}

/// Letzter Versuch der stillen Programm-Erneuerung je Quelle (B-858). Nur im Prozess: Er schützt den
/// Anbieter vor Wiederholungen, nach einem App-Neustart darf es wieder probiert werden.
@MainActor
private enum ProgrammeRefreshAttempts {
    static var lastAttempt: [UUID: Date] = [:]
}

extension AppRootView {
    /// B-634: der stille Aufräumlauf der Katalogdaten gelöschter Quellen. **B-905 PR 5c:** Bei offenem
    /// Freigabeschalter räumt der Abgleich (Schritt 1) denselben Bestand, und zwar genau einmal je Auslöser;
    /// geschlossen läuft dieser Aufräumlauf wie bisher.
    func removeCachesOfDeletedSourcesUnlessReconciled() async {
        guard !EPGCoordinatorEntry.gateIsOpen else { return }
        let cache = await ChannelCacheRepository.makeBackground(modelContainer: modelContext.container)
        try? await cache.removeCachesForDeletedSources()
    }

    /// B-858: Alles, was eine laufende stille Erneuerung beendet oder eine neue Prüfung auslöst.
    /// Die Aufgabe (`restartingTask`, B-985) bricht bei jeder Änderung ab, also auch beim Wechsel in den Hintergrund, beim
    /// Start eines Players, eines manuellen Imports, eines Quellenwechsels und einer Quellenlöschung (C24).
    struct ProgrammeRefreshTriggerID: Equatable {
        let committedSourceID: UUID?
        let sourceIDs: [UUID]
        let isActive: Bool
        let isTreeEnabled: Bool
        let isHomePrepared: Bool
        let isPlayerPresent: Bool
        let isImportPresented: Bool
        let isSourceSwitchPresented: Bool
    }

    /// Erneuert den Programmführer der aktiven Quelle ohne Oberfläche, wenn er fällig ist (B-858).
    /// Die Senderzeilen brauchen kein Signal: Eine Zeile ohne Sendung prüft jede Minute neu
    /// (`NowNextViewStore.expiration`).
    func refreshProgrammesIfDue(committedSourceID: UUID?) async {
        guard isTreeEnabled, isHomePrepared(for: committedSourceID), scenePhase == .active,
              !importFlowController.isPresented, !sourceSwitchCoordinator.isPresented,
              !PlayerPresenceTracker.shared.isPlayerPresent,
              let committedSourceID,
              let source = allSources.first(where: { $0.id == committedSourceID }) else { return }
        let snapshot = SourceSnapshot(copying: source)
        let cache = ChannelCacheRepository.make(modelContainer: modelContext.container)
        guard let state = try? await cache.programmeRefreshState(sourceID: snapshot.id),
              EPGRefreshPolicy.isDue(
                  lastRefreshAt: state.lastRefreshAt,
                  lastAttemptAt: ProgrammeRefreshAttempts.lastAttempt[snapshot.id],
                  now: .now
              ),
              EPGRefreshPolicy.mayDownload(on: await NetworkClassMonitor.shared.currentState()),
              // Auch ein überholter Lauf verbucht keinen Versuch und startet keinen Abruf (B-985).
              !Task.isCancelled, RestartingTaskRun.isCurrentRun else { return }
        ProgrammeRefreshAttempts.lastAttempt[snapshot.id] = .now
        do {
            let importer = SourceImporterFactory.live(cache: cache, transport: .unmeteredDownloads)
            let outcome = try await importer.refreshProgrammes(snapshot)
            autoRefreshLogger.info("Stille Programm-Erneuerung: \(String(describing: outcome), privacy: .public)")
        } catch is CancellationError {
            autoRefreshLogger.info("Stille Programm-Erneuerung: abgebrochen")
        } catch {
            autoRefreshLogger.error("Stille Programm-Erneuerung fehlgeschlagen: \(type(of: error), privacy: .public)")
        }
    }
}

typealias EPGReconcileTestScope = @MainActor (
    EPGReconcileTriggerID, @MainActor () async -> Void
) async -> Void

/// Die isolierten Anschlüsse des Hosted-Aufbaus. Cache und Adressspeicher werden nur gemeinsam eingesetzt.
struct EPGAutoRefreshSeams {
    let cache: ChannelCacheRepository
    let addressStore: any EPGAddressStoring
    let download: @Sendable (URL, Int, Bool) async throws -> URL
    let network: NetworkState
    var scopeReconcile: EPGReconcileTestScope?
}

/// **Die Einstiege der App in den Koordinator** (B-905 PR 5b/5c, Plan §23.4/§23.5): Auslöser und Aufräumen sind
/// Funktionen, keine View-Methoden — so lassen sie sich in gehosteten Tests über denselben Einstieg aufrufen, den die
/// Wurzelansicht benutzt. `cache`/`download` sind Test-Nähte; produktiv bleiben sie leer.
enum EPGCoordinatorEntry {
    /// Die **eine** Frage nach dem Freigabeschalter in dieser Datei für den Abgleich (Plan §23.5 Strukturbeleg 5).
    static var gateIsOpen: Bool { EPGSourcesReleaseGate.isOfferedInThisBuild }

    /// Der Koordinator dieses Containers (eine Instanz je Container, K-13). Der Anbieter-Abruf geht über den
    /// `SourceImporter`; der Zugangsspeicher der Playlists trägt den Apple-TV-Nachzug.
    static func coordinator(
        container: ModelContainer, cache: ChannelCacheRepository? = nil,
        download: (@Sendable (URL, Int, Bool) async throws -> URL)? = nil
    ) -> EPGRefreshCoordinator {
        let cache = cache ?? ChannelCacheRepository.make(modelContainer: container)
        return EPGRefreshCoordinator.shared(
            container: container,
            dependencies: .live(
                container: container, cache: cache, credentials: SourceCredentialStore.live(), download: download,
                refreshProvider: { playlist, allowsExpensiveNetwork in
                    let context = ModelContext(container)
                    guard let source = try context.fetch(
                        FetchDescriptor<Source>(predicate: #Predicate { $0.id == playlist })
                    ).first else { return .superseded }
                    let transport: HTTPTransport = allowsExpensiveNetwork ? .live : .unmeteredDownloads
                    let importer = SourceImporterFactory.live(cache: cache, transport: transport)
                    return try await importer.refreshProgrammes(SourceSnapshot(copying: source))
                }
            )
        )
    }

    static func runCoordinatedPass(
        container: ModelContainer, context: AutomaticRefreshContext, seams: EPGAutoRefreshSeams? = nil
    ) async {
        guard let target = automaticRefreshTarget(context) else { return }
        let network: NetworkState
        if let fixed = seams?.network {
            network = fixed
        } else {
            network = await NetworkClassMonitor.shared.currentState()
        }
        // Ein von einer neueren Kennung überholter Lauf nimmt kein Ziel mehr an (B-985): Die Marke des Laufs wird vor jeder
        // Zielannahme des Koordinators gefragt. `MainActor.run` bleibt in derselben Aufgabe und sieht die Marke deshalb.
        let run = await MainActor.run { RestartingTaskRun.current }
        let isTriggerCurrent: @Sendable () async -> Bool = { await MainActor.run { run?.isCurrent ?? true } }
        guard !Task.isCancelled, await isTriggerCurrent() else { return }
        let reports = await runAutomaticPass(
            container: container, activePlaylist: target.playlistID, network: network, now: .now,
            cache: seams?.cache, download: seams?.download, isTriggerCurrent: isTriggerCurrent
        )
        autoRefreshLogger.info("EPG-Koordinator: \(reports.count, privacy: .public) Ziel(e) bearbeitet")
    }

    /// Eingabe und Ergebnis der Automatik-Zulassung: `nil` bedeutet
    /// „jetzt nicht“, sonst darf der Durchlauf starten — mit `playlistID == nil` auch nach Löschen der letzten Playlist (C24).
    struct AutomaticRefreshContext {
        let allSourceIDs: [UUID]
        let committedSourceID: UUID?
        let isTreeEnabled: Bool
        let isActive: Bool
        let isHomePrepared: Bool
        let isImportPresented: Bool
        let isSourceSwitchPresented: Bool
        let isPlayerPresent: Bool
    }

    struct AutomaticRefreshTarget: Equatable {
        let playlistID: UUID?
    }

    static func automaticRefreshTarget(_ context: AutomaticRefreshContext) -> AutomaticRefreshTarget? {
        guard context.isTreeEnabled, context.isActive, !context.isImportPresented,
              !context.isSourceSwitchPresented, !context.isPlayerPresent else { return nil }
        let activePlaylist = context.allSourceIDs.first { $0 == context.committedSourceID }
        if activePlaylist != nil, !context.isHomePrepared { return nil }
        return AutomaticRefreshTarget(playlistID: activePlaylist)
    }

    /// Ein Durchlauf der Automatik. Eine aktive Playlist ist nicht Voraussetzung: Ohne sie laufen die wirksamen
    /// externen Quellen weiter (C24) — auch nach dem Löschen der letzten Playlist.
    static func runAutomaticPass(
        container: ModelContainer, activePlaylist: UUID?, network: NetworkState, now: Date,
        cache: ChannelCacheRepository? = nil, download: (@Sendable (URL, Int, Bool) async throws -> URL)? = nil,
        isTriggerCurrent: (@Sendable () async -> Bool)? = nil
    ) async -> [EPGRunReport] {
        await coordinator(container: container, cache: cache, download: download)
            .runAutomaticPass(activePlaylist: activePlaylist, network: network, now: now, isTriggerCurrent: isTriggerCurrent)
    }

    /// Fordert den Abgleich an (Aufräumen, Schlüsselbund, Nachzug, Räumen, Abbruch, Ereignis). Kehrt sofort zurück: Der
    /// Durchlauf gehört dem Koordinator.
    static func requestReconcile(
        container: ModelContainer, playlists: [SourceSnapshot],
        cache: ChannelCacheRepository? = nil, download: (@Sendable (URL, Int, Bool) async throws -> URL)? = nil,
        order: UInt64? = nil
    ) async {
        await coordinator(container: container, cache: cache, download: download).requestReconcile(playlists: playlists, order: order)
    }

    /// Nächste Auftragsnummer eines Abgleichs (B-985), synchron beim Start des Auslösers: Ein jüngerer hat die größere.
    @MainActor static func nextReconcileOrder() -> UInt64 { reconcileOrderCounter &+= 1; return reconcileOrderCounter }
    @MainActor private static var reconcileOrderCounter: UInt64 = 0

    // MARK: - Hintergrund (B-905 PR 6b)

    /// **Die App ging in den Hintergrund** (Plan §24.15 A-2, E-3): Läufe enden, auch Handstarts; ein Handdurchlauf über
    /// mehrere Ziele nimmt kein weiteres mehr auf, ein verspäteter Folgeabruf startet nicht. App-Aufrufer sind
    /// `IPTVPlayertvOSApp` und der Adapter `EPGSyncBackgroundRuntime` auf iPhone und iPad (App-weite Phase, nicht je Fenster). Bei geschlossenem Schalter ein Nichts — es gibt dann nie
    /// einen Koordinator. `container` beschränkt die Meldung (nur Tests); ohne ihn gilt sie allen Koordinatoren.
    ///
    /// **B-905 PR 9:** `ending` sagt, was endet — mit Träger nur die nicht getragenen Läufe (`.uncarriedRuns`). tvOS ruft ohne
    /// Parameter (`.allRuns`, E-3 wie heute). Hebt die Epochen an **und** bricht ab.
    static func appDidEnterBackground(
        container: ModelContainer? = nil, ending: EPGBackgroundEnd = .allRuns, gateIsOpen: Bool = EPGCoordinatorEntry.gateIsOpen
    ) async {
        guard gateIsOpen else { return }
        await EPGRefreshCoordinator.appDidEnterBackgroundOfAll(container: container, ending: ending)
    }

    /// Der synchrone Teil der Meldung (B-905 PR 9, AO9-4): hebt die Hintergrund-Epochen aller Koordinatoren an, ohne Wartepunkt.
    static func markBackground(ending: EPGBackgroundEnd, gateIsOpen: Bool = EPGCoordinatorEntry.gateIsOpen) {
        guard gateIsOpen else { return }
        EPGRefreshCoordinator.markBackgroundOfAll(ending: ending)
    }

    /// Der Abbruch nach `markBackground` (B-905 PR 9): Die Schwellen stehen schon im Zustand.
    static func applyBackgroundFloors(gateIsOpen: Bool = EPGCoordinatorEntry.gateIsOpen) async {
        guard gateIsOpen else { return }
        await EPGRefreshCoordinator.applyBackgroundFloorsOfAll()
    }

    // MARK: - Wiederaufnahme beim Start (R3-2)

    /// Zustand der Start-Wiederaufnahme im Prozess: frei, in Arbeit, abgeschlossen. Die Belegung geschieht atomar
    /// **vor** dem ersten `await`: Zwei Fenster können nicht beide denselben Vermerk bearbeiten.
    private enum StartRecovery {
        case free, running, done
    }

    private static let startRecovery = Mutex(StartRecovery.free)

    /// **Einmal je Prozess, bei offenem Schalter** (nicht Teil des Abgleich-Durchlaufs): räumt Fassungen, deren Zeile nie
    /// eingefügt wurde. Ein zweiter Einstieg, während der erste arbeitet, überspringt. Scheitert sie, wird die Belegung
    /// freigegeben (der Vermerk bleibt) und der nächste Auslöser versucht es erneut.
    /// - Returns: Zahl der gelöschten Fassungen; `nil`, wenn nichts lief (Schalter zu, schon gelaufen oder läuft, Fehler).
    @discardableResult
    static func recoverPendingWritesOnceAtStart(
        container: ModelContainer, addressStore: any EPGAddressStoring = EPGAddressStore.live(),
        gateIsOpen: Bool = EPGCoordinatorEntry.gateIsOpen
    ) async -> Int? {
        guard gateIsOpen else { return nil }
        let reserved = startRecovery.withLock { state -> Bool in
            guard state == .free else { return false }
            state = .running
            return true
        }
        guard reserved else { return nil }
        do {
            let removed = try await EPGSourceRepository(modelContainer: container, addressStore: addressStore)
                .recoverPendingWrites()
            startRecovery.withLock { $0 = .done }
            return removed
        } catch {
            startRecovery.withLock { $0 = .free }
            autoRefreshLogger.error("EPG-Wiederaufnahme beim Start: \(type(of: error), privacy: .public)")
            return nil
        }
    }

    /// Nur für Tests: „Neuer Prozess“.
    static func resetStartRecoveryForTesting() { startRecovery.withLock { $0 = .free } }
}

/// **Der Auslöser des Abgleichs** (B-905 PR 5c, R3-6, Plan §23.5/§23.11): Kennung aus dem Lesezustand der
/// Änderungszeilen und der Playlist-Zeilen (Zeilenzahl, reihenfolgeunabhängiger Abdruck der `changeID`, Playlists,
/// Marker-Altfeld der maßgeblichen Zeile), „aktiv“ (Vordergrund) und „Baum bedienbar“. Wechselt die Szene in den
/// Vordergrund, ändert sich „aktiv“: Der Abgleich läuft bei jedem Wechsel in den Vordergrund und beim Start, nicht nur
/// bei einer Zustandsänderung.
struct EPGReconcileTriggerID: Equatable {
    let readState: EPGReadStateID
    let isActive: Bool
    let isTreeEnabled: Bool

    /// Aus den Ergebnissen der beiden `@Query`-Abfragen — dieselbe Rechnung wie im Abgleich selbst.
    static func make(changes: [EPGSourceChange], sources: [Source], isActive: Bool, isTreeEnabled: Bool) -> Self {
        Self(
            readState: EPGReadStateID(changeIDs: changes.map(\.changeID), sources: sources),
            isActive: isActive, isTreeEnabled: isTreeEnabled
        )
    }
}

/// Die kleine Ansicht mit `@Query` auf `EPGSourceChange`; nur bei offenem Schalter eingehängt.
struct EPGReconcileWatcher: View {
    @Environment(\.modelContext) private var modelContext
    @Query private var changes: [EPGSourceChange]
    let sources: [Source]
    let isActive: Bool
    let isTreeEnabled: Bool
    /// Test-Naht der gehosteten Tests (Cache mit offenem Schalter und eigenem Adressspeicher); produktiv `nil`.
    var cache: ChannelCacheRepository?
    var addressStore: (any EPGAddressStoring)?
    var download: (@Sendable (URL, Int, Bool) async throws -> URL)?
    var scopeReconcile: EPGReconcileTestScope?
    var gateIsOpen: Bool = EPGCoordinatorEntry.gateIsOpen

    private var triggerID: EPGReconcileTriggerID {
        .make(changes: changes, sources: sources, isActive: isActive, isTreeEnabled: isTreeEnabled)
    }

    var body: some View {
        let trigger = triggerID
        return Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .task(id: isTreeEnabled) {
                guard isTreeEnabled else { return }
                if let addressStore {
                    // Isolierter Test-Speicher: nie `EPGAddressStore.live()` und nie den prozessweiten Startzustand berühren.
                    guard gateIsOpen else { return }
                    _ = try? await EPGSourceRepository(modelContainer: modelContext.container, addressStore: addressStore)
                        .recoverPendingWrites()
                } else {
                    await EPGCoordinatorEntry.recoverPendingWritesOnceAtStart(container: modelContext.container)
                }
            }
            // `restartingTask` statt `.task(id:)`: Ein verworfener Neustart ließe den Abgleich für den letzten Stand aus (B-985).
            .restartingTask(id: trigger) {
                guard isTreeEnabled, isActive else { return }
                let order = EPGCoordinatorEntry.nextReconcileOrder()
                if let scopeReconcile {
                    await scopeReconcile(trigger) { await requestReconcile(order: order) }
                } else {
                    await requestReconcile(order: order)
                }
            }
    }

    private func requestReconcile(order: UInt64) async {
        // Ein überholter Lauf (etwa hinter der Testnaht angehalten) gibt nichts mehr ab (B-985).
        guard RestartingTaskRun.isCurrentRun else { return }
        await EPGCoordinatorEntry.requestReconcile(
            container: modelContext.container, playlists: sources.map { SourceSnapshot(copying: $0) },
            cache: cache, download: download, order: order
        )
    }
}

extension View {
    /// **Der Abgleich-Auslöser.** Geschlossen ist das genau `self`: kein Zusatz im Baum, keine Abfrage (A1).
    @ViewBuilder
    func epgReconcileWatch(
        sources: [Source], isActive: Bool, isTreeEnabled: Bool, seams: EPGAutoRefreshSeams?
    ) -> some View {
        if EPGCoordinatorEntry.gateIsOpen {
            background {
                EPGReconcileWatcher(
                    sources: sources, isActive: isActive, isTreeEnabled: isTreeEnabled,
                    cache: seams?.cache, addressStore: seams?.addressStore, download: seams?.download,
                    scopeReconcile: seams?.scopeReconcile
                )
            }
        } else {
            self
        }
    }
}

/// Gemeinsamer EPG-Einhängepunkt aus `autoRefreshTriggerWatch`: hängt Abgleich-Watcher und Automatik-Task an derselben
/// Stelle ein, damit Tests exakt dieselbe Verdrahtung wie `AppRootView` prüfen können.
struct AutoRefreshEPGWatchBinding {
    let sources: [Source]
    let committedSourceID: () -> UUID?
    let isActive: Bool
    let isTreeEnabled: Bool
    let isHomePrepared: Bool
    let isPlayerPresent: Bool
    let isImportPresented: Bool
    let isSourceSwitchPresented: Bool
    var seams: EPGAutoRefreshSeams?
    let container: ModelContainer
    let runLegacyPass: () async -> Void
}

extension View {
    func autoRefreshTriggerWatch(_ binding: AutoRefreshEPGWatchBinding) -> some View {
        self
            .epgReconcileWatch(
                sources: binding.sources, isActive: binding.isActive,
                isTreeEnabled: binding.isTreeEnabled, seams: binding.seams
            )
            // `restartingTask` statt `.task(id:)`: Ein verworfener Neustart ließe die Prüfung mit veraltetem Stand weiterlaufen
            // oder gar nicht anlaufen (B-985). Ein überholter Lauf endet vor der nächsten Runde.
            .restartingTask(
                id: AppRootView.ProgrammeRefreshTriggerID(
                    committedSourceID: binding.committedSourceID(),
                    sourceIDs: binding.sources.map(\.id),
                    isActive: binding.isActive,
                    isTreeEnabled: binding.isTreeEnabled,
                    isHomePrepared: binding.isHomePrepared,
                    isPlayerPresent: binding.isPlayerPresent,
                    isImportPresented: binding.isImportPresented,
                    isSourceSwitchPresented: binding.isSourceSwitchPresented
                ),
                priority: .utility
            ) {
                while !Task.isCancelled, RestartingTaskRun.isCurrentRun {
                    if EPGSourcesReleaseGate.isOfferedInThisBuild {
                        await EPGCoordinatorEntry.runCoordinatedPass(
                            container: binding.container,
                            context: .init(
                                allSourceIDs: binding.sources.map(\.id),
                                committedSourceID: binding.committedSourceID(),
                                isTreeEnabled: binding.isTreeEnabled, isActive: binding.isActive,
                                isHomePrepared: binding.isHomePrepared, isImportPresented: binding.isImportPresented,
                                isSourceSwitchPresented: binding.isSourceSwitchPresented,
                                isPlayerPresent: binding.isPlayerPresent
                            ),
                            seams: binding.seams
                        )
                    } else {
                        await binding.runLegacyPass()
                    }
                    try? await Task.sleep(for: EPGRefreshPolicy.recheckInterval)
                }
            }
    }
}

/// Beide Auslöser dieses Fensters (Vordergrund/Kaltstart, `AutoRefreshTriggerID`-`.task` — UND,
/// seit B-777, das Nachholen sobald `PlayerPresenceTracker.shared.isPlayerPresent` auf `false`
/// fällt) in EINEM Aufruf, damit `AppRootView.swift` sie nur einmal mit den eigenen, `private`n
/// Werten (`router`, `committedActiveSourceID`) befüllen muss — Muster `remoteResetSignalWatch`
/// (`AppRootView+ResetSignals.swift`): `on view:` reicht nur `evaluateAutomaticRefreshIfNeeded`
/// durch, `committedSourceID`/`hasPendingTopShelfLink` kommen als Parameter statt über `view.`,
/// damit die beiden Felder `private` bleiben können (Erosionsrisiko, siehe B-772).
///
/// Der B-777-Zweig nutzt bewusst `.onChange` statt `.task(id:)`, ohne `initial:`: Er soll nur den
/// ÜBERGANG „präsent → nicht mehr präsent" nachholen, nicht jedes Erscheinen der View — beim
/// Kaltstart übernimmt bereits der `.task(id: AutoRefreshTriggerID(...))`-Zweig. Der lose
/// `Task { }` darin ist unkritisch (Muster `AppBootstrapView.swift`s `cloudKitSyncStatus`-
/// Beobachtung): `evaluateAutomaticRefreshIfNeeded` ist idempotent und an `AppRootView`s eigene,
/// praktisch prozesslange Lebensdauer gebunden.
extension View {
    func autoRefreshTriggerWatch(
        on view: AppRootView,
        committedSourceID: @escaping () -> UUID?,
        isActive: Bool,
        sourceIDs: [UUID],
        hasPendingTopShelfLink: Bool
    ) -> some View {
        self
            // B-905 PR 5c/5b: Abgleich-Watcher und Automatik über den gemeinsamen Einhängepunkt.
            .autoRefreshTriggerWatch(AutoRefreshEPGWatchBinding(
                sources: view.allSources,
                committedSourceID: committedSourceID,
                isActive: isActive,
                isTreeEnabled: view.isTreeEnabled,
                isHomePrepared: view.isHomePrepared(for: committedSourceID()),
                isPlayerPresent: PlayerPresenceTracker.shared.isPlayerPresent,
                isImportPresented: view.importFlowController.isPresented,
                isSourceSwitchPresented: view.sourceSwitchCoordinator.isPresented,
                container: view.modelContext.container,
                runLegacyPass: { await view.refreshProgrammesIfDue(committedSourceID: committedSourceID()) }
            ))
            // `restartingTask` statt `.task(id:)`: Ein verworfener Neustart ließe die Bewertung für den letzten Stand aus (B-985).
            .restartingTask(id: AppRootView.AutoRefreshTriggerID(
                committedSourceID: committedSourceID(), isActive: isActive, sourceIDs: sourceIDs,
                isTreeEnabled: view.isTreeEnabled,
                isHomePrepared: view.isHomePrepared(for: committedSourceID())
            )) {
                await view.evaluateAutomaticRefreshIfNeeded(
                    committedSourceID: committedSourceID,
                    hasPendingTopShelfLink: hasPendingTopShelfLink
                )
            }
            .onChange(of: PlayerPresenceTracker.shared.isPlayerPresent) { wasPresent, isPresent in
                guard wasPresent, !isPresent else { return }
                Task {
                    await view.evaluateAutomaticRefreshIfNeeded(
                        committedSourceID: committedSourceID,
                        hasPendingTopShelfLink: hasPendingTopShelfLink
                    )
                }
            }
    }
}

/// Reine Prüfung „passt die schon berechnete Auswertung noch zur inzwischen aktuellen Quelle?"
/// (B-773/B-774, Regression PR #458) — aus `evaluateAutomaticRefreshIfNeeded`
/// herausgezogen, damit sie ohne SwiftUI-Umgebung (`@Query`, `@Environment`) testbar ist; die
/// Funktion selbst hängt an `@AppStorage`/`@Query`-Zugriffen über eine echte `AppRootView`-Instanz
/// und lässt sich in einem gehosteten Test nicht deterministisch mitten in den `await`s anhalten.
///
/// Kein eigener Generationszähler nötig, weil alle drei Eingaben hier bereits live gelesen sind
/// (nicht aus einer früheren Erfassung): `currentCommittedSourceID` kommt aus einem erneuten
/// `@AppStorage`-Zugriff, `currentSourceIDs` aus `allSources` (`@Query`), `isCancelled` aus dem
/// laufenden `.task(id:)` — dessen `id` `committedSourceID` selbst enthält, ein Quellenwechsel
/// storniert die Aufgabe also ohnehin meist schon von selbst; diese Prüfung fängt nur den Rest ab,
/// bei dem die Stornierung den Aufruf nicht rechtzeitig unterbricht.
enum AutoRefreshFreshnessCheck {
    static func isStillValid(
        capturedSourceID: UUID,
        currentCommittedSourceID: UUID?,
        currentSourceIDs: [UUID],
        isCancelled: Bool
    ) -> Bool {
        !isCancelled
            && currentCommittedSourceID == capturedSourceID
            && currentSourceIDs.contains(capturedSourceID)
    }
}

/// Wann die Rückfrage „Jetzt aktualisieren?" geprüft und gezeigt werden darf (Gerätebefund
/// 2026-10-13) — reine Regeln ohne SwiftUI-Umgebung, damit sie testbar sind.
enum RefreshOfferGate {
    /// Die Startseite gilt als geladen, wenn sie für genau die aktive Quelle fertig gemeldet hat.
    ///
    /// **Ist Start ausgeblendet (B-877),** entsteht die Startseite nie und meldet nie — die
    /// Rückfrage käme dann beim Kaltstart nie. Ohne Startseite gibt es nichts abzuwarten; eine
    /// aktive Quelle genügt.
    static func isHomePrepared(
        preparedHomeSourceID: UUID?, committedSourceID: UUID?, isHomeVisible: Bool = true
    ) -> Bool {
        guard let committedSourceID else { return false }
        guard isHomeVisible else { return true }
        return preparedHomeSourceID == committedSourceID
    }

    /// Der Dialog steht nur über einem bedienbaren Baum.
    static func mayPresent(hasOffer: Bool, isTreeEnabled: Bool) -> Bool {
        hasOffer && isTreeEnabled
    }
}

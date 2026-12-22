import Foundation
import SwiftData
import Synchronization
import IPTVModels

/// **Was der Koordinator von außen braucht** (B-905 PR 5b, Plan §23.4).
///
/// Der Anbieter-Abruf kommt als Closure aus der App (`SourceImporterFactory` liegt dort); der Parameter sagt,
/// ob gedrosseltes Netz erlaubt ist (Handstart) oder nicht (Automatik). Externe Quellen laden über den
/// zählenden `EPGExternalDownloader`; Adresse und Uhr sind austauschbar, damit Tests ohne Netz und
/// Schlüsselbund laufen.
public struct EPGRefreshDependencies: Sendable {
    /// Der Cache des Containers; trägt den Freigabeschalter und die Auftragsprüfung.
    public let cache: ChannelCacheRepository
    /// Erneuert den Anbieter-Programmführer einer Playlist (`SourceImporter.refreshProgrammes`).
    public let refreshProvider: @Sendable (_ playlist: UUID, _ allowsExpensiveNetwork: Bool) async throws
        -> ProgrammeRefreshOutcome
    /// Die Adresse einer externen Quelle auf diesem Gerät; `nil` heißt „fehlt“.
    let loadAddress: @Sendable (UUID) async throws -> String?
    /// Adresse, Byte-Deckel, gedrosseltes Netz erlaubt → Temp-Datei.
    let download: @Sendable (URL, Int, Bool) async throws -> URL
    let clock: @Sendable () -> Date
    /// Die Protokollzeile (nur Typ und Zahl, nie eine Adresse).
    let logSink: @Sendable (String) -> Void
    /// Der Apple-TV-Nachzug der Altadresse (B-905 PR 5c); auf iPhone und iPad ein Nichts.
    let catchUp: @Sendable ([SourceSnapshot]) async throws -> Int
    /// Test-Nähte des Abgleichs (B-905 PR 5c): vor jedem Schritt, und die Sendestelle des Ereignisses.
    var beforeReconcileStep: (@Sendable (EPGReconcileStep) async -> Void)?
    var postReadOrderEvent: (@Sendable () -> Void)?
    /// Läuft im Abbruchschritt zwischen Abbruch und Kennungsersetzung (Tests: Ein neuerer Auftrag meldet sich genau dort).
    var beforeRevocation: (@Sendable () async -> Void)?
    /// Läuft synchron unmittelbar nach der Zulassung eines Abgleichs, vor dem Anlegen seiner Aufgabe (Tests: Containerwechsel genau dort).
    var afterReconcileReservation: (@Sendable () -> Void)?
    /// Der Träger des Systemauftrags (B-905 PR 9): Er bekommt Stand und Ende der getragenen Läufe für die Anzeige. Der
    /// Produktionsweg setzt den gemeinsamen Träger; ohne Träger meldet der Koordinator nichts.
    var carrier: EPGSyncCarrier?

    init(
        cache: ChannelCacheRepository,
        refreshProvider: @escaping @Sendable (UUID, Bool) async throws -> ProgrammeRefreshOutcome,
        loadAddress: @escaping @Sendable (UUID) async throws -> String?,
        download: @escaping @Sendable (URL, Int, Bool) async throws -> URL,
        clock: @escaping @Sendable () -> Date = { Date() },
        logSink: @escaping @Sendable (String) -> Void = { Log.epgSources.notice("\($0, privacy: .public)") },
        catchUp: @escaping @Sendable ([SourceSnapshot]) async throws -> Int = { _ in 0 }
    ) {
        self.cache = cache
        self.refreshProvider = refreshProvider
        self.loadAddress = loadAddress
        self.download = download
        self.clock = clock
        self.logSink = logSink
        self.catchUp = catchUp
    }

    /// **Der Produktionsweg:** Adresse über den Adressspeicher des Caches, Download über den zählenden
    /// `EPGExternalDownloader`. Die Automatik lädt in einer Sitzung ohne teures und ohne gedrosseltes Netz.
    ///
    /// `credentials` (B-905 PR 5c): der Zugangsspeicher der Playlists für den Apple-TV-Nachzug; ohne ihn gibt es
    /// keinen Nachzug. `download`: Test-Naht der gehosteten Tests (Vorgabe: der echte, zählende Abruf).
    public static func live(
        container: ModelContainer,
        cache: ChannelCacheRepository,
        credentials: (any CredentialStoring)? = nil,
        download: (@Sendable (URL, Int, Bool) async throws -> URL)? = nil,
        refreshProvider: @escaping @Sendable (_ playlist: UUID, _ allowsExpensiveNetwork: Bool) async throws
            -> ProgrammeRefreshOutcome
    ) -> EPGRefreshDependencies {
        let sources = EPGSourceRepository(modelContainer: container, addressStore: cache.epgAddresses)
        var live = EPGRefreshDependencies(
            cache: cache,
            refreshProvider: refreshProvider,
            loadAddress: { entryID in
                try await EPGSourceRepository(modelContainer: container, addressStore: cache.epgAddresses)
                    .address(entryID: entryID)
            },
            download: download ?? { url, byteLimit, allowsExpensiveNetwork in
                let downloader = EPGExternalDownloader {
                    let configuration = EPGExternalDownloader.liveConfiguration()
                    if !allowsExpensiveNetwork {
                        configuration.allowsExpensiveNetworkAccess = false
                        configuration.allowsConstrainedNetworkAccess = false
                    }
                    return configuration
                }
                return try await downloader.download(from: url, byteLimit: byteLimit)
            },
            catchUp: { playlists in
                guard let credentials else { return 0 }
                return try await EPGLegacyAdoption(sources: sources, cache: cache, credentials: credentials)
                    .catchUpLocalAddresses(playlists: playlists)
            }
        )
        live.carrier = EPGSyncCarrier.shared
        return live
    }
}

/// Warum ein Handstart über mehrere Ziele nicht einmal planen konnte: Die Lage (Änderungszeilen, Meta-Zeilen) ist
/// nicht lesbar. Ein echter Lesefehler ist ein Fehler, nie „überholt“ oder „nichts zu schreiben“ (E-7).
public enum EPGRefreshError: Error, Equatable, Sendable {
    case unreadable
}

/// Ein Ergebnis je Ziel eines Durchlaufs; `result == nil` heißt: abgebrochen, bevor ein Ergebnis vorlag.
public struct EPGRunReport: Sendable, Equatable {
    public let target: EPGRefreshTarget
    public let result: EPGRunResult?
}

/// **Der Koordinator der EPG-Erneuerung** (B-905 PR 5b, Plan §23.4): plant, was fällig ist, und lässt je Container
/// **höchstens einen Abruf zur Zeit** laufen (K2). Er schreibt nie selbst — jeder Abruf geht durch die
/// Auftragsprüfung seines Weges (K3) —, hält nur den Status je Ziel und gibt den Platz frei, wenn ein Lauf endet.
///
/// **Lauf und Aufrufer sind getrennt** (E-3): Ein Lauf gehört dem Koordinator, die Aufrufer (Automatik, Handstart,
/// mehrere Fenster) tragen nur einen Wunsch ein und können ihn zurückziehen. Zieht der letzte Wunsch einen
/// wartenden Lauf zurück, läuft er nie. Einen laufenden Lauf beendet der Rückzug nur, wenn kein Handstart
/// beteiligt ist; ein Handstart endet allein durch „Abbrechen“, den Hintergrund der App, einen Reset, Löschen,
/// Unwirksamkeit oder eine Adressänderung (die beiden letzten über die Auftragsprüfung).
///
/// **Schalter:** Alle drei Einstiege (`runAutomaticPass`, `syncNow`, `syncAllNow`) enden bei geschlossenem
/// Freigabeschalter sofort.
public actor EPGRefreshCoordinator {
    private struct RegistryEntry {
        let container: ModelContainer
        let coordinator: EPGRefreshCoordinator
    }

    /// `current`: der Koordinator des aktuellen Containers. `retired`: ersetzte oder freigegebene Koordinatoren, die
    /// noch einen Lauf haben — nur so lange, bis sie leer sind. Ein Container hat damit zu jeder Zeit höchstens EINEN
    /// Koordinator mit Arbeit (K2): Kehrt man zu ihm zurück, während sein alter Lauf noch endet, ist es derselbe
    /// Koordinator (wiederbelebt), nie ein Nachfolger, der parallel abriefe.
    private struct Registry {
        var current: [ObjectIdentifier: RegistryEntry] = [:]
        var retired: [RegistryEntry] = []

        /// Legt den Koordinator still — **auch einen leeren** (AK-1): Wer noch eine Referenz hält, darf auf ihm nie wieder Arbeit
        /// anlegen; sonst liefe sie unregistriert neben dem Koordinator des Containers (K2). Markieren und Prüfen in EINEM Schritt
        /// unter derselben Sperre, unter der ein Abgleich (`reserveReconcile`) und die erste Jobreservierung (`reserveJobSlot`)
        /// sich eintragen. Nur ein Koordinator mit Arbeit wird weiter vorgehalten.
        mutating func retire(_ entry: RegistryEntry) -> RegistryEntry? {
            guard entry.coordinator.retire() else { return nil }
            retired.append(entry)
            return entry
        }
    }

    private static let registry = Mutex(Registry())

    /// **Eine Instanz je Container** (K-13, K-25): Die Wurzelansicht darf beliebig oft neu entstehen und findet
    /// denselben Koordinator wieder. Ein anderer Container bekommt einen eigenen; der Koordinator des bisherigen
    /// wird ersetzt: Er nimmt keine Arbeit mehr an, seine Läufe werden abgebrochen (späte Abschlüsse schreiben nichts),
    /// und er bleibt nur so lange erreichbar, wie er noch einen Lauf hat. `dependencies` wird nur beim ersten
    /// Zugriff ausgewertet.
    public static func shared(
        container: ModelContainer, dependencies: @autoclosure () -> EPGRefreshDependencies
    ) -> EPGRefreshCoordinator {
        let (coordinator, retiring) = registry.withLock { registry -> (EPGRefreshCoordinator, [EPGRefreshCoordinator]) in
            registry.retired.removeAll { $0.coordinator.isIdle }
            let key = ObjectIdentifier(container)
            if let known = registry.current[key] { return (known.coordinator, []) }
            var retiring: [EPGRefreshCoordinator] = []
            for entry in registry.current.values {
                if let moved = registry.retire(entry) { retiring.append(moved.coordinator) }
            }
            registry.current.removeAll()
            let entry: RegistryEntry
            if let index = registry.retired.firstIndex(where: { $0.container === container }) {
                // Zurück zu einem Container, dessen alter Lauf noch endet: derselbe Koordinator, wiederbelebt.
                entry = registry.retired.remove(at: index)
                entry.coordinator.markRetired(false)
            } else {
                entry = RegistryEntry(
                    container: container, coordinator: EPGRefreshCoordinator(container: container, dependencies: dependencies())
                )
            }
            registry.current[key] = entry
            return (entry.coordinator, retiring)
        }
        for old in retiring { Task { await old.cancelAllIfRetired() } }
        return coordinator
    }

    /// Gibt den Koordinator eines Containers frei: Er nimmt keine Arbeit mehr an und beendet seine Läufe. Ein späterer
    /// Zugriff auf denselben Container findet ihn wieder, solange er noch einen Lauf hat.
    public static func release(container: ModelContainer) {
        let retiring = registry.withLock { registry -> EPGRefreshCoordinator? in
            registry.retired.removeAll { $0.coordinator.isIdle }
            guard let entry = registry.current.removeValue(forKey: ObjectIdentifier(container)) else { return nil }
            return registry.retire(entry)?.coordinator
        }
        if let retiring { Task { await retiring.cancelAllIfRetired() } }
    }

    /// **Ein Zustand für die Lebensdauer**: Ersetzt/freigegeben, Zahl der Läufe (warten oder
    /// laufen) und ob ein Abgleich zugelassen ist. Eine Sperre für alle drei, damit die Registry („leer? dann loslassen“)
    /// und die Zulassung eines Abgleichs („ersetzt? dann nein“) sich nie überholen.
    private struct Lifecycle {
        var retired = false
        var jobs = 0
        var reconcile = false
        var isIdle: Bool { jobs == 0 && !reconcile }
    }

    private nonisolated let lifecycle = Mutex(Lifecycle())
    /// **Hintergrund-Epochen** (B-905 PR 6b, Plan §24.15 A-2; PR 9, §26.4): Wer einen Abruf oder Durchlauf beginnt, merkt sich den
    /// Stand beim Auslösen; **jedes Ziel wird an seiner Zulassung** gegen ihn geprüft. So endet ein Handdurchlauf über mehrere
    /// Ziele im Hintergrund ganz — nicht nur das Ziel, das gerade läuft — und ein verspäteter Folgeabruf startet danach nicht mehr.
    /// **Zwei Zähler, ein Ort:** `background` steigt bei jedem Hintergrund (für nicht getragene Wünsche); `carried` steigt nur,
    /// wenn auch getragene Läufe enden (Hintergrund ohne Träger, Träger endet im Hintergrund). Zulassen darf nur
    /// `admissionEpoch(carried:)`: Es gibt genau eine Stelle, die den Zähler der Art liest.
    struct BackgroundEpochs {
        var background: UInt64 = 0
        var carried: UInt64 = 0
        /// Läufe, die **vor** dieser Epoche angelegt wurden, enden (alles beenden bzw. nur nicht getragene). Ein Lauf, der
        /// danach entstand — etwa nach der Rückkehr in den Vordergrund —, trifft eine verspätete Meldung nicht (AO9-11).
        var endAllFloor: UInt64 = 0
        var endUncarriedFloor: UInt64 = 0
    }

    nonisolated let epochs = Mutex(BackgroundEpochs())
    // `backgroundEpoch` und `admissionEpoch(carried:)` stehen in `EPGRefreshCoordinator+Background.swift`.
    /// Der Meldezähler je Ziel (§25 T4): Er steigt bei jeder Meldung eines lokalen Schreibwegs und wird beim Anmelden eines Laufs
    /// unter dem Tor gelesen. Ein Mutex statt Aktorzustand, damit die Anmeldung ihn ohne Warten lesen kann.
    nonisolated let localNotes = Mutex<[EPGRefreshTarget: Int]>([:])
    nonisolated func localNoteCount(for target: EPGRefreshTarget) -> Int { localNotes.withLock { $0[target] ?? 0 } }
    nonisolated var isIdle: Bool { lifecycle.withLock { $0.isIdle } }
    nonisolated var isRetired: Bool { lifecycle.withLock { $0.retired } }
    nonisolated func markRetired(_ value: Bool) { lifecycle.withLock { $0.retired = value } }

    /// Die Registry legt einen Koordinator still — atomar zur Prüfung, ob er Arbeit hat. `true`: hat welche (er wird
    /// vorgehalten und beendet); `false`: leer (er ist trotzdem stillgelegt und nimmt nie wieder Arbeit an).
    nonisolated func retire() -> Bool {
        lifecycle.withLock { state in
            state.retired = true
            return !state.isIdle
        }
    }

    /// Die erste Jobreservierung eines Ziels: nur, wenn der Koordinator nicht ersetzt ist — in einem Schritt mit der Zahl der
    /// Läufe, unter der Sperre, die auch die Registry beim Stilllegen nimmt (AK-1). Die Folgezuweisungen an `jobs` halten die
    /// Zahl nur nach.
    func reserveJobSlot() -> Bool {
        let next = jobs.count + 1
        return lifecycle.withLock { state in
            guard !state.retired else { return false }
            state.jobs = next
            return true
        }
    }

    /// Ein Abgleich wird zugelassen **und** als aktiv eingetragen — ein Schritt, kein `await` dazwischen.
    nonisolated func reserveReconcile() -> Bool {
        lifecycle.withLock { state in
            guard !state.retired else { return false }
            state.reconcile = true
            return true
        }
    }

    nonisolated func releaseReconcileReservation() { lifecycle.withLock { $0.reconcile = false } }

    /// Beendet die Läufe eines ersetzten Koordinators — aber nur, wenn er inzwischen nicht wiederbelebt wurde.
    func cancelAllIfRetired() {
        guard isRetired else { return }
        cancelAll()
    }

    let container: ModelContainer
    let dependencies: EPGRefreshDependencies
    private var board = EPGRunStatusBoard()
    private let broadcaster = EPGStatusBroadcaster()
    /// Der Lauf je Ziel (wartend oder laufend) und die Warteschlange; höchstens ein Lauf ist `running`.
    var jobs: [EPGRefreshTarget: EPGCoordinatorJob] = [:] {
        didSet { lifecycle.withLock { $0.jobs = jobs.count } }
    }
    var queue: [EPGCoordinatorJob] = []
    var running: EPGCoordinatorJob?
    /// Welches Ziel zu welchem Wunsch gehört (für den Rückzug).
    var wishTargets: [UUID: EPGRefreshTarget] = [:]
    /// Wünsche, die auf das Ende eines laufenden Laufs anderer Adressfassung warten (A-3).
    var followUps: [EPGRefreshTarget: [EPGFollowUp]] = [:]
    /// **Der Abgleich** (B-905 PR 5c): höchstens ein Durchlauf zur Zeit (A4); die Aufgabe gehört dem Aktor, nicht
    /// dem Aufrufer. Eine Anforderung während eines Laufs setzt `reconcileRerun` — genau ein weiterer Durchlauf.
    var reconcileTask: Task<Void, Never>?
    var reconcileRerun = false
    var reconcileQuiesce: ActivityQuiesce?
    /// Die zuletzt gemeldeten Playlists dieses Geräts (Nachzug, Räumen) und der Lesezustand des letzten Durchlaufs.
    var reconcilePlaylists: [SourceSnapshot]?
    /// Die höchste angenommene Auftragsnummer eines Abgleichs (B-985); `0` vor dem ersten nummerierten Auftrag.
    var reconcileOrder: UInt64 = 0
    var lastReadState: EPGReadStateID?
    /// Zähler für Tests: gestartete und überlappende Durchläufe.
    var reconcileRunCount = 0
    var reconcileRunning = 0
    var reconcileMaxOverlap = 0

    init(container: ModelContainer, dependencies: EPGRefreshDependencies) {
        self.container = container
        self.dependencies = dependencies
    }

    // MARK: - Öffentliche Einstiege

    /// Der Stand aller Ziele, die einen Lauf haben oder hatten.
    public func status() -> [EPGRefreshTarget: EPGRunStatus] { board.statuses }

    /// Jeder Beobachter bekommt zuerst den aktuellen Stand, danach jede Änderung.
    public nonisolated var statusUpdates: AsyncStream<[EPGRefreshTarget: EPGRunStatus]> { broadcaster.stream() }

    /// **„Jetzt synchronisieren“ für ein Ziel** (K5): umgeht Sperre und Netzregel, nie Tabelle, Wirksamkeit oder
    /// Auftragsprüfung. `.superseded` ohne Wort für ein Ziel, das es nicht (mehr) wirksam gibt (K-08); `.failed(nil)`,
    /// wenn sich die Lage nicht lesen lässt (E-7: ein Lesefehler ist nie „überholt“); `nil`, wenn der Lauf abgebrochen
    /// wurde oder der Aufrufer seinen Wunsch zurückzog.
    ///
    /// `since`: die Hintergrund-Epoche beim **Auslösen** der Handlung (`backgroundEpoch`). Ein Folgeabruf, der erst nach
    /// einem Hintergrund eintrifft, startet nicht (A-2); ohne Angabe gilt der Stand beim Aufruf.
    ///
    /// `epoch`: die Reset-Epoche beim **Auslösen** (§24.18 AK-4); ohne Angabe gilt der Stand beim Aufruf. Der automatische
    /// Folgeabruf der Fassade läuft in einer eigenen Task und erfasst beide Epochen am Einstieg, nicht erst hier.
    ///
    /// `carried`: Ein Systemauftrag trägt diesen Abruf (nur die zwei Knöpfe, B-905 PR 9). Ein getragener Wunsch vergleicht
    /// gegen den Träger-Zähler (`admissionEpoch(carried: true)`) und überlebt den Hintergrund mit Träger.
    public func syncNow(
        _ target: EPGRefreshTarget, since background: UInt64? = nil, epoch resetEpoch: UInt64? = nil,
        carried: Bool = false
    ) async -> EPGRunResult? {
        guard dependencies.cache.sourcesGateIsOpen else { return .unavailable }
        let quiesce = ActivityQuiesce.current
        let background = background ?? admissionEpoch(carried: carried)
        let epoch = resetEpoch ?? quiesce.epoch
        guard quiesce.mayStart(), quiesce.epoch == epoch, !isRetired, background == admissionEpoch(carried: carried) else {
            return nil
        }
        let effective: Bool
        do { effective = try isEffective(target) } catch { return .failed(nil) }
        guard effective else { return .superseded }
        return await runTarget(EPGRunRequest(
            target: target, mode: .manual, now: dependencies.clock(), quiesce: quiesce, epoch: epoch, background: background,
            isCarried: carried
        ))
    }

    /// **„Alle jetzt“:** jedes wirksame Ziel höchstens einmal je Durchlauf, auch wenn es `unavailable` endet. Wirft
    /// `EPGRefreshError.unreadable`, wenn sich schon der Plan nicht lesen lässt (es gibt dann kein Ziel, das einen
    /// Fehler tragen könnte); ein Lesefehler später im Durchlauf beendet ihn mit den bisherigen Berichten.
    /// `since`: wie bei `syncNow` die Hintergrund-Epoche beim Auslösen; im Hintergrund endet der Durchlauf an der
    /// Zulassung des nächsten Ziels (A-2).
    /// `carried`: wie bei `syncNow` — im Hintergrund mit Träger nimmt der Durchlauf das nächste Ziel (B-905 PR 9).
    public func syncAllNow(
        activePlaylist: UUID?, since background: UInt64? = nil, carried: Bool = false
    ) async throws -> [EPGRunReport] {
        guard dependencies.cache.sourcesGateIsOpen else { return [] }
        return try await runPass(
            activePlaylist: activePlaylist, mode: .manual, now: { self.dependencies.clock() },
            background: background ?? admissionEpoch(carried: carried), carried: carried
        )
    }

    /// Der eine Durchlauf beider Wege. **Reset (K-21):** Die Epoche wird am Einstieg gemerkt; jeder Schritt prüft, dass
    /// kein Reset läuft und keiner seither begann — auch ein schon wieder freigegebener.
    private func runPass(
        activePlaylist: UUID?, mode: EPGRefreshMode, now: () -> Date, background: UInt64, carried: Bool,
        isTriggerCurrent: (@Sendable () async -> Bool)? = nil
    ) async throws -> [EPGRunReport] {
        // Ein Handdurchlauf wirft, wenn sich schon der Plan nicht lesen lässt; die Automatik überspringt still (K-10).
        let failsOnUnreadablePlan = !mode.isAutomatic
        let quiesce = ActivityQuiesce.current
        let epoch = quiesce.epoch
        var reports: [EPGRunReport] = []
        var handled = Set<EPGRefreshTarget>()
        while !Task.isCancelled, quiesce.mayStart(), quiesce.epoch == epoch,
              admissionEpoch(carried: carried) == background {
            // Der Auslöser wird **vor** dem Planen gefragt (B-985): Zwischen Plan und Zulassung in `runTarget` liegt so kein
            // Wartepunkt. Ohne Auslöser (Handdurchläufe) gibt es die Frage und ihren Wartepunkt nicht.
            if let isTriggerCurrent, !(await isTriggerCurrent()) { break }
            let stamp = now()
            let facts: EPGRefreshFacts
            do {
                facts = try readFacts(activePlaylist: activePlaylist, tolerant: mode.isAutomatic)
            } catch {
                if failsOnUnreadablePlan, handled.isEmpty { throw EPGRefreshError.unreadable }
                break
            }
            let planned = EPGRefreshPlanner.plan(facts, mode: mode, now: stamp)
            guard let next = planned.first(where: { !handled.contains($0) }) else { break }
            handled.update(with: next)
            let result = await runTarget(EPGRunRequest(
                target: next, mode: mode, now: stamp, quiesce: quiesce, epoch: epoch, background: background,
                isCarried: carried
            ))
            reports.append(EPGRunReport(target: next, result: result))
        }
        return reports
    }

    /// „Abbrechen“ für ein Ziel: ein wartender Lauf läuft nie, ein laufender wird abgebrochen. Kein Wort, kein
    /// Fehlerstatus (K-16).
    public func cancel(_ target: EPGRefreshTarget) {
        // „Abbrechen“ meint alles zu diesem Ziel, auch den, der auf das Ende eines früheren Laufs wartet (A-3).
        // Und auch die vorläufigen Wünsche des Laufs (AK-3): Sie hängen noch an ihm und sind für `dropFollowUps` unsichtbar.
        dropFollowUps(for: target)
        guard let job = jobs[target] else { return }
        endPendingWishes(of: job)
        cancel(job)
    }

    /// Beendet alles, was läuft oder wartet — für den Hintergrund der App und den Reset (E-3).
    public func cancelAll() {
        dropFollowUps()
        for job in Array(jobs.values) {
            endPendingWishes(of: job)
            cancel(job)
        }
        // Auch der Abgleich endet an der nächsten Schrittgrenze; eine vorgemerkte Wiederholung entfällt.
        reconcileRerun = false
        reconcileTask?.cancel()
    }

    /// Dieselbe Meldung an die Koordinatoren dieses Prozesses (aktueller und ersetzte, die noch einen Lauf haben): Der
    /// Einstieg der App kennt den Container nicht, und die Phase gilt für die ganze App (B-684). `container` (Tests)
    /// beschränkt die Meldung auf einen Container. Legt nie einen Koordinator an.
    /// Hebt die Epochen an **und** bricht ab. Hat der Träger die Epochen schon synchron angehoben (`markBackgroundOfAll`),
    /// folgt nur noch `applyBackgroundFloorsOfAll`.
    public static func appDidEnterBackgroundOfAll(
        container: ModelContainer? = nil, ending: EPGBackgroundEnd = .allRuns
    ) async {
        markBackgroundOfAll(ending: ending, container: container)
        await applyBackgroundFloorsOfAll(container: container)
    }

    /// Der synchrone Teil für alle Koordinatoren (Ablauf-Handler des Systemauftrags).
    public static func markBackgroundOfAll(ending: EPGBackgroundEnd, container: ModelContainer? = nil) {
        for coordinator in coordinators(of: container) { coordinator.markBackground(ending: ending) }
    }

    /// Der Abbruch selbst für alle Koordinatoren: Die Schwellen stehen schon im Zustand, es braucht keine Angabe mehr.
    public static func applyBackgroundFloorsOfAll(container: ModelContainer? = nil) async {
        for coordinator in coordinators(of: container) { await coordinator.applyBackgroundFloors() }
    }

    private static func coordinators(of container: ModelContainer?) -> [EPGRefreshCoordinator] {
        registry.withLock { registry in
            (Array(registry.current.values) + registry.retired)
                .filter { container == nil || $0.container === container }
                .map(\.coordinator)
        }
    }

    // MARK: - Status (die eine Schreibstelle)

    /// **Die einzige Stelle, die das Statusbrett ändert.** Das Brett selbst vergleicht Laufkennung und Phase
    /// (`EPGRunStatusBoard.apply`); ein abgelehnter Übergang ändert nichts und meldet nichts.
    func apply(_ change: EPGRunStatusBoard.Change) {
        var next = board
        guard next.apply(change) else { return }
        board = next
        broadcaster.publish(next.statuses)
    }

    /// Fortschritt eines Laufs (aus dem Abruf, daher ein später Rücklauf möglich — das Brett verwirft ihn).
    func reportProgress(_ target: EPGRefreshTarget, runID: UUID, count: Int) {
        // Auch der Fortschritt eines Laufs, den ein Reset überholt hat, schreibt keinen Status mehr.
        if let job = jobs[target], job.runID == runID, !job.isStillAllowed { return }
        apply(.progress(target, runID: runID, count: count))
        if let job = jobs[target], job.runID == runID, job.isCarried {
            dependencies.carrier?.runDidChange(EPGCarriedRunEvent(runID: runID, count: count, isFinished: false))
        }
    }

    func emit(_ line: String) { dependencies.logSink(line) }

    /// Die Protokollzeile eines Ergebnisses: **nur Art des Ziels, Art des Ergebnisses und Zahlen** (K-28).
    static func logLine(target: EPGRefreshTarget, result: EPGRunResult?) -> String {
        let kind: String
        switch target {
        case .provider: kind = "anbieter"
        case .external: kind = "extern"
        }
        let text: String
        switch result {
        case .updated(let count, let truncated): text = "aktualisiert anzahl=\(count) gekuerzt=\(truncated)"
        case .failed(let word): text = "fehlgeschlagen wort=\(word?.rawValue ?? "keins")"
        case .nothingToWrite: text = "nichts-zu-schreiben"
        case .superseded: text = "ueberholt"
        case .unavailable: text = "nicht-verfuegbar"
        case nil: text = "abgebrochen"
        }
        return "epg-koordinator ziel=\(kind) ergebnis=\(text)"
    }
}

// MARK: - Automatik

extension EPGRefreshCoordinator {
    /// **Die Automatik:** erneuert nacheinander, was fällig ist — jedes Ziel höchstens einmal je Durchlauf, vor
    /// jedem Ziel neu geplant (K-27). Ohne aktive Playlist laufen die wirksamen externen Quellen weiter (C24).
    /// Endet bei Abbruch der aufrufenden Task; ein von ihr allein gewünschter Lauf wird dann abgebrochen. Ein
    /// Lesefehler beim Planen lässt die Automatik ohne Wort überspringen (K-10).
    ///
    /// `isTriggerCurrent`: Gilt der Auslöser noch? Gefragt vor dem Planen **jedes** Ziels; zwischen Plan und Zulassung liegt kein
    /// Wartepunkt. Ein überholter Auslöser nimmt kein Ziel mehr an, auch bevor seine Task abgebrochen ist (B-985). Wechselt er erst
    /// nach der Frage, gilt dasselbe wie für ein schon angenommenes Ziel: Es endet über den Abbruch der Task (Rückzug des Wunschs)
    /// und die Epochen. Ohne Angabe gibt es keine Frage.
    public func runAutomaticPass(
        activePlaylist: UUID?, network: NetworkState, now: Date,
        isTriggerCurrent: (@Sendable () async -> Bool)? = nil
    ) async -> [EPGRunReport] {
        guard dependencies.cache.sourcesGateIsOpen else { return [] }
        let mode = EPGRefreshMode.automatic(network: network)
        return (try? await runPass(
            activePlaylist: activePlaylist, mode: mode, now: { now }, background: backgroundEpoch, carried: false,
            isTriggerCurrent: isTriggerCurrent
        )) ?? []
    }
}

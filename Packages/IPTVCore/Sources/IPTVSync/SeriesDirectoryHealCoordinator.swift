import Foundation
import Synchronization
import SwiftData
import IPTVModels

/// Koalesziert die Serien-Verzeichnis-Selbstheilung (B-503/B-528), damit Kaltstarts sie nicht
/// synchron im UI-Pfad abwarten — am Gerät (tvOS Release) killte der Watchdog die App, während
/// `rederiveSeriesChannels` über den großen M3U-Bestand lief, BEVOR der Versionsstempel gesetzt
/// war → Endlosschleife aus Launch → Heal → Kill.
///
/// Launch-Pfade rufen `schedule` (fire-and-forget); bewusst navigierte Screens können
/// `ensureHealed` awaiten und teilen sich dieselbe In-Flight-Task.
///
/// **Die Titel-Heilung (B-908) hängt NICHT an `ensureHealed`.** Sie läuft danach als eigene,
/// koaleszierte Hintergrund-Aufgabe (`titleInFlight`): Kein bestehender Verbraucher (Suche,
/// Favoriten, Serienraster, Episoden-Migration) wartet auf sie — sie ist eine Funktion ohne
/// sichtbaren Verbraucher und braucht das Cache-Tor, das ein wartender Leser nicht bekommen darf.
/// Dieselben Grenzen wie die Serienableitung: Import-Fenster und Reset
/// (`beginImport`, `cancelInFlightWork`, `ActivityQuiesce`) brechen sie ab.
public actor SeriesDirectoryHealCoordinator {
    public static let shared = SeriesDirectoryHealCoordinator()

    /// Geräteseitige Revision — Home/`@AppStorage` beobachtet sie und lädt Entdecken neu, sobald
    /// ein Hintergrund-Heal fertig ist (veraltetes bzw. leeres Verzeichnis wird ersetzt).
    public static let revisionKey = "seriesDirectoryHealRevision"

    private var nextGeneration: UInt64 = 0
    private var inFlight: [UUID: (generation: UInt64, task: Task<Void, Never>)] = [:]
    private var titleInFlight: [UUID: (generation: UInt64, task: Task<Void, Never>)] = [:]

    /// Der Titel-Bestandslauf (Testnaht): Standard ist `TitleKeyReheal` auf dem eigenen Aktor. Der dritte Wert
    /// meldet den Abschluss (mindestens ein Stempel gespeichert, höchstens einmal je Lauf).
    private let titleHeal: @Sendable (ModelContainer, UUID, @escaping @Sendable () -> Void) async -> Void

    /// Wer den Abschluss der Titelkennungs-Reparatur erfahren soll (die App: der Reparaturstand der Favoriten-Flächen, siehe
    /// `TitleKeyRehealAnnouncement`). Einmal, zentral — die Flächen laden über ihren bestehenden Auslöser nach.
    private var titleKeysStampedObserver: (@Sendable (TitleKeyStampSignal) -> Void)?

    /// Quellen, deren Stempel in diesem Prozess gespeichert wurde und noch gilt (bis zum Reset). Aus ihr kommt **jede** spätere Zustellung
    /// (Anmeldung des Beobachters, Ende eines Imports): Ein Abschluss geht nie verloren, nur weil niemand zuhörte oder ein Import lief.
    private var stampedSources: Set<UUID> = []

    /// Das Nachstempeln alter Zeilen (Testnaht, B-908 P7-3b-2): Standard ist `TitleStamping` auf einem frischen Aktor. Die dritte
    /// Angabe sind die Klassen, die das Gedächtnis schon als abgearbeitet kennt.
    private let titleStamp: @Sendable (ModelContainer, UUID, Set<TitleStamping.StampClass>) async throws -> TitleStamping.Report

    /// Das Gedächtnis des Nachstempelns, im Speicher, je Quelle und Klasse (Plan §31.2, A8): der Schlüssel der Erfassung und das
    /// Importfenster, unter dem der Lauf lief. Es entsteht nur aus einem vollständigen, nicht abgebrochenen Lauf und gilt nur,
    /// solange Schlüssel und Fenster frisch noch gleich sind; ein neuer Schlüssel leert nur die Klasse, die er betrifft. Keine
    /// Speicherung auf der Platte: Ein neuer Start versucht jede Klasse einmal neu (Grenze 6).
    private var stampMemory: [UUID: [TitleStamping.StampClass: StampRecord]] = [:]

    private struct StampRecord {
        var key: StampKey
        var windowEpoch: Int
    }

    public init() {
        titleHeal = Self.liveTitleHeal
        titleStamp = Self.liveTitleStamp
    }

    init(
        titleHeal: @escaping @Sendable (ModelContainer, UUID, @escaping @Sendable () -> Void) async -> Void,
        titleStamp: @escaping @Sendable (ModelContainer, UUID, Set<TitleStamping.StampClass>) async throws
            -> TitleStamping.Report = SeriesDirectoryHealCoordinator.liveTitleStamp
    ) {
        self.titleHeal = titleHeal
        self.titleStamp = titleStamp
    }

    /// Das Nachstempeln eines Laufs: ein frischer Aktor je Lauf (nichts wird wiederverwendet).
    @Sendable static func liveTitleStamp(
        container: ModelContainer, sourceID: UUID, skipping: Set<TitleStamping.StampClass>
    ) async throws -> TitleStamping.Report {
        try await TitleStamping(modelContainer: container).stamp(sourceID: sourceID, skipping: skipping)
    }

    /// Rechnet die Titel-Kennungen des Bestands nach. Ein Fehler bleibt ohne Stempel; der nächste
    /// Start rechnet erneut. Kein Revisions-Bump (`revisionKey`): Der Abschluss geht über `onStamped` an den
    /// Beobachter (`observeTitleKeyStamps`), denn die Kennung ändert, **ob** Flächen bündeln.
    @Sendable private static func liveTitleHeal(
        container: ModelContainer, sourceID: UUID, onStamped: @escaping @Sendable () -> Void
    ) async {
        let cache = ChannelCacheRepository.make(modelContainer: container)
        try? await cache.rehealTitleKeysIfNeeded(sourceID: sourceID, onStamped: onStamped)
    }

    /// Setzt den (einen) Beobachter des Abschlusses der Titelkennungs-Reparatur; `nil` nimmt ihn zurück. Er läuft auf dem
    /// Aktor des Koordinators und darf nicht blockieren (die App springt auf den Hauptakteur).
    ///
    /// **Ein später angemeldeter Beobachter bekommt die bereits gespeicherten Abschlüsse nachgeliefert** (Die Anmeldung der App
    /// läuft in einer eigenen Aufgabe, der Lauf kann vorher fertig sein). Eine Fläche, die vor dem Abschluss ungebündelt las, liest damit nach der
    /// Anmeldung zwingend neu; eine, die schon gebündelt las, liest einmal zu viel.
    public func observeTitleKeyStamps(_ observer: (@Sendable (TitleKeyStampSignal) -> Void)?) {
        titleKeysStampedObserver = observer
        for sourceID in stampedSources { announceTitleKeys(sourceID: sourceID) }
    }

    /// Stellt den Abschluss einer Quelle zu — mit der Gültigkeit von **jetzt**. Nie während eines Imports dieser Quelle und nie unter einem
    /// Reset; dort wartet der Abschluss in `stampedSources` auf das Ende des Imports (`endImport`).
    private func announceTitleKeys(sourceID: UUID) {
        guard let observer = titleKeysStampedObserver,
              ActivityQuiesce.current.blockReason == nil,
              !ImportActivityRegistry.shared.isImporting(sourceID: sourceID) else { return }
        observer(.now(sourceID: sourceID))
    }

    /// Der Lauf der Quelle hat mindestens einen Stempel gespeichert. Läuft **im Auftrag selbst** (vor seiner Abmeldung), also in dessen
    /// Lebenszyklus. **Reset:** Unter der Sperre stellt `announceTitleKeys` nichts zu, und `cancelInFlightWork` wartet auf diesen Auftrag und
    /// räumt danach `stampedSources`; ein Abschluss kann den Reset also nie überleben.
    private func titleKeysStamped(sourceID: UUID) {
        // Gespeichert und gültig; ein laufender Import schiebt nur die Zustellung auf (`announceTitleKeys`, `endImport`).
        stampedSources.insert(sourceID)
        announceTitleKeys(sourceID: sourceID)
    }

    /// Öffnet das Import-Fenster einer Quelle (B-609): meldet sie an der
    /// `ImportActivityRegistry` an — dort steht die ausführliche Begründung, warum ein laufender
    /// Import jede Heilung dieser Quelle aussetzen muss — und erledigt zusätzlich das, was NUR
    /// den Serien-Heal betrifft: einen bereits laufenden Lauf abbrechen und abwarten.
    ///
    /// Das Abwarten hinterlässt keinen halben Stand: `rederiveSeriesChannels` prüft an jeder
    /// Batch-Grenze auf Abbruch, und `healSeriesIfNeeded` stempelt erst NACH dem vollständigen
    /// Lauf — ein abgebrochener Heal setzt also nie einen Stempel.
    public func beginImport(sourceID: UUID) async {
        ImportActivityRegistry.shared.begin(sourceID: sourceID)
        if let running = inFlight[sourceID] {
            running.task.cancel()
            await running.task.value
        }
        if let running = titleInFlight[sourceID] {
            running.task.cancel()
            await running.task.value
        }
    }

    /// Schließt das Import-Fenster. Muss auf JEDEM Ausgang laufen — Erfolg, Fehler und Abbruch —,
    /// sonst bliebe die Heilung dieser Quelle für den Rest der Sitzung blockiert.
    public func endImport(sourceID: UUID) {
        ImportActivityRegistry.shared.end(sourceID: sourceID)
        // Ein Abschluss, der im Import-Fenster nicht zugestellt wurde (oder dessen Zustellung der Import überholte), gilt weiter — auch
        // wenn der Import scheiterte und seinen Katalog nicht ersetzte. Die Flächen lesen einmal neu.
        if stampedSources.contains(sourceID) { announceTitleKeys(sourceID: sourceID) }
    }

    /// Fire-and-forget für den Kaltstart — blockiert Splash/Tab-Mount nicht.
    nonisolated public func schedule(container: ModelContainer, sourceIDs: [UUID]) {
        // Still: der Reset räumt das Verzeichnis.
        guard ActivityQuiesce.current.mayStart() else { return }
        guard !sourceIDs.isEmpty else { return }
        Task(priority: .utility) {
            await ensureHealed(container: container, sourceIDs: sourceIDs)
        }
    }

    public func ensureHealed(container: ModelContainer, sourceIDs: [UUID]) async {
        for sourceID in sourceIDs {
            await ensureHealed(container: container, sourceID: sourceID)
        }
    }

    public func ensureHealed(container: ModelContainer, sourceID: UUID) async {
        // Still: der Reset räumt das Verzeichnis.
        guard ActivityQuiesce.current.mayStart() else { return }
        // Während eines Imports ist der fehlende Stempel kein Reparaturauftrag, sondern nur der
        // Zwischenstand des laufenden Schreibens — der Import baut das Verzeichnis am Ende selbst
        // vollständig neu auf. Ein Heal hier wäre nicht nur überflüssig, sondern schädlich
        // (siehe `ImportActivityRegistry`).
        guard !ImportActivityRegistry.shared.isImporting(sourceID: sourceID) else { return }
        if let existing = inFlight[sourceID] {
            await existing.task.value
            return
        }
        let task = Task(priority: .utility) {
            let cache = ChannelCacheRepository.make(modelContainer: container)
            if (try? await cache.needsSeriesDirectoryHeal(sourceID: sourceID)) == true {
                // Revision nur nach Erfolg — sonst Reload → fehlgeschlagener Heal
                // → erneuter Bump in einer Schleife, solange `needsSeriesDirectoryHeal` true bleibt.
                do {
                    try await cache.healSeriesDirectoryIfNeeded(sourceIDs: [sourceID])
                    ResetGate.writeUnlessResetting(
                        UserDefaults.standard.integer(forKey: Self.revisionKey) &+ 1,
                        forKey: Self.revisionKey
                    )
                } catch {
                    return
                }
            }
        }
        nextGeneration += 1
        let generation = nextGeneration
        inFlight[sourceID] = (generation, task)
        await task.value
        if inFlight[sourceID]?.generation == generation {
            inFlight[sourceID] = nil
        }
        // Erst NACH der Serienableitung (dann steht fest, welche M3U-Serienzeilen Folgenzeilen
        // sind) und ohne darauf zu warten.
        startTitleHeal(container: container, sourceID: sourceID)
    }

    /// Startet den Titel-Bestandslauf im Hintergrund, koalesziert je Quelle. Die Grenzen werden
    /// HIER erneut geprüft, nicht nur beim Eintritt in `ensureHealed`: Zwischen dem Start der
    /// Serienableitung und ihrem Ende kann ein Import oder ein Reset begonnen haben. Der Lauf
    /// selbst prüft Import und Reset zusätzlich an jeder Schreibstelle (`TitleKeyReheal`).
    private func startTitleHeal(container: ModelContainer, sourceID: UUID) {
        guard ActivityQuiesce.current.mayStart() else { return }
        guard !ImportActivityRegistry.shared.isImporting(sourceID: sourceID) else { return }
        guard titleInFlight[sourceID] == nil else { return }
        nextGeneration += 1
        let generation = nextGeneration
        let heal = titleHeal
        titleInFlight[sourceID] = (generation, Task(priority: .utility) {
            // Der Rückruf kommt aus dem Reparaturlauf, nach dessen gespeichertem Stempel; er merkt sich das nur. Gemeldet wird **hier**,
            // nach der Rückkehr des Laufs und vor der Abmeldung des Auftrags: kein losgelöster Sprung, der einen Reset oder Import überholt.
            let stamped = StampFlag()
            await heal(container, sourceID) { stamped.raise() }
            if stamped.isRaised {
                self.titleKeysStamped(sourceID: sourceID)
            }
            // Das Nachstempeln hängt im selben Eintrag: `beginImport` und `cancelInFlightWork` brechen es ohne eigenen Weg ab.
            await self.runTitleStamp(container: container, sourceID: sourceID, generation: generation)
            self.titleHealFinished(sourceID: sourceID, generation: generation)
        })
    }

    // MARK: - Nachstempeln (B-908 P7-3b-2)

    /// Darf ein Nachstempel-Lauf dieser Quelle jetzt beginnen oder übernommen werden? Schreib-Tor, Nachstempel-Tor, Nutzerschalter
    /// (E42), Reset und Import, synchron und frisch. Wird beim Start und nach jedem `await` gefragt.
    private func stampMayRun(sourceID: UUID) -> Bool {
        TitleGroupingReleaseGate.snapshot.isOpen && TitleStampingReleaseGate.isOpen
            && TitleGroupingUserSetting.isEnabled(in: TitleStamping.defaults.value)
            && ActivityQuiesce.current.mayStart() && !ImportActivityRegistry.shared.isImporting(sourceID: sourceID)
    }

    /// Am Ende der Titel-Heilung: planen, was das Gedächtnis nicht kennt, stempeln, Gedächtnis nachführen. Ein Fehler oder
    /// Abbruch merkt nichts; der nächste Auslöser versucht es erneut.
    private func runTitleStamp(container: ModelContainer, sourceID: UUID, generation: UInt64) async {
        guard !Task.isCancelled, stampMayRun(sourceID: sourceID) else { return }
        let resetEpoch = ActivityQuiesce.current.epoch
        do {
            guard let skipping = try classesToSkip(container: container, sourceID: sourceID) else { return }
            let report = try await titleStamp(container, sourceID, skipping)
            try adoptStampReport(report, container: container, sourceID: sourceID, generation: generation, resetEpoch: resetEpoch)
        } catch is CancellationError {
            return
        } catch {
            logQuietFailure(error, "SeriesDirectoryHealCoordinator.titleStamp")
        }
    }

    /// Die Klassen, die das Gedächtnis mit gleichem Schlüssel und ruhigem Importfenster kennt. Ein anderer Schlüssel leert nur
    /// diese Klasse. `nil`: kein Lauf nötig (alle Klassen bekannt, oder nichts zu stempeln).
    private func classesToSkip(container: ModelContainer, sourceID: UUID) throws -> Set<TitleStamping.StampClass>? {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let now = try TitleStamping.currentKeys(sourceID: sourceID, in: context)
        guard !now.isEmpty else { return nil }
        var skipping = Set<TitleStamping.StampClass>()
        for (cls, key) in now {
            if let record = stampMemory[sourceID]?[cls], record.key == key,
               ImportActivityRegistry.shared.isWindowQuiet(sourceID: sourceID, since: record.windowEpoch) {
                skipping.insert(cls)
            } else {
                stampMemory[sourceID]?[cls] = nil
            }
        }
        return skipping.count < now.count ? skipping : nil
    }

    /// Übernimmt die Erfassung eines Laufs ins Gedächtnis — nur, wenn der Lauf vollständig endete, noch der aktuelle Auftrag ist
    /// und Schlüssel, Tore, Schalter, Reset und Importfenster **jetzt** (synchron, ohne `await` seit dieser Prüfung) noch die der
    /// Erfassung sind. Ein nicht aktueller Stempel und ein Generationswechsel ergeben nie einen Eintrag.
    private func adoptStampReport(
        _ report: TitleStamping.Report, container: ModelContainer, sourceID: UUID, generation: UInt64, resetEpoch: UInt64
    ) throws {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        guard report.ended == nil, !Task.isCancelled, stampMayRun(sourceID: sourceID) else { return }
        let now = try TitleStamping.currentKeys(sourceID: sourceID, in: context)
        guard !Task.isCancelled, titleInFlight[sourceID]?.generation == generation,
              stampMayRun(sourceID: sourceID), ActivityQuiesce.current.epoch == resetEpoch,
              ImportActivityRegistry.shared.isWindowQuiet(sourceID: sourceID, since: report.windowEpoch) else { return }
        for (cls, key) in report.keys where key.isCurrent && now[cls] == key {
            stampMemory[sourceID, default: [:]][cls] = StampRecord(key: key, windowEpoch: report.windowEpoch)
        }
    }

    #if DEBUG
    /// Prüfnaht: Quellen mit gespeichertem, noch geltendem Abschluss (`stampedSources`).
    var stampedSourcesForTest: Set<UUID> { stampedSources }

    /// Prüfnaht: die Klassen im Gedächtnis des Nachstempelns.
    func stampedClassesForTest(_ sourceID: UUID) -> Set<TitleStamping.StampClass> {
        Set(stampMemory[sourceID]?.keys.map { $0 } ?? [])
    }

    /// Prüfnaht: wartet auf den laufenden Auftrag der Quelle (Heilung und Nachstempeln samt Übernahme), ohne ihn abzubrechen.
    func waitForTitleWork(_ sourceID: UUID) async {
        await titleInFlight[sourceID]?.task.value
    }
    #endif

    private func titleHealFinished(sourceID: UUID, generation: UInt64) {
        if titleInFlight[sourceID]?.generation == generation { titleInFlight[sourceID] = nil }
    }

    public func cancelInFlightWork() async {
        let snapshot = inFlight
        let titleSnapshot = titleInFlight
        for entry in snapshot.values { entry.task.cancel() }
        for entry in titleSnapshot.values { entry.task.cancel() }
        for entry in snapshot.values { await entry.task.value }
        for entry in titleSnapshot.values { await entry.task.value }
        for (sourceID, entry) in snapshot where inFlight[sourceID]?.generation == entry.generation {
            inFlight[sourceID] = nil
        }
        for (sourceID, entry) in titleSnapshot where titleInFlight[sourceID]?.generation == entry.generation {
            titleInFlight[sourceID] = nil
        }
        // Der Reset räumt den Bestand: Gemerkte Abschlüsse gelten nicht mehr.
        stampedSources.removeAll()
    }
}

/// Merkt, dass der Reparaturlauf einen Stempel gespeichert hat (Rückruf aus dem Lauf, Auswertung im Auftrag).
private final class StampFlag: Sendable {
    private let raised = Mutex(false)
    func raise() { raised.withLock { $0 = true } }
    var isRaised: Bool { raised.withLock { $0 } }
}

extension SeriesDirectoryHealCoordinator: AppResetQuiesceParticipating {}

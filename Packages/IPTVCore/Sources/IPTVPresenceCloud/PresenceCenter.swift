import CryptoKit
import Foundation
import IPTVModels
import IPTVPresence
import IPTVSync
import OSLog

let presenceLogger = Logger(subsystem: "de.lokalwerk.iptv", category: "IPTVPresenceCloud")

/// Anlass eines Abrufs. Nur für die Diagnose; der Ablauf ist derselbe.
public enum PresenceFetchReason: Sendable {
    case launch, foreground, downloadStart, playbackStart, push, poll, backgroundWake, manual
}

public enum PresenceFetchOutcome: Sendable, Equatable {
    /// Keine Sitzung, Bedingungen nicht erfüllt oder die Sitzung endete während des Abrufs.
    case skipped
    case completed
    case failed
}

/// Zeitparameter des Dienstes. Die Vorgaben sind die Entscheide des Plans; Tests setzen eigene.
public struct PresenceTiming: Sendable {
    /// Flattert der Zustand, schreibt nur der Endzustand: Der Schreibvorgang wartet so lange.
    public var writeCoalescing: Duration = .seconds(1)
    /// Erneuerung einer nicht-idle Meldung (Gültigkeit 5 min).
    public var renewalInterval: Duration = .seconds(120)
    /// Abruf, solange ein Konsument eine fremde Aktivität erwartet oder wir selbst aktiv sind.
    public var pollInterval: Duration = .seconds(30)
    /// Obergrenze des Abstands bei aufeinanderfolgenden Fehlschlägen (30, 60, 120, 240, dann höchstens 300 s).
    public var pollBackoffCap: Duration = .seconds(300)
    /// Ein unveränderter Zustand wird innerhalb dieser Frist nicht erneut geschrieben.
    public var dedupeWindow: TimeInterval = 120
    /// Records, die älter sind, räumt ein Vollabruf auf.
    public var staleRecordAge: TimeInterval = 30 * 24 * 3600

    public init() {}

    public static let standard = PresenceTiming()
}

/// Der Präsenzdienst eines Geräts: schreibt die eigene versiegelte Präsenz in die Zone `Presence`,
/// liest die der anderen per Änderungsabruf und veröffentlicht daraus die Fremdbelegung.
///
/// **Ein Actor je Prozess, aber mit Sitzungen.** `start` vergibt eine Epoche; jeder lose Task
/// (Abruf, Schreibvorgang, Schleife) trägt sie und darf nach `stop()` nichts mehr schreiben oder
/// veröffentlichen — dieselbe Technik wie `accountEpoch` im Status-Speicher. Das ersetzt jedes
/// „läuft gerade?“-Bool: Die Prüfung sitzt an der Zuweisung, nicht am Auslöser.
///
/// **Laufbedingung** (beim Start und bei jedem Anlass): Sync gewünscht und Reset-Sperre offen. Fällt
/// sie weg, endet die Arbeit, die Tabelle wird geleert und eine leere Aufnahme veröffentlicht
/// (der Koordinator behält sonst eine Fremdsperre); Schlüssel und Kennung bleiben.
///
/// **Reset-Sperre an der Mutation:** Unmittelbar vor jedem CloudKit- und Schlüsselbund-Schreiben steht
/// `ResetGate.refuse()` ohne `await` dazwischen. Der Reset-Schritt, der die Zone löscht, läuft
/// bewusst *unter* gehaltener Sperre und prüft sie nicht (`PresenceZoneCleaner`).
///
/// **Der Änderungstoken lebt nur im Speicher der Sitzung.** Die Peer-Tabelle ist ebenfalls
/// flüchtig; ein über den Neustart gerettetes Token würde die noch gültigen Meldungen der anderen
/// Geräte nie wieder liefern (Delta-Abrufe liefern nur Änderungen). Jede Sitzung beginnt deshalb
/// mit einem Vollabruf — die Zone hält höchstens ein paar Records.
///
/// Die Zustandsfelder sind modul-intern statt `private`, weil der Actor auf mehrere Dateien
/// (`+Key`, `+Fetch`, `+Write`, `+Loops`) verteilt ist.
public actor PresenceCenter {
    struct ActiveKey {
        let key: SymmetricKey
        let keyID: String
        let data: Data

        init?(data: Data) {
            guard data.count == 32 else { return nil }
            self.data = data
            key = SymmetricKey(data: data)
            keyID = PresenceKeyID.make(for: key)
        }
    }

    struct WrittenState {
        let activity: PresenceActivity
        let keyID: String
        let at: Date
    }

    struct Session {
        let epoch: UInt64
        let accountID: String
        let deviceName: String
        let deviceID: PresenceDeviceID
        var peers: PeerTable
        var token: Data?
        /// Zone und Abo sind in dieser Sitzung angelegt.
        var zoneReady = false
        var localKey: ActiveKey?
        /// Der Schlüssel ist gegen den Server abgeglichen — erst dann wird gelesen und geschrieben.
        var keyReady = false
        var lastRevision: UInt64?
        /// In dieser Sitzung wurde schon eine Präsenz geschrieben (Registrierung nur einmal).
        var hasWritten = false
        var lastWritten: WrittenState?
        var cleanedUp = false
        var halted = false
        var recovering = false
        /// Ein Schreibvorgang steht aus (Schlüssel fehlte oder Fehler): der nächste Abruf stößt ihn an.
        var dirty = false
        /// Die Registrierung („idle“) wurde in dieser Sitzung angefordert.
        var registrationRequested = false
        /// Die letzte Charge blieb unverarbeitet (vorübergehender Schlüsselfehler): Der Abruf-Takt läuft,
        /// bis ein Zyklus sauber durchgeht.
        var needsRetry = false
        /// Aufeinanderfolgende gescheiterte Abrufzyklen; ein erfolgreicher setzt auf 0 zurück. Bestimmt den
        /// Abstand des Abruf-Takts (Backoff), damit dauerhafte Fehler nicht alle 30 s feuern.
        var failureStreak = 0
        /// Die Zone hat in dieser Sitzung mindestens einen fremden Record geliefert (gleich ob noch gültig):
        /// Es gibt ein zweites registriertes Gerät. Grundlage der Frage nach „Lokales Netzwerk“ (B-860 PR 3b).
        var sawForeignRecord = false
    }

    let client: any PresenceZoneClient
    let identity: any PresenceIdentityStoring
    let hasSingleConnectionAccount: @Sendable () async -> Bool
    let isSyncEnabled: @Sendable () -> Bool
    let timing: PresenceTiming
    let clock: @Sendable () -> Date
    let sleep: @Sendable (Duration) async throws -> Void
    let randomKey: @Sendable () -> SymmetricKey
    /// Nur für Tests: hält jede veröffentlichte Aufnahme fest (der Strom puffert bewusst nur die jüngste).
    let recordsSnapshotHistory: Bool

    var session: Session?
    var epochCounter: UInt64 = 0
    var ownDownload: PresenceClaim?
    var ownPlayback: PresenceClaim?
    var foreground = false
    var snapshotRevision: UInt64 = 0
    var lastSnapshot: PresenceOccupancySnapshot?
    private(set) var snapshotHistory: [PresenceOccupancySnapshot] = []
    var observers: [UUID: AsyncStream<PresenceOccupancySnapshot>.Continuation] = [:]
    /// Lokales Netz (B-860 PR 3b, `+Local`): Hook bei Schlüsselwechsel und Zeitpunkt des letzten
    /// LAN-ausgelösten Schlüsselnachholens.
    var keyChangeHandler: (@Sendable () -> Void)?
    var lastLocalKeyRefetch: Date?
    var lifecycleHandler: (@Sendable (PresenceLifecycleEvent) -> Void)?

    var fetchTask: Task<PresenceFetchOutcome, Never>?
    var fetchFollowUp = false
    var writeTask: Task<Void, Never>?
    var writeAgain = false
    var writeForce = false
    var writeRegistration = false
    var coalesceTask: Task<Void, Never>?
    var coalesceGeneration: UInt64 = 0
    var renewalTask: Task<Void, Never>?
    var renewalGeneration: UInt64 = 0
    var pollTask: Task<Void, Never>?
    var pollGeneration: UInt64 = 0
    /// Länge des gerade ausstehenden Poll-Schlafs; `nil`, solange der Poll-Task wach ist (sein Tick läuft)
    /// oder kein Takt läuft.
    var pollSleepDelay: Duration?

    public init(
        client: any PresenceZoneClient,
        identity: any PresenceIdentityStoring,
        hasSingleConnectionAccount: @escaping @Sendable () async -> Bool,
        isSyncEnabled: @escaping @Sendable () -> Bool = { CloudKitSyncPreference.shared.isSyncEnabled },
        timing: PresenceTiming = .standard,
        clock: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        randomKey: @escaping @Sendable () -> SymmetricKey = { SymmetricKey(size: .bits256) },
        recordsSnapshotHistory: Bool = false
    ) {
        self.client = client
        self.identity = identity
        self.hasSingleConnectionAccount = hasSingleConnectionAccount
        self.isSyncEnabled = isSyncEnabled
        self.timing = timing
        self.clock = clock
        self.sleep = sleep
        self.randomKey = randomKey
        self.recordsSnapshotHistory = recordsSnapshotHistory
    }

    // MARK: - Lebenszyklus

    /// Beginnt eine Sitzung für dieses Konto. Idempotent für dasselbe Konto; bei einem anderen
    /// Konto endet die alte Sitzung zuerst (Tabelle und Token gehören zum Konto), die Kennung bleibt.
    /// Kehrt sofort zurück — der erste Abruf läuft im Hintergrund.
    public func start(accountID: String, deviceName: String) {
        if let current = session {
            if current.accountID == accountID, current.deviceName == deviceName { return }
            stopSession()
        }
        guard conditionsHold() else { return }
        let deviceID: PresenceDeviceID
        do {
            deviceID = try loadOrCreateDeviceID()
        } catch {
            presenceLogger.error("Präsenz: Gerätekennung nicht verfügbar, Sitzung nicht gestartet")
            return
        }
        epochCounter &+= 1
        var fresh = Session(
            epoch: epochCounter, accountID: accountID, deviceName: deviceName, deviceID: deviceID,
            peers: PeerTable(ownDeviceID: deviceID)
        )
        fresh.lastRevision = (try? identity.loadRevision()) ?? nil
        if let stored = (try? identity.loadKey()) ?? nil {
            fresh.localKey = ActiveKey(data: stored)
        }
        session = fresh
        beginFetch(epoch: fresh.epoch)
        reevaluateLoops()
    }

    /// Beendet die Sitzung. Nach der Rückkehr schreibt und veröffentlicht kein Task mehr.
    public func stop() {
        stopSession()
    }

    /// Reset-Teilnehmer: laufende Arbeit abbrechen.
    public func cancelInFlightWork() {
        stopSession()
    }

    public func appBecameActive() async {
        foreground = true
        reevaluateLoops()
        _ = await fetchNow(reason: .foreground)
    }

    public func appWentBackground() {
        foreground = false
        reevaluateLoops()
    }

    // MARK: - Eigene Tätigkeit

    /// Der eigene Download (nur bei Verbindungsgrenze 1). `startedAt` kommt **unverändert** aus dem
    /// Claim des Koordinators — beide Seiten rechnen den Gleichstand aus denselben Zahlen.
    public func setOwnDownload(_ claim: PresenceClaim?) {
        guard ownDownload != claim else { return }
        ownDownload = claim
        ownActivityChanged()
    }

    var currentActivity: PresenceActivity {
        PresenceActivity(playback: ownPlayback, download: ownDownload)
    }

    func ownActivityChanged() {
        guard session != nil else { return }
        scheduleCoalescedWrite()
        reevaluateLoops()
    }

    // MARK: - Fremdbelegung

    /// Die jüngste Aufnahme zuerst, danach jede neue. Ein Konsument hält den Abruf im Takt, solange
    /// eine fremde Aktivität zu erwarten ist.
    public func occupancyUpdates() -> AsyncStream<PresenceOccupancySnapshot> {
        let observerID = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: PresenceOccupancySnapshot.self, bufferingPolicy: .bufferingNewest(1)
        )
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeObserver(observerID) }
        }
        observers[observerID] = continuation
        if let lastSnapshot { continuation.yield(lastSnapshot) }
        reevaluateLoops()
        return stream
    }

    /// Die zuletzt veröffentlichte Aufnahme **jetzt**, ohne auf einen Strom zu warten (B-860 PR 3a). Nach
    /// einem abgeschlossenen `fetchNow` ist sie konsistent; der Umweg über den Beobachterstrom käme
    /// dagegen womöglich erst danach an. `nil` ohne Sitzung — dann gibt es keinen Stand, auf den
    /// sich ein Hinweis stützen dürfte (eine leere Aufnahme nach dem Beenden zählt nicht).
    public func currentOccupancy() -> PresenceOccupancySnapshot? {
        guard session != nil else { return nil }
        return lastSnapshot
    }

    private func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
        reevaluateLoops()
    }

    // MARK: - Bedingungen und Sitzung

    func conditionsHold() -> Bool {
        isSyncEnabled() && ResetGate.refuse() == nil
    }

    func isCurrent(_ epoch: UInt64) -> Bool {
        session?.epoch == epoch
    }

    private func loadOrCreateDeviceID() throws -> PresenceDeviceID {
        if let existing = try identity.loadDeviceID() { return existing }
        try ResetGate.allowOrThrow()
        let created = PresenceDeviceID()
        try identity.saveDeviceID(created)
        return created
    }

    func stopSession() {
        cancelAllTasks()
        guard let ended = session else { return }
        session = nil
        publishEmptySnapshot(ownDeviceID: ended.deviceID)
    }

    func cancelAllTasks() {
        fetchTask?.cancel()
        fetchTask = nil
        fetchFollowUp = false
        writeTask?.cancel()
        writeTask = nil
        writeAgain = false
        writeForce = false
        writeRegistration = false
        coalesceTask?.cancel()
        coalesceTask = nil
        coalesceGeneration &+= 1
        cancelLoops()
    }

    /// Eine Bedingung der Laufzeit fiel weg (Sync aus, Reset-Sperre): Arbeit beenden, Tabelle leeren,
    /// leere Aufnahme veröffentlichen. Schlüssel und Kennung bleiben; der nächste Anlass setzt fort.
    func haltForCondition() {
        guard var current = session, !current.halted else { return }
        current.halted = true
        current.peers = PeerTable(ownDeviceID: current.deviceID)
        current.token = nil
        session = current
        cancelAllTasks()
        publishSnapshot()
        lifecycleHandler?(.halted)
    }

    // MARK: - Aufnahme

    func publishEmptySnapshot(ownDeviceID: PresenceDeviceID) {
        snapshotRevision &+= 1
        let snapshot = PresenceOccupancySnapshot(
            ownDeviceID: ownDeviceID.description, occupants: [], observedAt: clock(),
            revision: snapshotRevision
        )
        emit(snapshot)
    }

    private func emit(_ snapshot: PresenceOccupancySnapshot) {
        lastSnapshot = snapshot
        if recordsSnapshotHistory { snapshotHistory.append(snapshot) }
        for continuation in observers.values { continuation.yield(snapshot) }
    }

    /// Baut die Aufnahme aus der Peer-Tabelle. Die Revision wächst bei **jedem** Bauen; weil der
    /// Actor serialisiert und genau ein Strom je Konsument liefert, kommen sie geordnet an — der
    /// Guard im Koordinator ist die zweite Verteidigung.
    func publishSnapshot() {
        guard session != nil else { return }
        let now = clock()
        session?.peers.prune(now: now)
        guard let current = session else { return }
        snapshotRevision &+= 1
        let snapshot = PresenceOccupancySnapshot(
            ownDeviceID: current.deviceID.description,
            occupants: PresenceOccupancyFlattening.occupants(from: current.peers.activePeers(now: now)),
            observedAt: now, revision: snapshotRevision
        )
        emit(snapshot)
        reevaluateLoops()
    }

    /// Nur für Tests: wartet, bis Abruf und Schreibvorgänge im Moment nichts mehr tun.
    func settle() async {
        for _ in 0..<8 {
            if let fetchTask { _ = await fetchTask.value }
            if let writeTask { await writeTask.value }
            await Task.yield()
        }
    }
}

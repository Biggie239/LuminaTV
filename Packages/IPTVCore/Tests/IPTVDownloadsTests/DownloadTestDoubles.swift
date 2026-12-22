import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

// MARK: - Transport

/// Der Transport als Skript.
///
/// Er zeichnet `begin`, `cancel` und `acknowledge` **in Reihenfolge** auf, weil genau die
/// Reihenfolge Prüfgegenstand ist: „erst persistieren, dann abbrechen" und „die Quittung zuletzt"
/// sind Zusagen, die sich nur an der Abfolge belegen lassen, nicht am Endzustand.
actor DownloadTransportFake: DownloadTransporting {
    enum Call: Equatable {
        case begin(UUID)
        case cancel(UUID)
        case suspend(UUID)
        case acknowledge(DownloadSessionPool)
    }

    nonisolated let eventStream: DownloadFakeEventStreamBox

    private(set) var calls: [Call] = []
    private var alive: [DownloadSessionPool: Set<UUID>] = [:]
    private var cancelled: Set<UUID> = []
    private var emitsCancellationEvent = true
    /// Byte-Stände, die abweichend vom Vorgabebild gemeldet werden sollen.
    private var receivedBytes: [UUID: Int64?] = [:]
    /// Der Byte-Stand, der **ab der zweiten Abfrage** gilt — damit lässt sich exakt das Rennen
    /// herstellen, um das es geht: Die Vorprüfung sieht null, der Abbruch sieht Bytes.
    private var bytesAfterFirstQuery: [UUID: Int64] = [:]
    private var queriedBytes: Set<UUID> = []
    /// Für diese Versuche liefert die nächste Zurückstellung einen Fortsetzungsblock (B-859).
    private var resumableOnSuspend: Set<UUID> = []
    /// Versuche, zu denen der „Transport" gerade einen Block hält.
    private var heldResumeData: Set<UUID> = []
    /// Versuche, deren `begin` mit Fortsetzungsblock lief — die Naht, an der die Tests belegen,
    /// dass dieselbe Kennung fortgesetzt statt frisch gestartet wurde.
    private(set) var begunWithResume: Set<UUID> = []
    /// Bewusst NICHT in `calls`: Das Räumen geschieht an vielen Stellen, und die bestehenden Tests
    /// prüfen die Aufrufreihenfolge exakt.
    private(set) var discardedResumeData: [UUID] = []
    private var beginCreationGate: TestSignal?
    private(set) var isWaitingBeforeTaskCreation = false
    private var beginGate: TestSignal?
    private var cancelGate: TestSignal?
    private(set) var isWaitingInCancel = false
    /// Tor **nach** dem Abbruch unter Freigabe (B-907 PR 3b): Der Abbruch ist ausgesprochen, die
    /// Antwort an den Koordinator steht noch aus — dort fällt der Widerruf in S9c.
    private var afterSuspendGate: TestSignal?
    private(set) var isWaitingAfterSuspend = false
    /// Hält die `taskSuspended`-Meldung zurück, bis `releaseSuspensionEvent()` sie liefert (S9c2):
    /// Der echte Transport meldet erst, wenn Fortsetzungsblock und Rückruf beide da sind.
    private var defersSuspensionEvent = false
    private var deferredSuspensionEvents: [DownloadTransportEvent] = []

    init() {
        let (stream, continuation) = AsyncStream<DownloadTransportEvent>.makeStream()
        eventStream = DownloadFakeEventStreamBox(DownloadFakeEventStreamState(
            stream: stream, continuation: continuation, isFinished: false, onPrepared: nil
        ))
    }

    func setAlive(_ value: [DownloadSessionPool: Set<UUID>]) { alive = value }
    /// Die nächste Zurückstellung dieses Versuchs liefert (`true`) bzw. verweigert (`false`) einen
    /// Fortsetzungsblock.
    func setResumable(_ attemptID: UUID, _ value: Bool = true) {
        if value { resumableOnSuspend.insert(attemptID) } else { resumableOnSuspend.remove(attemptID) }
    }
    func holdsResumeData(_ attemptID: UUID) -> Bool { heldResumeData.contains(attemptID) }
    func setEmitsCancellationEvent(_ value: Bool) { emitsCancellationEvent = value }

    var begunAttempts: [UUID] {
        calls.compactMap { if case let .begin(id) = $0 { return id } else { return nil } }
    }

    var cancelledAttempts: [UUID] {
        calls.compactMap { if case let .cancel(id) = $0 { return id } else { return nil } }
    }

    func begin(attemptID: UUID, url: URL, allowsCellular: Bool) async -> Bool {
        guard !cancelled.contains(attemptID) else { return false }
        // Dieses eigene Tor liegt NACH der einmaligen Abbruchprüfung, aber VOR dem sichtbaren
        // Systemauftrag. Genau dort kann der echte URLSession-Transport einen Abbruch noch nicht
        // finden und den Auftrag unmittelbar danach trotzdem erzeugen.
        if let beginCreationGate {
            isWaitingBeforeTaskCreation = true
            await beginCreationGate.wait()
            isWaitingBeforeTaskCreation = false
        }
        calls.append(.begin(attemptID))
        if heldResumeData.remove(attemptID) != nil { begunWithResume.insert(attemptID) }
        // Das Tor macht das Fenster herstellbar, in dem die Netzlage wechselt, WÄHREND der
        // Systemauftrag entsteht — ohne es gäbe es diesen Fall im Test nicht.
        if let beginGate { await beginGate.wait() }
        return true
    }

    func setBeginCreationGate(_ signal: TestSignal?) { beginCreationGate = signal }
    func setBeginGate(_ signal: TestSignal?) { beginGate = signal }
    func setCancelGate(_ signal: TestSignal?) { cancelGate = signal }
    func setAfterSuspendGate(_ signal: TestSignal?) { afterSuspendGate = signal }
    func setDefersSuspensionEvent(_ value: Bool) { defersSuspensionEvent = value }

    /// Liefert die zurückgehaltenen `taskSuspended`-Meldungen und schaltet das Zurückhalten ab.
    func releaseSuspensionEvent() {
        defersSuspensionEvent = false
        let pending = deferredSuspensionEvents
        deferredSuspensionEvents = []
        for event in pending { _ = eventStream.withLock { $0.continuation.yield(event) } }
    }

    /// Der bedingte Abbruch (B-676): Er liest den Byte-Stand und bricht im selben Zug ab.
    ///
    /// Das Doppel bildet damit auch die Zusage nach, auf der die Korrektheit ruht — zwischen dem
    /// gelesenen Stand und dem Abbruch liegt nichts.
    func cancelIfWithoutBytes(
        attemptID: UUID, beyond baseline: Int64, permit: DownloadCancellationPermit?
    ) async -> DownloadCancellationOutcome {
        // Das Tor bildet die Einreihung auf die Delegate-Reihe: Der Coordinator ist frei, ein
        // Netzwechsel darf die Erlaubnis ungültig machen, bevor Lesen und Abbruch im selben
        // Block laufen.
        if let cancelGate {
            isWaitingInCancel = true
            await cancelGate.wait()
            isWaitingInCancel = false
        }
        guard let bytes = await receivedByteCount(attemptID: attemptID) else { return .noTask }
        guard bytes > baseline else {
            if let permit {
                guard permit.cancelIfValid({}) else { return .noLongerWanted }
                recordCancellation(attemptID: attemptID)
                return .cancelled
            }
            await cancel(attemptID: attemptID)
            return .cancelled
        }
        return .bytesArrived
    }

    func suspend(attemptID: UUID) async {
        if let cancelGate {
            isWaitingInCancel = true
            await cancelGate.wait()
            isWaitingInCancel = false
        }
        recordSuspension(attemptID: attemptID)
        if let afterSuspendGate {
            isWaitingAfterSuspend = true
            await afterSuspendGate.wait()
            isWaitingAfterSuspend = false
        }
    }

    /// Wie `cancelIfWithoutBytes`, nur dass das Ende als Zurückstellung gemeldet wird (B-859).
    func suspendIfWithoutBytes(
        attemptID: UUID, beyond baseline: Int64, permit: DownloadCancellationPermit?
    ) async -> DownloadCancellationOutcome {
        if let cancelGate {
            isWaitingInCancel = true
            await cancelGate.wait()
            isWaitingInCancel = false
        }
        guard let bytes = await receivedByteCount(attemptID: attemptID) else { return .noTask }
        guard bytes > baseline else {
            if let permit {
                guard permit.cancelIfValid({}) else { return .noLongerWanted }
            }
            recordSuspension(attemptID: attemptID)
            return .cancelled
        }
        return .bytesArrived
    }

    /// Die Zurückstellung unter Startfreigabe (B-907 PR 3b): Tor davor, Verbuchung **nur in
    /// `performIfValid`**, Tor danach. Wie im echten Transport spricht ein widerrufener Zugang den
    /// Abbruch nicht mehr aus.
    func suspendIfPermitted(
        attemptID: UUID, permit: PlaybackStartPermit
    ) async -> DownloadCancellationOutcome {
        if let cancelGate {
            isWaitingInCancel = true
            await cancelGate.wait()
            isWaitingInCancel = false
        }
        let taskExists = begunAttempts.contains(attemptID)
            || alive.values.contains { $0.contains(attemptID) }
        guard taskExists else { return .noTask }
        guard permit.performIfValid({ recordSuspension(attemptID: attemptID) }) else {
            return .noLongerWanted
        }
        if let afterSuspendGate {
            isWaitingAfterSuspend = true
            await afterSuspendGate.wait()
            isWaitingAfterSuspend = false
        }
        return .cancelled
    }

    func discardResumeData(attemptID: UUID) async {
        heldResumeData.remove(attemptID)
        discardedResumeData.append(attemptID)
    }

    private func recordSuspension(attemptID: UUID) {
        calls.append(.suspend(attemptID))
        let taskExists = begunAttempts.contains(attemptID)
            || alive.values.contains { $0.contains(attemptID) }
        // Anders als beim Abbruch KEINE Sperre für ein späteres `begin`: Der echte Transport führt
        // die Vormerkung getrennt von `cancellationRequests`, und genau das Fortsetzen derselben
        // Kennung ist der Zweck dieser Zurückstellung.
        let resumable = resumableOnSuspend.contains(attemptID)
        if resumable { heldResumeData.insert(attemptID) }
        if taskExists {
            let event = DownloadTransportEvent.taskSuspended(attemptID: attemptID, resumable: resumable)
            if defersSuspensionEvent {
                deferredSuspensionEvents.append(event)
            } else {
                _ = eventStream.withLock { $0.continuation.yield(event) }
            }
        }
    }

    /// Meldet den beendeten Abbruch **nur für einen Auftrag, den es wirklich gibt**.
    ///
    /// Das Doppel hat hier lange großzügiger gemeldet als jeder echte Transport melden könnte —
    /// und damit eine Fehlerklasse verdeckt: Ein Abbruch, der **vor** dem Systemauftrag
    /// angefordert wurde, bekam eine Meldung geschenkt, die den Zustand aufräumte. Ein
    /// vertragstreuer Adapter liefert Rückrufe nur zu existierenden Aufträgen; die Zeile bliebe
    /// dann für immer im Abbruch stehen und behielte den einzigen Platz.
    func cancel(attemptID: UUID) async {
        if let cancelGate {
            isWaitingInCancel = true
            await cancelGate.wait()
            isWaitingInCancel = false
        }
        recordCancellation(attemptID: attemptID)
    }

    private func recordCancellation(attemptID: UUID) {
        calls.append(.cancel(attemptID))
        heldResumeData.remove(attemptID)
        let taskExists = begunAttempts.contains(attemptID)
            || alive.values.contains { $0.contains(attemptID) }
        cancelled.insert(attemptID)
        if emitsCancellationEvent, taskExists {
            _ = eventStream.withLock { $0.continuation.yield(.taskCancelled(attemptID: attemptID)) }
        }
    }

    func aliveAttemptIDs() async -> [DownloadSessionPool: Set<UUID>] { alive }

    /// Der Byte-Stand, den das „System" für einen Versuch meldet (B-676).
    ///
    /// Vorgabe ist null für jeden begonnenen und noch nicht abgebrochenen Auftrag — genau das
    /// Bild, das die Erste-Byte-Frist abfangen soll. `nil` für alles andere, wie im Vertrag: Es
    /// gibt keinen solchen Auftrag.
    private var hintsByAttempt: [UUID: DownloadResumeHints] = [:]

    func setResumeHints(_ hints: DownloadResumeHints?, for attemptID: UUID) {
        hintsByAttempt[attemptID] = hints
    }

    func resumeHints(attemptID: UUID) async -> DownloadResumeHints? { hintsByAttempt[attemptID] }

    func receivedByteCount(attemptID: UUID) async -> Int64? {
        let alreadyQueried = queriedBytes.contains(attemptID)
        queriedBytes.insert(attemptID)
        if alreadyQueried, let arriving = bytesAfterFirstQuery[attemptID] { return arriving }
        if let override = receivedBytes[attemptID] { return override }
        let known = begunAttempts.contains(attemptID)
            || alive.values.contains { $0.contains(attemptID) }
        return known ? 0 : nil
    }

    func setReceivedByteCount(_ value: Int64?, for attemptID: UUID) {
        receivedBytes[attemptID] = value
    }

    func setBytesArrivingAfterFirstQuery(_ value: Int64, for attemptID: UUID) {
        bytesAfterFirstQuery[attemptID] = value
    }

    func acknowledgeBackgroundEvents(pool: DownloadSessionPool) async {
        calls.append(.acknowledge(pool))
    }
}

// MARK: - Auflösung

/// Der Resolver als Skript — mit **Tor**, damit der Abbruch mitten im Auflösen herstellbar ist.
///
/// Ohne das Tor gäbe es das Fenster im Test nicht: Der Coordinator ist genau dort reentrant, und
/// eine Zusage über dieses Fenster ohne Beleg wäre eine Behauptung.
actor ResolverFake: DownloadURLResolving {
    private var result: Result<URL, ResolveError> = .success(URL(string: "https://host.invalid/f.mp4")!)
    private var gate: TestSignal?
    private(set) var callCount = 0
    private(set) var resolvedItems: [PlayableItem] = []

    func setResult(_ value: Result<URL, ResolveError>) { result = value }
    func setGate(_ signal: TestSignal?) { gate = signal }

    func resolvePlayURL(
        item: PlayableItem, source: SourceSnapshot, allowsCellular: Bool
    ) async throws -> URL {
        callCount += 1
        resolvedItems.append(item)
        if let gate { await gate.wait() }
        return try result.get()
    }
}

// MARK: - Verbindungsgrenze

/// Die Verbindungsgrenze als Skript (B-859). Ohne Eintrag gilt jede Quelle als Zugang mit Grenze 1,
/// geschlüsselt mit der eigenen Kennung — so laufen die Tests der Zurückstellung unverändert.
actor ConnectionLimitProviderFake: ConnectionLimitProviding {
    private var limits: [UUID: ConnectionLimit] = [:]
    private(set) var asked: [UUID] = []
    /// Tor **in der Auskunft** (B-907 PR 3b): Der Erwerb einer Sperre liest die Grenze zuerst, und
    /// genau dort lässt sich ein Widerruf zwischen Auskunft und Zählercommit herstellen.
    private var gate: TestSignal?
    private(set) var isWaitingAtGate = false
    /// Hält erst den n-ten Aufruf **nach** `armGate` an (n = 1 ist der nächste). Ohne Scharfstellen
    /// hält jeder Aufruf am Tor, wie bisher.
    private var callsUntilGate: Int?

    func set(_ limit: ConnectionLimit, for sourceID: UUID) { limits[sourceID] = limit }
    func setGate(_ signal: TestSignal?) {
        gate = signal
        callsUntilGate = nil
    }

    /// Das Tor gilt erst für den `nth`-ten Aufruf ab jetzt (1-basiert).
    func armGate(_ signal: TestSignal, onCall nth: Int) {
        gate = signal
        callsUntilGate = nth
    }

    private func shouldHoldAtGate() -> Bool {
        guard let remaining = callsUntilGate else { return true }
        if remaining == 1 {
            callsUntilGate = Int.max
            return true
        }
        if remaining != Int.max { callsUntilGate = remaining - 1 }
        return false
    }

    func connectionLimit(forSource sourceID: UUID) async -> ConnectionLimit {
        asked.append(sourceID)
        if let gate, shouldHoldAtGate() {
            isWaitingAtGate = true
            await gate.wait()
            isWaitingAtGate = false
        }
        return limits[sourceID] ?? .single(account: sourceID.uuidString)
    }
}

// MARK: - Quellen

actor SourceProviderFake: DownloadSourceProviding {
    struct LookupFailure: Error {}

    private var snapshots: [UUID: SourceSnapshot] = [:]
    private var failingIDs: Set<UUID> = []
    /// Ohne diesen Zähler kann ein Test nicht unterscheiden, ob die Quelle geprüft wurde oder ob
    /// der Scheduler noch gar nicht so weit war — und würde grün melden, ohne etwas zu belegen.
    private(set) var lookupCount = 0

    func register(_ sourceID: UUID) {
        snapshots[sourceID] = SourceSnapshot(
            id: sourceID, kind: .m3uURL, displayName: "Testquelle",
            credentialRef: nil, createdAt: .now
        )
    }

    func forget(_ sourceID: UUID) { snapshots.removeValue(forKey: sourceID) }
    func fail(_ sourceID: UUID) { failingIDs.insert(sourceID) }
    /// Gegenstück zu `fail` — für **vorübergehende** Störungen (B-681). Ohne das konnte ein Test
    /// nur „kaputt" oder „heil" darstellen, nicht „war kaputt, ist wieder heil"; und genau darum
    /// geht es beim Wiederanlauf nach einer transienten Störung.
    func recover(_ sourceID: UUID) { failingIDs.remove(sourceID) }

    func source(id: UUID) async throws -> SourceSnapshot? {
        lookupCount += 1
        if failingIDs.contains(id) { throw LookupFailure() }
        return snapshots[id]
    }
}

// MARK: - Ablage mit eingestreuten Fehlern

/// Legt sich um die echte Ablage und lässt einzelne Methoden gezielt scheitern.
///
/// Als Dekorator statt als vollständiger Fake, damit die Tests weiterhin an echten Dateien messen
/// — ein Fake-Dateisystem würde genau die Fehlerklasse verdecken, für die es diese Tests gibt.
struct FailingFileStore: DownloadFileStoring {
    let base: any DownloadFileStoring
    var promoteFailure: DownloadFailureReason?
    var removeStagedFailure: DownloadFailureReason?
    var removeStoredFailure: DownloadFailureReason?
    var sweepFails = false

    func stage(from temporaryURL: URL, attemptID: UUID) throws {
        try base.stage(from: temporaryURL, attemptID: attemptID)
    }

    func promote(attemptID: UUID, to relativeFilePath: String, expectedByteCount: Int64?) throws -> Int64 {
        if let promoteFailure { throw DownloadFileStoreError(reason: promoteFailure) }
        return try base.promote(
            attemptID: attemptID, to: relativeFilePath, expectedByteCount: expectedByteCount
        )
    }

    func stagedFileExists(attemptID: UUID) -> Bool { base.stagedFileExists(attemptID: attemptID) }

    func storedFileExists(relativeFilePath: String) -> Bool {
        base.storedFileExists(relativeFilePath: relativeFilePath)
    }

    func storedFileURL(relativeFilePath: String) -> URL? {
        base.storedFileURL(relativeFilePath: relativeFilePath)
    }

    func storedByteCount(relativeFilePath: String) -> Int64 {
        base.storedByteCount(relativeFilePath: relativeFilePath)
    }

    func removeStagedFile(attemptID: UUID) throws {
        if let removeStagedFailure { throw DownloadFileStoreError(reason: removeStagedFailure) }
        try base.removeStagedFile(attemptID: attemptID)
    }

    func removeStoredFile(relativeFilePath: String) throws {
        if let removeStoredFailure { throw DownloadFileStoreError(reason: removeStoredFailure) }
        try base.removeStoredFile(relativeFilePath: relativeFilePath)
    }

    func sweep(keepingStagedAttempts: Set<UUID>, storedFileNames: Set<String>) throws {
        if sweepFails { throw DownloadFileStoreError(reason: .storageUnavailable) }
        try base.sweep(
            keepingStagedAttempts: keepingStagedAttempts, storedFileNames: storedFileNames
        )
    }
}

/// Protokolliert, was der Koordinator an die Anzeige meldet (B-678).
///
/// Eigener Spion statt `DownloadLiveProgress`: Der echte Speicher verwirft Rückschritte und
/// Duplikate — genau das, was hier zu BEOBACHTEN ist. Ein Test gegen ihn könnte nicht mehr
/// unterscheiden, ob eine Meldung nie ankam oder unterwegs zusammengefasst wurde.
@MainActor
final class ProgressSinkSpy: DownloadProgressSink {
    private(set) var reports: [(attemptID: UUID, bytes: Int64)] = []
    private(set) var cleared: [UUID] = []

    func record(bytes: Int64, forAttempt attemptID: UUID) {
        reports.append((attemptID, bytes))
    }

    func clear(attempt attemptID: UUID) {
        cleared.append(attemptID)
    }
}

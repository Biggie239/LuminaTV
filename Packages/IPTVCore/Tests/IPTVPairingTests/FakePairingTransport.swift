import Foundation
@testable import IPTVPairing

/// Test-Support: In-Memory-`PairingChannel`-Paare ohne echtes Netz (K3/W1) — die Coordinators werden
/// ausschließlich gegen dieses Fake end-to-end getestet; `NetworkPairingTransport` folgt in Task 6.
enum FakePairingTransport {
    static func connectedPair() -> (tv: any PairingChannel, phone: any PairingChannel) {
        let toTV = FakeQueue()
        let toPhone = FakeQueue()
        return (FakeChannel(incoming: toTV, outgoing: toPhone), FakeChannel(incoming: toPhone, outgoing: toTV))
    }

    /// Baut den `AsyncThrowingStream`, den `ReceiverCoordinator.run` konsumiert — aus mehreren
    /// Kanälen (K3: simuliert nacheinander eintreffende Verbindungen, inkl. Müll-Kanälen zuerst).
    static func stream(of channels: [any PairingChannel]) -> AsyncThrowingStream<any PairingChannel, Error> {
        AsyncThrowingStream { continuation in
            for channel in channels { continuation.yield(channel) }
            continuation.finish()
        }
    }

    /// Helfer für Regressionstests: liefert `channels`, ruft aber ABSICHTLICH NIE `finish()` —
    /// simuliert den echten Produktions-Strom (`NetworkPairingAdvertiser.advertise`), der bis zur
    /// Deadline/Cancellation offen bleibt. `stream(of:)` ruft dagegen sofort `finish()`, wodurch ein
    /// weiterer `iterator.next()`-Aufruf NACH dem letzten Kanal sofort `nil` liefert statt zu
    /// blockieren — genau das hat den `fillPool()`-Deadlock vor Tests verborgen. Die
    /// aufrufende Testfunktion muss die zurückgegebene `continuation` bis NACH der Auswertung halten
    /// und erst danach `finish()` aufrufen (Aufräumen), damit sie nicht vorzeitig dealloziert und der
    /// Stream über `onTermination` fälschlich terminiert.
    static func openEndedStream(
        of channels: [any PairingChannel]
    ) -> (
        stream: AsyncThrowingStream<any PairingChannel, Error>,
        continuation: AsyncThrowingStream<any PairingChannel, Error>.Continuation
    ) {
        let (stream, continuation) = AsyncThrowingStream<any PairingChannel, Error>.makeStream()
        for channel in channels { continuation.yield(channel) }
        return (stream, continuation)
    }
}

/// Ein-Element-Kanal, der auf `receive()` immer Müll liefert — simuliert eine Verbindung, die die
/// Sitzung nicht beenden darf (K3).
struct GarbageChannel: PairingChannel {
    let garbage: Data
    func send(_ data: Data) async throws {}
    func receive() async throws -> Data { garbage }
    func close() {} // Kein echtes Netz dahinter (W4) — nichts abzubauen.
}

/// Aktor-gepufferte FIFO-Warteschlange zwischen zwei `FakeChannel`s — `Sendable`-sicher.
///
/// Cancellation-sicher (B-520): Gewinnt im `ReceiverCoordinator` der Deadline-Timer den
/// Race in der `withThrowingTaskGroup` und ruft `group.cancelAll()`, muss eine gerade wartende
/// `receive()`-Continuation zeitnah mit `CancellationError` aufwachen — sonst wartet die strukturierte
/// Nebenläufigkeit beim impliziten Join am Ende des Task-Group-Bodys für immer auf den verwaisten
/// Verbindungs-Loop-Task, und `run()` hängt statt `.timedOut` zurückzugeben.
///
/// **Test-Fidelity-Fix (B-520, „unbegrenztes confirm-Await vs. Session-Lebenszyklus"):**
/// `close()` war vorher ein No-op — ein Kanal, den `SenderCoordinator`/`ReceiverCoordinator` bereits
/// als abgebaut betrachten (`defer { channel.close() }`), blieb für die JEWEILS ANDERE Seite
/// unsichtbar weiterhin offen. Damit verbarg das Fake genau die Klasse von Bug, die dieser Fix
/// behebt: ein Wächter-Task, der auf „die Gegenstelle hat geschlossen" wartet, hätte in Tests NIE
/// ein Signal bekommen, selbst wenn die Produktions-`NWConnection` (die bei `close()`/`deinit`
/// IMMER `cancel()` aufruft, s. `NetworkPairingTransport`) längst tot wäre. `close(error:)` bildet
/// jetzt TCP-getreu nach: gepufferte, aber noch nicht gelesene Daten werden ZUERST ausgeliefert
/// (Drain) — erst wenn der Puffer leer ist, wirft `receive()` `error`; bereits WARTENDE
/// Continuations werden sofort mit `error` bedient statt für immer zu hängen. Die Drain-Reihenfolge
/// ist zwingend: `SenderCoordinator.run`s `defer { channel.close() }` läuft unmittelbar NACHDEM das
/// letzte `.declined`/`.sealed`-Frame bereits im Puffer der Empfangsseite liegt (falls die
/// Empfangsseite es zu diesem Zeitpunkt noch nicht gelesen hat) — ohne Drain-vor-EOF würde dieses
/// bereits gesendete Frame durch das Close verloren gehen.
private actor FakeQueue {
    private var buffer: [Data] = []
    private var waiters: [UUID: CheckedContinuation<Data, Error>] = [:]
    private var waiterOrder: [UUID] = []
    /// Cancellation kann eintreffen, BEVOR die zugehörige Continuation registriert ist (Race zwischen
    /// `withTaskCancellationHandler`s `operation`- und `onCancel`-Zweig) — hier merken wir uns das, damit
    /// `register(id:continuation:)` sie sofort mit `CancellationError` statt mit einem Warten beantwortet.
    private var cancelledBeforeRegistration: Set<UUID> = []
    /// `nil` = noch offen. Gesetzt durch `close(error:)` — danach liefert `receive()` diesen Fehler,
    /// SOBALD der Puffer leer ist (Drain-vor-EOF, s. Typ-Doku).
    private var closeError: Error?

    func send(_ data: Data) {
        while !waiterOrder.isEmpty {
            let id = waiterOrder.removeFirst()
            guard let continuation = waiters.removeValue(forKey: id) else { continue } // schon storniert
            continuation.resume(returning: data)
            return
        }
        buffer.append(data)
    }

    func receive() async throws -> Data {
        if !buffer.isEmpty { return buffer.removeFirst() }
        if let closeError { throw closeError }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                register(id: id, continuation: continuation)
            }
        } onCancel: {
            Task { await self.cancel(id: id) }
        }
    }

    /// Idempotent (mehrfaches `close()` — z. B. sowohl über `SenderCoordinator.run`s `defer` ALS
    /// AUCH über einen expliziten Test-Aufruf — ist ein No-op nach dem ersten Mal, analog zu
    /// `NWConnectionPairingChannel`s `didClose`-Guard). Bereits WARTENDE Continuations werden sofort
    /// bedient statt erst beim nächsten `receive()`-Aufruf.
    func close(error: Error) {
        guard closeError == nil else { return }
        closeError = error
        let pending = waiters
        waiters = [:]
        waiterOrder = []
        cancelledBeforeRegistration = []
        pending.values.forEach { $0.resume(throwing: error) }
    }

    private func register(id: UUID, continuation: CheckedContinuation<Data, Error>) {
        if cancelledBeforeRegistration.remove(id) != nil {
            continuation.resume(throwing: CancellationError())
            return
        }
        if let closeError {
            continuation.resume(throwing: closeError)
            return
        }
        waiters[id] = continuation
        waiterOrder.append(id)
    }

    private func cancel(id: UUID) {
        guard let continuation = waiters.removeValue(forKey: id) else {
            cancelledBeforeRegistration.insert(id) // Cancellation kam vor der Registrierung an.
            return
        }
        waiterOrder.removeAll { $0 == id }
        continuation.resume(throwing: CancellationError())
    }
}

private struct FakeChannel: PairingChannel {
    let incoming: FakeQueue
    let outgoing: FakeQueue
    func send(_ data: Data) async throws { await outgoing.send(data) }
    func receive() async throws -> Data { try await incoming.receive() }
    /// Test-Fidelity-Fix (s. `FakeQueue`-Typ-Doku): ein echtes `NWConnection.cancel()` betrifft
    /// BEIDE Richtungen der TCP-Verbindung — propagiert deshalb an `incoming` UND `outgoing`, nicht
    /// nur an die Richtung, die diese Seite selbst beschreibt. `close()` bleibt SYNCHRON (Protokoll-
    /// Anforderung, `PairingChannel.close()`), die eigentliche Aktor-Mutation läuft deshalb — analog
    /// zu `FakeQueue.cancel(id:)` oben — über einen unstrukturierten `Task`, dessen Ausführung
    /// spätestens beim nächsten `await`-Punkt des Aufrufers greift.
    func close() {
        Task { await incoming.close(error: PairingTransportError.notFound) }
        Task { await outgoing.close(error: PairingTransportError.notFound) }
    }
}

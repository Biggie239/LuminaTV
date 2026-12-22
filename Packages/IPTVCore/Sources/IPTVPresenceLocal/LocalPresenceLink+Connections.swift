import Foundation
import IPTVPresence

/// Zustand einer Verbindung (modul-intern, vom Actor verwaltet).
struct LocalConnection {
    enum Phase: Equatable {
        /// Hello gesendet, das der Gegenseite steht aus.
        case awaitingHello
        /// Handschlag durch, eigene erste `presence` gesendet; die der Gegenseite steht aus.
        case awaitingFirstPresence
        /// Erste gültige `presence` der Gegenseite ist angenommen.
        case authenticated
    }

    struct PendingYield {
        let ticket: UInt64
        let continuation: CheckedContinuation<LocalYieldOutcome, Never>
        let timer: Task<Void, Never>
    }

    let id: Int
    let role: LocalLinkRole
    let channel: any LocalLinkChannel
    /// Nur beim Initiator bekannt: der Dienstname, zu dem wir verbunden haben.
    let serviceName: String?
    let ownNonce: Data
    let outbox: AsyncStream<Data>.Continuation
    var phase: Phase = .awaitingHello
    var peerNonce: Data?
    var peerDeviceID: PresenceDeviceID?
    var peerVersion = PresenceProtocol.currentVersion
    /// Der Schlüssel der Verbindung. Der erste versiegelte Rahmen der Gegenseite muss zu seiner `keyID`
    /// passen; damit ist die `keyID` für die Lebensdauer der Verbindung festgelegt.
    var key: LocalLinkKey?
    var sendSeq: UInt32 = 0
    var receiveSeq: UInt32 = 0
    var deadlineTask: Task<Void, Never>?
    var deadlineToken: UInt64 = 0
    var tasks: [Task<Void, Never>] = []
    var pendingYield: PendingYield?
    var incomingYieldActive = false
    /// Die laufende Antwort auf eine `yieldRequest` des Gegenübers (höchstens eine).
    var incomingYieldTask: Task<Void, Never>?

    var listenerNonce: Data? { role == .listener ? ownNonce : peerNonce }
    var initiatorNonce: Data? { role == .initiator ? ownNonce : peerNonce }
}

private struct LocalLinkAbort: Error {}

extension LocalPresenceLink {

    // MARK: - Aufnahme und Deckel

    /// Platz für eine weitere Verbindung? Ausgehende Versuche in der Luft zählen mit, sonst überschritte eine
    /// Welle gleichzeitiger Versuche die Deckel.
    func hasCapacity() -> Bool {
        let unauthenticated = connections.values.filter { $0.phase != .authenticated }.count + pendingConnects
        return connections.count + pendingConnects < LocalLinkLimits.maxConnections
            && unauthenticated < LocalLinkLimits.maxUnauthenticated
    }

    func accept(_ channel: any LocalLinkChannel, generation current: UInt64) {
        guard running, generation == current, hasCapacity() else {
            channel.close()
            return
        }
        admit(channel, role: .listener, serviceName: nil)
    }

    /// Legt die Verbindung an, sendet das Hello und startet Schreib- und Treiber-Task.
    func admit(_ channel: any LocalLinkChannel, role: LocalLinkRole, serviceName: String?) {
        nextConnectionID += 1
        let id = nextConnectionID
        let (stream, continuation) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .unbounded)
        var connection = LocalConnection(
            id: id, role: role, channel: channel, serviceName: serviceName,
            ownNonce: randomBytes(LocalHello.nonceLength), outbox: continuation
        )
        let hello = LocalHello(
            version: PresenceProtocol.currentVersion, nonce: connection.ownNonce, deviceID: ownDeviceID
        )
        // Das Hello ist das erste, was die Leitung sieht.
        if let body = try? hello.encoded(), let framed = try? PresenceFraming.frame(body) {
            continuation.yield(framed)
        }
        connection.tasks = [
            Task { [weak self] in
                for await data in stream {
                    do { try await channel.send(data) } catch {
                        await self?.close(id)
                        return
                    }
                }
            },
            Task { [weak self] in await self?.drive(id) }
        ]
        connections[id] = connection
    }

    /// Schließt eine Verbindung und räumt alles auf, was an ihr hängt. Idempotent; entfernt den Eintrag
    /// sofort, damit die Deckel nie veraltete Verbindungen mitzählen.
    func close(_ id: Int) {
        guard let connection = connections.removeValue(forKey: id) else { return }
        connection.deadlineTask?.cancel()
        connection.outbox.finish()
        connection.channel.close()
        for task in connection.tasks { task.cancel() }
        connection.incomingYieldTask?.cancel()
        if let pending = connection.pendingYield {
            pending.timer.cancel()
            pending.continuation.resume(returning: .unreachable)
        }
    }

    // MARK: - Fristen

    /// Setzt die Frist der Verbindung neu (Hello 3 s → erste Präsenz 3 s → Leerlauf 300 s). Ein später
    /// aufwachender, überholter Schlaf erkennt sich am Token und tut nichts.
    func armDeadline(_ id: Int, _ duration: Duration) {
        guard var connection = connections[id] else { return }
        connection.deadlineTask?.cancel()
        connection.deadlineToken &+= 1
        let token = connection.deadlineToken
        let sleep = self.sleep
        connection.deadlineTask = Task { [weak self] in
            do { try await sleep(duration) } catch { return }
            await self?.deadlineExpired(id, token: token)
        }
        connections[id] = connection
    }

    private func deadlineExpired(_ id: Int, token: UInt64) {
        guard connections[id]?.deadlineToken == token else { return }
        close(id)
    }

    // MARK: - Treiber

    /// Ein Treiber je Verbindung: Handschlag, dann Empfangsschleife. Jeder Fehler beendet sie still.
    func drive(_ id: Int) async {
        guard let channel = connections[id]?.channel else { return }
        var reader = LocalFrameReader()
        armDeadline(id, timing.helloDeadline)
        do {
            try await performHandshake(id, channel: channel, reader: &reader)
            while true {
                let body = try await reader.next(from: channel, maximumBody: PresenceFraming.maxFrameLength)
                try await handleFrame(id, body: body)
            }
        } catch {
            // Bewusst still: kein Log, keine Antwort (Entwurf Abschnitt 4).
        }
        close(id)
    }

    /// Wirft den einzigen Abbruchgrund dieses Moduls: eine Protokollverletzung.
    func violation() -> any Error { LocalLinkAbort() }
}

import Foundation
import IPTVPresence

extension LocalPresenceLink {

    // MARK: - Senden

    /// Versiegelt eine Nachricht und reiht sie in die serielle Ausgangsschlange der Verbindung ein. Die
    /// Reihenfolge der Schlange ist die der `seq`; ein zweiter Schreiber könnte sie vertauschen.
    func send(_ message: PresenceMessage, on id: Int) throws {
        guard let connection = connections[id], let key = connection.key, let listener = connection.listenerNonce,
              let initiator = connection.initiatorNonce else { throw violation() }
        guard connection.sendSeq < UInt32.max else { throw violation() }
        let seq = connection.sendSeq + 1
        // Rahmen tragen immer die eigene Version; der Empfänger prüft sie gegen das Hello des Senders.
        let version = PresenceProtocol.currentVersion
        let aad = LocalLinkAAD.make(
            senderRole: connection.role, listenerNonce: listener, initiatorNonce: initiator,
            sender: ownDeviceID, seq: seq
        )
        let plaintext = try PresenceMessageCodec.encode(message, version: version)
        let sealed = try PresenceSealing.seal(
            plaintext, kind: message.kind, key: key.key, extraAAD: aad, version: version
        )
        let framed = try PresenceFraming.frame(LocalFrame(kind: message.kind, seq: seq, sealed: sealed).encoded())
        connections[id]?.sendSeq = seq
        connection.outbox.yield(framed)
    }

    // MARK: - Empfangen

    /// Prüft und verarbeitet einen versiegelten Rahmen. Jede Verletzung wirft; der Treiber schließt still.
    func handleFrame(_ id: Int, body: Data) async throws {
        guard let connection = connections[id], connection.phase != .awaitingHello,
              let key = connection.key, let listener = connection.listenerNonce,
              let initiator = connection.initiatorNonce, let peer = connection.peerDeviceID else {
            throw violation()
        }
        guard let frame = LocalFrame.decode(body) else { throw violation() }
        // `seq` zählt je Richtung lückenlos ab 1 (TCP verliert nichts): gleich oder kleiner heißt Wiederholung
        // oder Umordnung, eine Lücke heißt, dass ein Rahmen unterschlagen wurde.
        guard connection.receiveSeq < UInt32.max, frame.seq == connection.receiveSeq + 1 else { throw violation() }
        guard frame.sealed.keyID == key.keyID else {
            // Fremde keyID. Beim **ersten** Rahmen ist das ein Hinweis auf einen Schlüsselwechsel (das Center
            // darf nachholen); später in derselben Verbindung ist es schlicht ein Verstoß.
            if connection.phase == .awaitingFirstPresence { await reportForeignKey(id, keyID: frame.sealed.keyID) }
            throw violation()
        }
        guard frame.sealed.version == connection.peerVersion else {
            throw violation()
        }
        let aad = LocalLinkAAD.make(
            senderRole: connection.role == .initiator ? .listener : .initiator,
            listenerNonce: listener, initiatorNonce: initiator, sender: peer, seq: frame.seq
        )
        let plaintext: Data
        let message: PresenceMessage
        do {
            plaintext = try PresenceSealing.open(Data.self, from: frame.sealed, kind: frame.kind, key: key.key, extraAAD: aad)
            message = try PresenceMessageCodec.decode(plaintext)
        } catch {
            throw violation()
        }
        guard message.kind == frame.kind, connections[id] != nil else { throw violation() }
        connections[id]?.receiveSeq = frame.seq
        try await dispatch(message, on: id, from: peer, phase: connection.phase)
    }

    private func dispatch(
        _ message: PresenceMessage, on id: Int, from peer: PresenceDeviceID, phase: LocalConnection.Phase
    ) async throws {
        switch (phase, message) {
        case (.awaitingFirstPresence, .presence(let payload)):
            // Der erste Rahmen ist zwingend `presence` und gehört dem Gerät, das im Hello stand.
            guard payload.deviceID == peer else { throw violation() }
            evictOldestIfFull(for: peer, excluding: id)
            connections[id]?.phase = .authenticated
            try await accepted(payload, on: id)
        case (.authenticated, .presence(let payload)):
            guard payload.deviceID == peer else { throw violation() }
            try await accepted(payload, on: id)
        case (.authenticated, .yieldRequest(let account, _)):
            armDeadline(id, timing.idleTimeout)
            try startIncomingYield(account: account, on: id, from: peer)
        case (.authenticated, .yieldReply(let result)):
            armDeadline(id, timing.idleTimeout)
            try resolveYield(on: id, with: result)
        default:
            throw violation()
        }
    }

    private func accepted(_ payload: PresencePayload, on id: Int) async throws {
        armDeadline(id, timing.idleTimeout)
        await ports.ingest(payload, clock())
        guard connections[id] != nil else { throw violation() }
    }

    /// Höchstens `maxPerPeer` authentifizierte Verbindungen je Gerät. Eine **neue, schlüsselgeprüfte**
    /// Verbindung verdrängt die älteste desselben Geräts, statt selbst abgewiesen zu werden: Halboffene
    /// Verbindungen nach einem WLAN-Verlust blockierten sonst den Wiederaufbau bis zum Leerlauf (300 s).
    private func evictOldestIfFull(for peer: PresenceDeviceID, excluding id: Int) {
        let existing = connections.values.filter {
            $0.id != id && $0.phase == .authenticated && $0.peerDeviceID == peer
        }.map(\.id).sorted()
        guard existing.count >= LocalLinkLimits.maxPerPeer else { return }
        for old in existing.prefix(existing.count - LocalLinkLimits.maxPerPeer + 1) { close(old) }
    }

    // MARK: - Fremde keyID

    /// Meldet eine fremde `keyID` an das Center — höchstens einmal je `mismatchReportInterval`, egal von
    /// wie vielen Verbindungen: Eine fremde Installation im WLAN darf uns nicht gegen CloudKit hämmern.
    ///
    /// Zuerst der aktuelle Schlüssel: Entspricht die „fremde“ keyID ihm, ist die Verbindung bloß veraltet
    /// (unser eigener Schlüsselwechsel kam dazwischen) — dann wird nur geschlossen, nichts gemeldet.
    /// Hat das Center nachgeholt und die `keyID` bleibt fremd, wird der Dienst für die Sitzung gemerkt
    /// (nur der Initiator kennt ihn) und nie wieder verbunden. Kein Log.
    ///
    /// **Der Listener sperrt bewusst nicht nach der Klartext-deviceID** aus dem Hello: Sie ist fälschbar, und ein
    /// eigenes Gerät mit noch altem Schlüssel muss nach dem Nachholen wieder durchkommen.
    func reportForeignKey(_ id: Int, keyID: String) async {
        let name = connections[id]?.serviceName
        guard await ports.currentKey()?.keyID != keyID else { return }
        let now = clock()
        if let last = lastMismatchReport, now >= last, now.timeIntervalSince(last) < timing.mismatchReportInterval {
            return
        }
        lastMismatchReport = now
        guard await ports.keyIDMismatch(keyID) == .completed else { return }
        // Nach dem Nachholen entscheidet der aktuelle Schlüssel: Übernahme heißt „Gegenüber war richtig“.
        let current = await ports.currentKey()
        if running, let name, current?.keyID != keyID { foreignServices.insert(name) }
    }
}

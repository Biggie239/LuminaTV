import Foundation

// MARK: - B-525 Task 6: Draft-Sitzungen (additiv, v2)
//
// Eigene Datei statt einer wachsenden Erweiterung von `ReceiverCoordinator.swift` — dieselbe
// file_length-Aufteilung wie im App-Bestand (`SourceEditView`/`HomeScreen`-Familien: Screen/Logik
// hier, Erweiterung dort, reine strukturelle Trennung, keine Verhaltensänderung). `ChannelSource`/
// `NegotiationTuning`/`NegotiationFailure` wurden dafür in `ReceiverCoordinator.swift` von
// `private` auf Modul-Sichtbarkeit (kein Zugriffsmodifikator) angehoben — eine reine
// Sichtbarkeits-Weitung ohne jede Verhaltensänderung.
//
// Spiegelt `run`/`negotiateConcurrently`/`negotiate` (`ReceiverCoordinator.swift`) 1:1 im Aufbau
// (derselbe gehärtete Event-Loop, dieselben Bausteine), aber für Draft-Sitzungen: statt fester
// `sourceID`s fordert die TV eine von mehreren `PairingDraftKind`s an (`.needDraft` statt `.need`)
// und öffnet die `.sealed`-Nutzlast als `PairingDraftPayload` statt `PairingPayload`, MIT
// explizitem `version: PairingProtocol.draftVersion` (2) — dieselbe Krypto (`PairingCrypto.open`/
// `verifyControl`), nur mit der v2-Domain-Separation (s. `PairingCrypto.symmetricKey`/
// `controlContext`: `version` fließt dort bereits als Parameter ein, unverändert).
//
// Bewusst DUPLIZIERT statt generalisiert: die klassische Verhandlung in `ReceiverCoordinator.swift`
// bleibt dadurch BYTE-IDENTISCH unberührt (B-520-Regressionsschutz ist Pflicht) — keine gemeinsame
// generische Abstraktion, die beide Pfade gleichzeitig verändern könnte.
public enum PairingDraftReceiveOutcome: Sendable, Equatable {
    case succeeded(PairingDraftPayload)
    case declined
    case timedOut
}

extension ReceiverCoordinator {
    /// Was eine Draft-Sitzung festlegt: erlaubte Arten, Schlüsselpaar, Sitzung und QR-Fassung (B-909 PR 4).
    private struct DraftSession: Sendable {
        let acceptedKinds: Set<PairingDraftKind>
        let receiver: PairingKeyPair
        let sessionID: UUID
        let version: UInt8
    }

    private enum DraftEvent: Sendable {
        case accepted((any PairingChannel)?)
        case negotiated(PairingDraftReceiveOutcome?)
    }

    /// TV-Rolle für Draft-Sitzungen (v2) — Gegenstück zu `run(neededSourceIDs:...)`
    /// (`ReceiverCoordinator.swift`). `acceptedKinds` bestimmt, welche `PairingDraftPayload.kind`-
    /// Werte diese Sitzung annimmt: eine Singleton-Menge für kind-gebundene Sitzungen (3b/4b-Karte,
    /// 5e-TMDB-Weg), `{.m3u, .xtream}` für die noch offene Typ-Wahl (3a-Fullscreen „Vom iPhone
    /// übertragen").
    public static func runDraft(
        acceptedKinds: Set<PairingDraftKind>,
        receiver: PairingKeyPair,
        sessionID: UUID,
        channels: AsyncThrowingStream<any PairingChannel, Error>,
        deadline: Date,
        perConnectionTimeout: TimeInterval = 10,
        maxConcurrentConnections: Int = 6,
        version: UInt8 = PairingProtocol.draftVersion
    ) async throws -> PairingDraftReceiveOutcome {
        // B-822 (PR 5b): `.tmdbKey` wird nicht mehr angenommen. Bliebe nach dem Filtern nichts übrig,
        // gibt es nichts zu empfangen: sauber `.declined`, ohne Listener und ohne Wartezeit.
        // B-909 PR 4: zusätzlich auf die Arten der Sitzungsfassung zugeschnitten (`version`: 2 = Quellen,
        // 3 = MDBList-Schlüssel) — die Fassung des QR, den diese Sitzung zeigt, bestimmt auch die
        // Schlüsselableitung beim Öffnen.
        let acceptedKinds = acceptedKinds.intersection(PairingDraftKind.supported(forVersion: version))
        guard !acceptedKinds.isEmpty else { return .declined }
        return try await withThrowingTaskGroup(of: PairingDraftReceiveOutcome.self) { group in
            group.addTask {
                try await negotiateDraftConcurrently(
                    session: DraftSession(
                        acceptedKinds: acceptedKinds, receiver: receiver, sessionID: sessionID, version: version
                    ),
                    channels: channels,
                    tuning: NegotiationTuning(
                        perConnectionTimeout: perConnectionTimeout, maxConcurrentConnections: maxConcurrentConnections
                    )
                )
            }
            group.addTask {
                let remaining = max(0, deadline.timeIntervalSinceNow)
                try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
                return .timedOut
            }
            let first = try await group.next() ?? .timedOut
            group.cancelAll() // K4: räumt Listener/offene Verbindungsversuche ab, wie `run` oben.
            return first
        }
    }

    /// Identischer Event-Loop-Aufbau zu `negotiateConcurrently` (`ReceiverCoordinator.swift`) — s.
    /// dortige Typ-Doku für die volle Historie (nebenläufige Verhandlungen, Verteiler-Deadlock). Nur die verhandelte
    /// Nachricht (`.needDraft` statt `.need`) und der Ergebnistyp unterscheiden sich.
    private static func negotiateDraftConcurrently(
        session: DraftSession,
        channels: AsyncThrowingStream<any PairingChannel, Error>,
        tuning: NegotiationTuning
    ) async throws -> PairingDraftReceiveOutcome {
        let source = ChannelSource(channels)

        return try await withThrowingTaskGroup(of: DraftEvent.self) { group in
            var active = 0
            var exhausted = false
            var pending: (any PairingChannel)?
            defer { pending?.close() }

            func startNegotiation(_ channel: any PairingChannel) {
                active += 1
                group.addTask {
                    .negotiated(try? await negotiateDraft(
                        channel: channel, session: session,
                        perConnectionTimeout: tuning.perConnectionTimeout
                    ))
                }
            }

            func startAcceptor() {
                group.addTask { .accepted(try await source.next()) }
            }

            startAcceptor()
            while let event = try await group.next() {
                switch event {
                case .accepted(let channel):
                    guard let channel else {
                        exhausted = true
                        continue
                    }
                    if active < tuning.maxConcurrentConnections {
                        startNegotiation(channel)
                        startAcceptor()
                    } else {
                        pending = channel
                    }
                case .negotiated(let outcome):
                    if let outcome {
                        group.cancelAll()
                        return outcome
                    }
                    active -= 1
                    if let parked = pending {
                        pending = nil
                        startNegotiation(parked)
                        if !exhausted { startAcceptor() }
                    }
                }
            }
            return .timedOut
        }
    }

    /// Identischer Zweiphasen-Aufbau zu `negotiate` (`ReceiverCoordinator.swift`, Phase 1:
    /// authentifiziertes `.ack` mit kurzem `perConnectionTimeout`; Phase 2: unbegrenztes Warten auf
    /// `.sealed`/`.declined`) — hier zusätzlich mit einer dritten Prüfung nach dem Öffnen: die
    /// empfangene `PairingDraftPayload.kind` muss in `acceptedKinds` liegen, sonst wird die
    /// Verbindung wie Müll behandelt (Härtung gegen eine Gegenstelle, die zwar gültig
    /// authentifiziert, aber einen nicht angeforderten Inhalt sendet — s. `PairingDraftTests.
    /// draftReceiverIgnoresConnectionSendingUnacceptedKindThenSecondConnectionSucceeds`).
    private static func negotiateDraft(
        channel: any PairingChannel, session: DraftSession, perConnectionTimeout: TimeInterval
    ) async throws -> PairingDraftReceiveOutcome {
        let (acceptedKinds, receiver, sessionID, version) =
            (session.acceptedKinds, session.receiver, session.sessionID, session.version)
        defer { channel.close() }
        try await channel.send(PairingMessage.needDraft(kinds: acceptedKinds, sessionID: sessionID).encoded())

        try await PairingTimeout.run(seconds: perConnectionTimeout) {
            switch try PairingMessage.decoded(from: try await channel.receive()) {
            case .ack(let senderPublicKey, let tag):
                try PairingCrypto.verifyControl(
                    kind: .ack, senderPublicKey: senderPublicKey, tag: tag, receiver: receiver,
                    sessionID: sessionID, version: version
                )
            case .need, .sealed, .declined, .needDraft:
                throw NegotiationFailure.notThisConnection
            }
        }

        switch try PairingMessage.decoded(from: try await channel.receive()) {
        case .declined(let messageSessionID):
            guard messageSessionID == sessionID else { throw NegotiationFailure.notThisConnection }
            return .declined
        case .sealed(let senderPublicKey, let messageSessionID, let ciphertext):
            guard messageSessionID == sessionID else { throw NegotiationFailure.notThisConnection }
            let clear = try PairingCrypto.open(
                sealed: ciphertext, senderPublicKey: senderPublicKey, receiver: receiver,
                sessionID: sessionID, version: version
            )
            let payload = try PairingDraftPayload.decoded(from: clear)
            guard acceptedKinds.contains(payload.kind) else { throw NegotiationFailure.notThisConnection }
            return .succeeded(payload)
        case .ack, .need, .needDraft:
            throw NegotiationFailure.notThisConnection
        }
    }
}

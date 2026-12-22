import Foundation

public enum PairingSessionError: Error, Equatable {
    /// O1: die vom TV in `.need` genannte `sessionID` weicht von der im gescannten QR ab — falsches
    /// Gerät oder eine bereits abgelaufene/neu erzeugte Sitzung (TV hat „Neu anzeigen" gedrückt,
    /// W3). Klarer Fehler statt eines stillen Fehlschlags erst nach dem Senden.
    case sessionMismatch
    case unexpectedMessage
    /// `connect(to:)` KANN gegen eine Gegenstelle gelingen, die die
    /// TCP/Bonjour-Verbindung annimmt, aber NIE die erste `.need`-Nachricht sendet — ein veralteter
    /// oder gefälschter LAN-Dienst, oder eine gequeuete Verbindung, während die TV gerade mit einem
    /// ANDEREN Peer beschäftigt ist. Der iOS-Aufrufer (`CredentialPairingScanView.pair(with:)`)
    /// begrenzt nur den vorangehenden `connect`-Schritt mit `PairingTimeout` — ohne diesen eigenen,
    /// typisierten und wiederholbaren Fehler bliebe „Verbinde…" sonst für immer stehen. Symmetrisch
    /// zum kurzen Pro-Verbindung-Zeitlimit auf der Empfangsseite (s. `ReceiverCoordinator.negotiate`,
    /// dort begrenzt bis `.ack`; hier bis `.need`).
    case handshakeTimedOut
}

/// Ergebnis eines Sende-Laufs (K2-Fix). Vorher gaben ZWEI verschiedene Ausgänge dasselbe `[]`
/// zurück — „nichts Passendes gefunden" (kein Fehler, informativ) und „Nutzerin hat am iPhone
/// abgelehnt" — wodurch die UI nach einem bewussten „Abbrechen" fälschlich „Nichts zu übertragen."
/// meldete. Die drei Fälle sind jetzt unterscheidbar und mappen 1:1 auf eigene Texte im Aufrufer.
public enum SenderOutcome: Equatable, Sendable {
    /// Erfolgreich versiegelt und gesendet — die tatsächlich übertragenen `sourceID`s.
    case sent([UUID])
    /// Nutzerin hat die Bestätigung am iPhone abgelehnt (Dialog-Button oder System-Dismiss).
    case declined
    /// Design: nichts Passendes gefunden (keine der benötigten Quellen lokal verfügbar) —
    /// informativ, kein Fehler, keine Nutzer-Bestätigung wurde je angefragt.
    case nothingToSend
    /// STRUKTURELL, B-520: die Gegenstelle hat
    /// die Verbindung WÄHREND der (potenziell beliebig langen) Bestätigungsphase beendet — deckt
    /// JEDEN fernen Verbindungs-Schluss in diesem Fenster ab (Gesamt-Deadline der TV, „Neu
    /// anzeigen", TV-Screen verlassen, eine ANDERE Verbindung hat die Sitzung gewonnen, TV-Absturz).
    /// Normaler Endzustand, KEIN Fehler/`PairingSessionError` — die Nutzerin hat schlicht zu lange
    /// gebraucht oder die TV-Sitzung existiert nicht mehr. Vorher wartete `run` hier UNBEGRENZT: die
    /// Empfangsseite schließt ihre Verbindung in diesem Fall bereits zuverlässig, aber niemand hörte
    /// je auf dem Socket, also blieb der Bestätigungsdialog auf einer toten Session für immer offen.
    case expired
}

/// iPhone-Rolle: wartet auf `.need`, prüft die Sitzung SOFORT, holt Nutzer-Bestätigung, versiegelt
/// und sendet — oder lehnt sauber ab (W5).
public enum SenderCoordinator {
    public static func run(
        info: QRHandshakeInfo,
        availableSecrets: [UUID: Data],
        channel: any PairingChannel,
        // Kurzes Zeitlimit NUR für das Warten auf die ERSTE `.need`-Nachricht
        // (bis inkl. ihrer Validierung unten). Default symmetrisch zu `ReceiverCoordinator.run`s
        // `perConnectionTimeout` (ebenfalls 10 s) — parametrisiert aus demselben Grund: Tests
        // injizieren eine kurze Zeit, ohne je zehn Sekunden je Timeout-Test warten zu müssen.
        handshakeTimeout: TimeInterval = 10,
        // B-520/B-531: `confirm` darf jetzt WERFEN — der Aufrufer
        // (`CredentialPairingScanView.confirmTransfer`) wirft `CancellationError`, wenn die
        // Bestätigung durch eine Task-Cancellation statt durch eine explizite Nutzer-Ablehnung
        // aufgelöst wurde (s. `ConfirmationResolution`-Doku). Der Guard unten propagiert diesen
        // Fehler dann UNGEFANGEN nach oben, statt ihn wie eine Ablehnung zu behandeln.
        //
        // `@escaping` (STRUKTURELL-Fix, B-520): `confirm` wandert in den
        // Haupt-Kind-Task von `raceConfirmationAgainstChannelClose`s `withThrowingTaskGroup` — dieser
        // Kind-Task lebt über den Rückkehrpunkt der jeweiligen Funktion hinaus, solange die Gruppe
        // läuft, daher escaping.
        // B-953: Freigabe der Übergabe des versiegelten Frames, geprüft im selben Schritt wie die
        // Einreichung (`PairingHandoffGate`). Pflichtangabe; ohne Schutzgrenze ausdrücklich `.unrestricted`.
        handoffGate: PairingHandoffGate,
        confirm: @escaping @Sendable (_ sourceIDs: [UUID]) async throws -> Bool
    ) async throws -> SenderOutcome {
        // W4: der Kanal wird in JEDEM Ausgang (gesendet, abgelehnt, Fehler) sofort abgebaut, statt
        // auf einen nicht-deterministischen `deinit`-Zeitpunkt zu warten.
        defer { channel.close() }

        // Nur das Warten auf die ERSTE `.need`-Nachricht bekommt ein kurzes Zeitlimit — eine
        // Gegenstelle, die die Verbindung annimmt, aber nie antwortet, blockiert damit nur
        // `handshakeTimeout` statt für immer (s. `PairingSessionError.handshakeTimedOut`-Doku). Die
        // anschließende Nutzer-Bestätigung (`confirm` unten, bis `.sealed`/`.declined`) bleibt bewusst
        // UNBEGRENZT — das war die Regression, die der `.ack`-Fix oben bereits einmal beheben musste;
        // sie darf hier nicht zurückkommen.
        let firstMessage: PairingMessage
        do {
            firstMessage = try await PairingTimeout.run(seconds: handshakeTimeout) {
                try PairingMessage.decoded(from: try await channel.receive())
            }
        } catch PairingTransportError.timedOut {
            throw PairingSessionError.handshakeTimedOut
        }
        guard case .need(let neededSourceIDs, let sessionID) = firstMessage else {
            throw PairingSessionError.unexpectedMessage
        }
        guard sessionID == info.sessionID else { throw PairingSessionError.sessionMismatch }

        let toSend = PairingSelection.secretsToSend(needed: Set(neededSourceIDs), available: availableSecrets)
        guard !toSend.isEmpty else { return .nothingToSend }

        // Unmittelbar VOR dem Aufruf von `confirm` — der den
        // Bestätigungsdialog zeigt und beliebig lange auf den Tap wartet — bekommt die TV ein
        // `.ack`. Das befreit die anstehende Wartezeit vom kurzen `perConnectionTimeout` der
        // Empfangsseite (s. `ReceiverCoordinator.negotiate`): erst NACH diesem `.ack` wartet die TV
        // ohne kurzes Zeitlimit, nur noch bis zur Gesamt-Deadline, auf `.sealed`/`.declined`. Ohne
        // dieses Signal schloss die TV den Kanal nach `perConnectionTimeout`, während die Nutzerin
        // noch tippte — dieses `.send` würde dann in einen toten Socket laufen.
        //
        // Sicherheits-Audit: das `.ack` ist seitdem kryptografisch authentifiziert (s.
        // `PairingMessage.ack`-Doku) statt eines reinen `sessionID`-Echos — `authenticateControl`
        // bindet den frischen ephemeren Sender-Key über ECDH an `info.receiverPublicKey`, den
        // Public-Key AUS DEM QR, den ein Gerät ohne Scan nicht kennt.
        let ackAuth = try PairingCrypto.authenticateControl(
            kind: .ack, toReceiverPublicKey: info.receiverPublicKey, sessionID: info.sessionID, version: info.version
        )
        try await channel.send(
            PairingMessage.ack(senderPublicKey: ackAuth.senderPublicKey, tag: ackAuth.tag).encoded()
        )

        // STRUKTURELL, B-520: die anschließende
        // Bestätigung darf zwar weiterhin so lange dauern, wie die Nutzerin braucht — sie darf aber
        // nicht mehr UNBEGRENZT auf eine Gegenstelle warten, die es gar nicht mehr gibt. `race`
        // deckt genau das ab, s. `raceConfirmationAgainstChannelClose`-Doku.
        return try await raceConfirmationAgainstChannelClose(
            info: info, toSend: toSend, channel: channel, handoffGate: handoffGate, confirm: confirm
        )
    }

    /// Kind-Task-Ergebnis des Races in `raceConfirmationAgainstChannelClose`.
    private enum RaceEvent: Sendable {
        /// Der Haupt-Task (`confirm` + der anschließende `.declined`/`.sealed`-Send) ist fertig.
        case mainFinished(SenderOutcome)
        /// Der Wächter-`receive()`-Aufruf ist beendet — durch Daten ODER einen Fehler, beides
        /// bedeutet hier gleichermaßen „die Gegenstelle ist weg" (s. Doku unten).
        case channelClosed
    }

    /// Race zwischen der (potenziell beliebig langen) Nutzer-Bestätigung inkl. ihres Sende-Schritts
    /// und einem Wächter, der die Gegenstelle auf Verbindungsschluss beobachtet.
    ///
    /// **KRITISCHER HAZARD:** der Haupt-Task umfasst `confirm` UND den anschließenden
    /// `.declined`/`.sealed`-Send — NICHT nur `confirm` allein.
    /// `NWConnectionPairingChannel.receive()`s `onCancel`-Handler ruft `connection.cancel()` auf;
    /// würde der Wächter bereits abgebrochen, SOBALD `confirm` (isoliert) zurückkehrt, killte genau
    /// das die Verbindung, BEVOR das `.sealed`-Frame das Netz erreicht — eine Regression des
    /// Happy-Path, den `delayedConfirmationStillSucceedsWithShortPerConnectionTimeout`
    /// (`PairingCoordinatorEndToEndTests`) bewacht.
    private static func raceConfirmationAgainstChannelClose(
        info: QRHandshakeInfo,
        toSend: [UUID: Data],
        channel: any PairingChannel,
        // `@escaping`: `group.addTask { ... }` unten erfasst `confirm` in einem escaping Closure
        // (der Kind-Task lebt über den Rückkehrpunkt dieser Funktion hinaus, solange die Gruppe läuft).
        handoffGate: PairingHandoffGate,
        confirm: @escaping @Sendable (_ sourceIDs: [UUID]) async throws -> Bool
    ) async throws -> SenderOutcome {
        try await withThrowingTaskGroup(of: RaceEvent.self) { group in
            group.addTask {
                .mainFinished(try await confirmAndSend(
                    info: info, toSend: toSend, channel: channel, handoffGate: handoffGate, confirm: confirm
                ))
            }
            group.addTask {
                // Wächter: EIN einziger `receive()`-Aufruf. Die Empfangsseite sendet nach dem `.ack`
                // nichts mehr, außer ihr eigener Kanal endet (Gesamt-Deadline, „Neu anzeigen", Screen
                // verlassen, eine ANDERE Verbindung gewann, TV-Absturz) — JEDES Ende dieses Aufrufs
                // (Daten ODER Fehler) ist deshalb gleichermaßen das Signal „Kanal tot". Dieser Task
                // wirft selbst NIE, damit ein simpler Fehler auf dem Wächter-Pfad nicht mit einem
                // echten Fehler des Haupt-Tasks verwechselt wird.
                do {
                    _ = try await channel.receive()
                } catch {
                    // Erwarteter Pfad — kein Programmierfehler, bewusst kein Rethrow (s. Doku oben).
                }
                return .channelClosed
            }

            // KEIN Force-Unwrap: zwei frisch gestartete Kind-Tasks liefern beim ERSTEN
            // `next()`-Aufruf praktisch immer ein Ergebnis — ein wohldefinierter Fallback statt eines
            // Crashes deckt trotzdem den (praktisch unerreichbaren) Fall ab, dass die Gruppe hier
            // bereits leer wäre.
            guard let first = try await group.next() else {
                group.cancelAll()
                return .expired
            }

            switch first {
            case .mainFinished(let outcome):
                // Happy Path: `confirm` UND ihr Send sind bereits durch — der Wächter (noch in
                // `channel.receive()`) darf jetzt bedenkenlos abgebrochen werden.
                group.cancelAll()
                return outcome
            case .channelClosed:
                // ZUERST prüfen, ob der ELTERN-Task (der Aufrufer von `run`) selbst abgebrochen
                // wurde (View verlassen, erneuter Scan) — echte Eltern-Cancellation propagiert
                // automatisch auch in diesen Wächter-Kind-Task (dessen `onCancel` killt die
                // Verbindung, `receive()` endet dadurch ebenfalls mit einem Fehler) und darf NICHT
                // als Session-Tod (`.expired`) fehlinterpretiert werden — der stille Cancellation-
                // Pfad (`CredentialPairingScanView.pair(with:)`s Catch-Zweig) bleibt unangetastet.
                try Task.checkCancellation()

                // Echter Kanaltod (keine Eltern-Cancellation): Haupt-Task jetzt abbrechen UND
                // drainieren — er kann in dem engen Fenster zwischen dem letzten
                // `.declined`/`.sealed`-Send und dem Feuern des Wächters bereits fertig sein (Sends
                // waren beim Kanaltod schon durch); in dem Fall gewinnt SEIN Ergebnis, nicht
                // `.expired`.
                group.cancelAll()
                do {
                    if let drained = try await group.next(), case .mainFinished(let outcome) = drained {
                        return outcome
                    }
                } catch {
                    // Erwartet: `CancellationError`, weil `cancelAll()` oben das pendende `confirm`
                    // (via `ConfirmationCancellation.cancel()`) mit `.cancelled` auflöst — die
                    // Bestätigungsphase gilt dann als durch den Sitzungs-Tod beendet, nicht als
                    // eigener Fehler.
                }
                return .expired
            }
        }
    }

    /// Kapselt `confirm` UND die daran anschließenden Sends (`.declined`/`.sealed`) — dieser
    /// gesamte Block bildet den „Haupt-Task" im Race oben (s. dessen Doku für den Hazard, warum
    /// `confirm` allein nicht reicht).
    private static func confirmAndSend(
        info: QRHandshakeInfo,
        toSend: [UUID: Data],
        channel: any PairingChannel,
        handoffGate: PairingHandoffGate,
        confirm: @Sendable (_ sourceIDs: [UUID]) async throws -> Bool
    ) async throws -> SenderOutcome {
        // `try` statt eines reinen `await` — wirft `confirm` (Task-Cancellation statt
        // expliziter Ablehnung), propagiert dieser Guard den Fehler SOFORT nach oben. Der
        // `channel.send(.declined)`-Zweig darunter wird dann NIE erreicht — kein zum Scheitern
        // verurteilter Sendeversuch aus einer bereits abgebrochenen Task, kein fälschlich
        // behauptetes `.declined`-Ergebnis. `defer { channel.close() }` in `run` räumt trotzdem auf.
        guard try await confirm(Array(toSend.keys)) else {
            // Best-effort (BEWUSST kein Rethrow): reine Höflichkeit an eine ggf. bereits tote TV —
            // das Nutzer-Ergebnis IST „abgelehnt", unabhängig davon, ob dieses Frame noch ankommt.
            // Ein Sende-Fehler hier darf `.declined` nicht in einen Fehler verwandeln.
            do {
                // W2: `.declined` trägt die `sessionID` mit — die Empfangsseite prüft sie gegen die
                // eigene Sitzung, bevor sie darauf reagiert (s. `ReceiverCoordinator.negotiate`).
                try await channel.send(PairingMessage.declined(sessionID: info.sessionID).encoded())
            } catch {
                // Bewusst geschluckt, s. Kommentar oben.
            }
            return .declined
        }

        let payload = try PairingPayload(secretsBySourceID: toSend).encoded()
        let sealedResult = try PairingCrypto.seal(
            payload, toReceiverPublicKey: info.receiverPublicKey, sessionID: info.sessionID, version: info.version
        )
        // `.sealed`-Send-Fehler bleiben HARTE Fehler (werfen) — anders als `.declined` oben ist das
        // hier der eigentliche Nutzdaten-Transfer, kein bloß höflicher Hinweis.
        let frame = try PairingMessage.sealed(
            senderPublicKey: sealedResult.senderPublicKey, sessionID: info.sessionID, ciphertext: sealedResult.sealed
        ).encoded()
        // B-953: Freigabe und Einreichung in einem Schritt (`handOff`), nicht nur bei der Bestätigung.
        guard try await handOff(frame, info: info, channel: channel, gate: handoffGate) else { return .declined }
        return .sent(Array(toSend.keys))
    }
}

// MARK: - B-525 Task 6: Draft-Sitzungen (additiv, v2)
//
// Spiegelt `run`/`raceConfirmationAgainstChannelClose`/`confirmAndSend` oben 1:1 im Aufbau (derselbe
// Race gegen einen Kanal-Wächter, s. dortige Typ-Doku für den vollen KRITISCHEN-HAZARD-Hintergrund),
// aber für Draft-Sitzungen: es gibt keine feste `availableSecrets`-Inventarliste wie bei `run` —
// Drafts übertragen einen NEUEN Inhalt (neue Quelle/TMDB-Key), den die aufrufende UI
// (`CredentialPairingSendDraftView`) selbst konstruiert (Bestandsquelle wählen ODER Felder direkt
// eingeben). `confirm` liefert deshalb statt eines `Bool` direkt die fertige `PairingDraftPayload`
// zurück (`nil` == Ablehnung) — `PairingSelection`/`PairingInventory` (klassisches Inventar-Matching)
// bleiben hier ungenutzt, sie passen konzeptionell nicht auf „iPhone entscheidet den Inhalt selbst".
//
// Bewusst DUPLIZIERT statt generalisiert — dieselbe Begründung wie in `ReceiverCoordinator`s
// Draft-Erweiterung: `run` oben bleibt dadurch BYTE-IDENTISCH unberührt (B-520-Regressionsschutz).
public enum SenderDraftOutcome: Equatable, Sendable {
    /// Erfolgreich versiegelt und gesendet.
    case sent
    /// Nutzerin hat die Bestätigung am iPhone abgelehnt.
    case declined
    /// Die Gegenstelle (TV) hat die Verbindung während der Bestätigungsphase beendet — analog zu
    /// `SenderOutcome.expired` oben, gleiche Bedeutung (kein Fehler, Sitzung existiert nicht mehr).
    case expired
    /// B-822 (PR 5b): Die TV fordert nur eine Art an, die diese Version nicht mehr überträgt
    /// (`.tmdbKey` einer Version 1.1). Abgelehnt, ohne den Nutzer zu fragen.
    case unsupportedRequest
}

extension SenderCoordinator {
    private enum DraftRaceEvent: Sendable {
        case mainFinished(SenderDraftOutcome)
        case channelClosed
    }

    /// iPhone-Rolle für Draft-Sitzungen (v2) — Gegenstück zu `run(info:availableSecrets:...)` oben.
    /// `confirm` bekommt die von der TV in `.needDraft` genannten `acceptedKinds` (z. B. um in der UI
    /// nur passende Bestandsquellen anzubieten) und liefert entweder die fertige
    /// `PairingDraftPayload` (Senden) oder `nil` (Ablehnung).
    public static func runDraft(
        info: QRHandshakeInfo,
        channel: any PairingChannel,
        handshakeTimeout: TimeInterval = 10,
        // B-953: Freigabe der Übergabe des versiegelten Frames, geprüft im selben Schritt wie die
        // Einreichung (`PairingHandoffGate`). Pflichtangabe; ohne Schutzgrenze ausdrücklich `.unrestricted`.
        handoffGate: PairingHandoffGate,
        confirm: @escaping @Sendable (_ acceptedKinds: Set<PairingDraftKind>) async throws -> PairingDraftPayload?
    ) async throws -> SenderDraftOutcome {
        defer { channel.close() }

        let firstMessage: PairingMessage
        do {
            firstMessage = try await PairingTimeout.run(seconds: handshakeTimeout) {
                try PairingMessage.decoded(from: try await channel.receive())
            }
        } catch PairingTransportError.timedOut {
            throw PairingSessionError.handshakeTimedOut
        }
        guard case .needDraft(let acceptedKinds, let sessionID) = firstMessage else {
            throw PairingSessionError.unexpectedMessage
        }
        guard sessionID == info.sessionID else { throw PairingSessionError.sessionMismatch }

        let ackAuth = try PairingCrypto.authenticateControl(
            kind: .ack, toReceiverPublicKey: info.receiverPublicKey, sessionID: info.sessionID, version: info.version
        )
        try await channel.send(
            PairingMessage.ack(senderPublicKey: ackAuth.senderPublicKey, tag: ackAuth.tag).encoded()
        )

        return try await raceDraftConfirmationAgainstChannelClose(
            info: info, acceptedKinds: acceptedKinds, channel: channel, handoffGate: handoffGate, confirm: confirm
        )
    }

    /// Identischer Race-Aufbau zu `raceConfirmationAgainstChannelClose` oben — s. dortige Doku für
    /// den KRITISCHEN HAZARD (Haupt-Task muss `confirm` UND den anschließenden Send umfassen).
    private static func raceDraftConfirmationAgainstChannelClose(
        info: QRHandshakeInfo, acceptedKinds: Set<PairingDraftKind>, channel: any PairingChannel,
        handoffGate: PairingHandoffGate,
        confirm: @escaping @Sendable (_ acceptedKinds: Set<PairingDraftKind>) async throws -> PairingDraftPayload?
    ) async throws -> SenderDraftOutcome {
        try await withThrowingTaskGroup(of: DraftRaceEvent.self) { group in
            group.addTask {
                .mainFinished(try await confirmAndSendDraft(
                    info: info, acceptedKinds: acceptedKinds, channel: channel, handoffGate: handoffGate,
                    confirm: confirm
                ))
            }
            group.addTask {
                do {
                    _ = try await channel.receive()
                } catch {
                    // Erwarteter Pfad — kein Programmierfehler, bewusst kein Rethrow (s. Doku oben).
                }
                return .channelClosed
            }

            guard let first = try await group.next() else {
                group.cancelAll()
                return .expired
            }

            switch first {
            case .mainFinished(let outcome):
                group.cancelAll()
                return outcome
            case .channelClosed:
                try Task.checkCancellation()
                group.cancelAll()
                do {
                    if let drained = try await group.next(), case .mainFinished(let outcome) = drained {
                        return outcome
                    }
                } catch {
                    // Erwartet, s. Doku oben.
                }
                return .expired
            }
        }
    }

    /// Kapselt `confirm` UND den daran anschließenden Send — identisches Muster zu
    /// `confirmAndSend` oben. Sendet defensiv nur, wenn die zurückgelieferte Payload tatsächlich zu
    /// einer der angeforderten `acceptedKinds` gehört (Schutz gegen einen UI-Fehler, der eine
    /// nicht angeforderte Kind zurückliefert) — sonst wie eine Ablehnung behandelt.
    private static func confirmAndSendDraft(
        info: QRHandshakeInfo, acceptedKinds: Set<PairingDraftKind>, channel: any PairingChannel,
        handoffGate: PairingHandoffGate,
        confirm: @Sendable (_ acceptedKinds: Set<PairingDraftKind>) async throws -> PairingDraftPayload?
    ) async throws -> SenderDraftOutcome {
        // B-822 (PR 5b): Nur Arten anbieten, die es noch gibt. Verlangt die TV ausschließlich etwas
        // anderes (`.tmdbKey`), wird abgelehnt, ohne `confirm` zu fragen — der Nutzer hätte nichts
        // zu wählen.
        // B-909 PR 4: zusätzlich auf die Arten der QR-Fassung zugeschnitten — eine Quellen-Sitzung bietet nie
        // den MDBList-Schlüssel an und die Schlüssel-Sitzung nie eine Quelle.
        let offeredKinds = acceptedKinds.intersection(PairingDraftKind.supported(forVersion: info.version))
        guard !offeredKinds.isEmpty else {
            do {
                try await channel.send(PairingMessage.declined(sessionID: info.sessionID).encoded())
            } catch {
                // Bewusst geschluckt, wie unten: Die Gegenstelle ist ohnehin weg oder lehnt selbst ab.
            }
            return .unsupportedRequest
        }
        guard let payload = try await confirm(offeredKinds), offeredKinds.contains(payload.kind) else {
            do {
                try await channel.send(PairingMessage.declined(sessionID: info.sessionID).encoded())
            } catch {
                // Bewusst geschluckt, s. Kommentar oben.
            }
            return .declined
        }

        let encoded = try payload.encoded()
        let sealedResult = try PairingCrypto.seal(
            encoded, toReceiverPublicKey: info.receiverPublicKey, sessionID: info.sessionID, version: info.version
        )
        let frame = try PairingMessage.sealed(
            senderPublicKey: sealedResult.senderPublicKey, sessionID: info.sessionID, ciphertext: sealedResult.sealed
        ).encoded()
        // B-953: Freigabe und Einreichung in einem Schritt (`handOff`), nicht nur bei der Bestätigung.
        guard try await SenderCoordinator.handOff(frame, info: info, channel: channel, gate: handoffGate) else {
            return .declined
        }
        return .sent
    }
}

extension SenderCoordinator {
    /// Best-effort-Ablehnung an die Gegenseite (B-953): Ein Sendefehler ändert das Ergebnis „abgelehnt“ nicht.
    static func sendDeclined(info: QRHandshakeInfo, channel: any PairingChannel) async {
        do {
            try await channel.send(PairingMessage.declined(sessionID: info.sessionID).encoded())
        } catch {
            // Bewusst geschluckt: Die Gegenstelle ist ohnehin weg oder lehnt selbst ab.
        }
    }
}

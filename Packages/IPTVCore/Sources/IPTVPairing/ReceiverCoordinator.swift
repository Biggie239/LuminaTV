import Foundation

public enum PairingReceiveOutcome: Sendable, Equatable {
    case succeeded(PairingPayload)
    case declined
    case timedOut
}

/// TV-Rolle: verarbeitet den Verbindungsstrom des `PairingAdvertiser` (K3) gegen eine Deadline (W3,
/// `PairingProtocol.sessionDuration`). Scheitert das Parsen/Öffnen EINER Verbindung (Müll, falscher Schlüssel),
/// wird NUR sie übersprungen — Design: „Müll still verwerfen, Sitzung läuft weiter bis Timeout".
/// Ein `.declined` (W5) oder eine erfolgreich geöffnete `.sealed`-Nachricht beendet die Sitzung
/// sofort und räumt über `group.cancelAll()` den Listener ab (K4).
///
/// **W2-Fix (LAN-DoS):** vorher lief `negotiate` pro Verbindung OHNE eigenes Zeitlimit — ein
/// schweigendes LAN-Gerät (verbindet sich, antwortet nie) blockierte die komplette Kopplung bis zur
/// Gesamt-Deadline (`PairingProtocol.sessionDuration`); das echte iPhone kam nie dran, weil die Schleife sequenziell
/// arbeitet. Jede Verhandlung bekam daraufhin ein kurzes Zeitlimit (`perConnectionTimeout`).
///
/// **Zweigeteiltes Zeitlimit:** `perConnectionTimeout` umschloss zwischenzeitlich die KOMPLETTE
/// Verhandlung — auch das Warten auf `.sealed`/`.declined`, das erst eintrifft, NACHDEM die Nutzerin
/// am iPhone den Bestätigungsdialog beantwortet hat. `negotiate` ist deshalb zweigeteilt: Phase 1
/// (bis zu einem gültigen `.ack` der PASSENDEN Sitzung) bleibt kurz begrenzt. Phase 2 (nach dem
/// `.ack`, bis `.sealed`/`.declined`) läuft bewusst OHNE eigenes Zeitlimit — die Nutzerin darf am
/// Bestätigungsdialog beliebig lange tippen.
///
/// **Nebenläufige Verhandlungen:** GENAU diese unbegrenzte Phase 2 war die
/// Lücke, die `perConnectionTimeout` NIE schließen konnte: `.need` trägt die `sessionID` im
/// Klartext (O1/W2 — die Kopplung läuft VOR der Verschlüsselung unauthentifiziert), ein feindseliger
/// LAN-Client kann also verbinden, das `.ack` der passenden Sitzung ECHOEN (besteht Phase 1 sofort)
/// und danach schweigen. Weil der Verbindungsstrom vorher SEQUENZIELL verarbeitet wurde (`for try
/// await channel in channels`, EINE Verhandlung nach der anderen), belegte genau so ein Client den
/// EINZIGEN Verhandlungs-Slot bis zur Gesamt-Deadline (`PairingProtocol.sessionDuration`) — das echte iPhone kam
/// nie dran, selbst wenn es Sekunden später verband. Die Lösung führte NEBENLÄUFIGE Verhandlungen
/// ein (`negotiateConcurrently`, gedeckelt auf `maxConcurrentConnections`), damit eine schweigende
/// Verbindung keinen exklusiven Slot mehr blockiert.
///
/// **Verteiler-Deadlock (am echten Gerät):** Die ERSTE Umsetzung davon
/// (ein `fillPool()`-Helfer) blockierte selbst: `fillPool()` zog Verbindungen aus dem Strom, BIS
/// entweder der Pool voll war ODER der Strom endete — und las ERST DANACH die Ergebnisse der
/// bereits gestarteten Verhandlungen. Der Produktions-Strom (`NetworkPairingAdvertiser.advertise`)
/// endet aber NIE von selbst (er läuft bis zur Deadline/Cancellation, s. dort); bei GENAU einem
/// verbindenden iPhone blieb der Pool bei `active == 1 < maxConcurrentConnections`, und `fillPool()`
/// hing für immer in einem WEITEREN `iterator.next()` — die bereits erfolgreich entschlüsselte
/// Verhandlung wurde nie gelesen. Betroffen war damit ausgerechnet der Standardfall (ein Gerät
/// koppelt), nicht nur der DoS-Angriffsfall, um den es ursprünglich ging; die
/// bestehenden Tests blieben grün, weil `FakePairingTransport.stream(of:)` seinen Strom sofort
/// `finish()`t (endlich), während der Produktions-Strom es nie tut.
///
/// Der Fix ersetzt `fillPool` durch EINEN Event-Loop (`withThrowingTaskGroup(of: Event.self)`): ein
/// `ChannelSource`-Aktor kapselt den (nicht-`Sendable`en) Stream-Iterator hinter genau einem
/// `next()`, von dem IMMER höchstens ein Aufruf gleichzeitig aussteht (`.accepted`-Kind-Task). Jede
/// eingehende Verbindung startet — Platz im Pool vorausgesetzt — SOFORT ihre eigene Verhandlung
/// (`.negotiated`-Kind-Task) UND einen neuen Acceptor, OHNE auf ein Verhandlungs-Ergebnis zu warten;
/// ist der Pool voll, wird GENAU EINE Verbindung in `pending` geparkt (Backpressure) statt einen
/// weiteren Acceptor zu starten. Verhandlungs-Ergebnisse laufen über denselben Event-Strom zurück:
/// eine gescheiterte Verhandlung gibt ihren Slot frei (die geparkte Verbindung rückt nach, ein neuer
/// Acceptor startet), eine erfolgreiche (`.succeeded`/`.declined`) beendet die Sitzung sofort über
/// `group.cancelAll()`. Der Verteiler-Task blockiert dadurch NIE mehr auf den nächsten Kanal,
/// während bereits laufende Verhandlungen unbeachtet blieben.
///
/// Ein zusätzliches, eigenes Zeitlimit NACH dem `.ack` (ein „Post-Ack-Timeout" pro Verbindung) wurde
/// bewusst NICHT eingeführt: das würde die beim zweigeteilten Zeitlimit beschriebene, gewollt unbegrenzte
/// Bestätigungswartezeit (Phase 2) wieder brechen, siehe
/// `delayedConfirmationStillSucceedsWithShortPerConnectionTimeout`.
///
/// **Kontroll-Ebene über authentifiziertes `.ack` gehärtet (Sicherheits-Audit):** Der
/// Restrisiko-Absatz unten beschrieb ursprünglich einen Angreifer mit ≥ `maxConcurrentConnections`
/// PARALLELEN „`.ack`-echoen-dann-schweigen"-Sockets, der trotz nebenläufiger Verhandlung ALLE Slots
/// bis zur Gesamt-Deadline belegen konnte — möglich, weil `.ack` bis dahin nur die im Klartext
/// übertragene `.need`-`sessionID` echote (JEDES LAN-Gerät konnte das, ohne den QR je gescannt zu
/// haben). Das ist jetzt geschlossen: `.ack` trägt einen `PairingCrypto`-Tag, der nur mit dem
/// Empfänger-Public-Key AUS DEM QR gebildet werden kann (s. `PairingMessage.ack`/
/// `PairingCrypto.verifyControl`) — beliebig viele SELBST GEFÄLSCHTE Sockets scheitern bereits an
/// Phase 1 und belegen keinen Slot mehr. Das macht ein eigenes Limit
/// für die Zeit nach dem `.ack` gegenstandslos: ein zusätzliches Post-Ack-Zeitlimit sollte GENAU dieses
/// Ack-dann-schweigen-Muster eindämmen, das jetzt schon vor Phase 2 abgewiesen wird.
///
/// **Verbleibendes, deutlich engeres Restrisiko (bewusst nicht gelöst — User-Scope Basis OHNE
/// Per-Connection-Nonce):** ein AKTIVER On-Path-Angreifer im selben LAN-Segment, der ein einzelnes
/// ECHTES `.ack` mitschneidet und exakt wiedereinspielt (Replay), bevor die echte Verbindung selbst
/// antwortet, würde Phase 1 ebenfalls bestehen — eine deutlich stärkere Angreiferposition (aktives
/// Mitsniffen nötig statt bloßes Lauschen auf die Klartext-`.need`-`sessionID`). Das bliebe nur mit
/// einem zusätzlichen Per-Connection-Nonce im HMAC-Kontext schließbar (bewusste Kann-Härtung, nicht
/// Teil dieses Fixes). Die Sitzung bleibt zudem kurzlebig UND nutzerinitiiert (Deadline
/// `PairingProtocol.sessionDuration`), was den Schaden auch dieses engeren Angreifers auf ein
/// zeitlich eng begrenztes Fenster deckelt.
public enum ReceiverCoordinator {
    // B-525 Task 6: `internal` statt `private` (Datei-Sichtbarkeit → Modul-Sichtbarkeit) — reine
    // Sichtbarkeits-Weitung ohne jede Verhaltensänderung, damit `ReceiverCoordinator+Draft.swift`
    // (separate Datei, gleiches Muster wie `SourceEditView`/`HomeScreen`s file_length-Aufteilungen
    // im Bestand) dieselben Bausteine mitnutzen kann, ohne die gehärtete Verhandlungslogik hier zu
    // duplizieren oder zu verändern.
    enum NegotiationFailure: Error { case notThisConnection }

    /// Ergebnis-Typ des Event-Loops in `negotiateConcurrently`: entweder ist eine neue
    /// Verbindung aus dem Strom angekommen (`nil`, wenn der Strom erschöpft ist) oder eine laufende
    /// Verhandlung ist fertig (`nil`, wenn sie scheiterte — Müll/Parse-/Krypto-Fehler/Phase-1-Timeout).
    private enum Event: Sendable {
        case accepted((any PairingChannel)?)
        case negotiated(PairingReceiveOutcome?)
    }

    /// Kapselt den Stream-Iterator von `channels` hinter GENAU einem `next()`. Die
    /// tatsächliche Exklusivität (nur EIN Acceptor-Kind-Task wartet je gleichzeitig auf `next()`)
    /// stellt dieser Aktor über die `consuming`-`precondition` sicher — ein zweiter, konkurrierender
    /// Aufruf wäre ein Programmierfehler (Aktor-Reentrancy könnte ihn sonst unbemerkt interleaven),
    /// kein normaler Laufzeitfall.
    ///
    /// **Toolchain-Abweichung:** die aktuelle Toolchain behandelt `AsyncIterator.next()` als
    /// `@concurrent` (läuft nicht auf dem Aktor-Executor) — ein Aufruf auf einer Aktor-isolierten,
    /// nicht-`Sendable`en `AsyncIterator`-Property lehnt der Compiler deshalb IMMER als "sending
    /// risks causing data races" ab, auch nach einer Kopie in eine lokale Variable oder einem
    /// `nil`-Tausch davor (isoliert nachvollzogen, `git log` dieses Files). `iterator` ist deshalb
    /// `nonisolated(unsafe)`: die eigentliche Sicherheit liefert weiterhin diese Aktor-Methode über
    /// die `consuming`-Precondition, `nonisolated(unsafe)` schaltet hier NUR die (dadurch redundante)
    /// Compiler-Prüfung ab, keine reale Sicherheitslücke.
    ///
    /// B-525 Task 6: `internal` statt `private`, s. `NegotiationFailure`-Kommentar oben — dieselbe
    /// reine Sichtbarkeits-Weitung, keine Verhaltensänderung.
    actor ChannelSource {
        nonisolated(unsafe) private var iterator: AsyncThrowingStream<any PairingChannel, Error>.AsyncIterator
        private var consuming = false

        init(_ stream: AsyncThrowingStream<any PairingChannel, Error>) {
            self.iterator = stream.makeAsyncIterator()
        }

        func next() async throws -> (any PairingChannel)? {
            precondition(!consuming, "ChannelSource.next() darf nicht nebenläufig aufgerufen werden")
            consuming = true
            defer { consuming = false }
            return try await iterator.next()
        }
    }

    /// Bündelt die beiden Tuning-Parameter für `negotiateConcurrently` — ausschließlich
    /// damit die Funktion bei SwiftLints `function_parameter_count`-Obergrenze (5) bleibt, keine
    /// weitere fachliche Bedeutung.
    ///
    /// B-525 Task 6: `internal` statt `private`, s. `NegotiationFailure`-Kommentar oben.
    struct NegotiationTuning {
        let perConnectionTimeout: TimeInterval
        let maxConcurrentConnections: Int
    }

    public static func run(
        neededSourceIDs: [UUID],
        receiver: PairingKeyPair,
        sessionID: UUID,
        channels: AsyncThrowingStream<any PairingChannel, Error>,
        deadline: Date,
        // W2: kurz genug, dass ein schweigendes Gerät nicht spürbar aufhält, großzügig genug für
        // eine echte (wenn auch langsame) Handshake-Antwort im selben WLAN. Parametrisiert (statt
        // fest verdrahtet), damit Tests eine kurze Zeit injizieren können, ohne ~10 s je Test warten
        // zu müssen — der Produktions-Aufrufer (`CredentialPairingReceiveView`) nutzt den Default.
        perConnectionTimeout: TimeInterval = 10,
        // Obergrenze GLEICHZEITIG verhandelter Verbindungen — schützt vor
        // Ressourcen-Erschöpfung, falls viele LAN-Geräte gleichzeitig verbinden (jede Verhandlung
        // hält u. a. eine offene `NWConnection` samt Lese-Task). Parametrisiert aus demselben Grund
        // wie `perConnectionTimeout`: Tests können einen kleinen Wert injizieren.
        maxConcurrentConnections: Int = 6
    ) async throws -> PairingReceiveOutcome {
        try await withThrowingTaskGroup(of: PairingReceiveOutcome.self) { group in
            group.addTask {
                try await negotiateConcurrently(
                    neededSourceIDs: neededSourceIDs, receiver: receiver, sessionID: sessionID,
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
            group.cancelAll() // K4: räumt Listener/offene Verbindungsversuche ab (onCancel-Handler in Task 6).
            return first
        }
    }

    /// EIN Event-Loop-Task verteilt eingehende Verbindungen auf bis zu
    /// `maxConcurrentConnections` gleichzeitige Verhandlungen, OHNE je blockierend auf den nächsten
    /// Kanal zu warten, während bereits laufende Verhandlungsergebnisse unbeachtet blieben (s.
    /// Typ-Doku oben für die Historie des Deadlocks, den dieses Design ersetzt). Es ist IMMER
    /// höchstens ein `.accepted`-Kind-Task (Acceptor) gleichzeitig in Flight — `ChannelSource`
    /// erzwingt das über ihre `precondition`. `active`/`exhausted`/`pending` leben ausschließlich im
    /// Group-Body dieses einen Tasks, es gibt keinen geteilten mutablen Zustand über Task-Grenzen
    /// hinweg. Die erste Verhandlung, die NICHT `nil` liefert (`.succeeded` ODER `.declined` —
    /// beides beendet die Sitzung), gewinnt: `group.cancelAll()` bricht alle übrigen Kind-Tasks
    /// (Acceptor wie Verhandlungen) ab, deren `negotiate`-Aufrufe über ihr `defer { channel.close() }`
    /// sauber abbauen.
    private static func negotiateConcurrently(
        neededSourceIDs: [UUID], receiver: PairingKeyPair, sessionID: UUID,
        channels: AsyncThrowingStream<any PairingChannel, Error>,
        tuning: NegotiationTuning
    ) async throws -> PairingReceiveOutcome {
        let source = ChannelSource(channels)

        return try await withThrowingTaskGroup(of: Event.self) { group in
            var active = 0
            var exhausted = false
            // Höchstens EINE Verbindung wird geparkt (Backpressure lässt nie mehr als einen
            // Acceptor gleichzeitig laufen, s. Typ-Doku). Deckt jeden Ausgang ab (Gewinner, Fehler,
            // erschöpfter Strom am Schleifenende) — ein geparkter, aber nie verhandelter Kanal
            // würde sonst nie abgebaut.
            var pending: (any PairingChannel)?
            defer { pending?.close() }

            // Beide Helfer rufen `group.addTask` synchron auf und escapen nicht — sie werden nur
            // innerhalb dieses einen Group-Body-Scopes aufgerufen, nie gespeichert oder weitergereicht.
            func startNegotiation(_ channel: any PairingChannel) {
                active += 1
                group.addTask {
                    .negotiated(try? await negotiate(
                        channel: channel, neededSourceIDs: neededSourceIDs,
                        receiver: receiver, sessionID: sessionID,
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
                        startAcceptor() // Nie blockierend: sofort weiter auf die nächste Verbindung horchen.
                    } else {
                        pending = channel // Pool voll — parken statt einen weiteren Acceptor zu starten.
                    }
                case .negotiated(let outcome):
                    if let outcome {
                        group.cancelAll() // Restliche Kind-Tasks abbrechen — ihre Kanäle schließen sich selbst.
                        return outcome
                    }
                    // Diese Verhandlung lieferte Müll/Parse-/Krypto-Fehler ODER ihren
                    // Phase-1-Timeout — ihren Slot freigeben und ggf. die geparkte Verbindung nachrücken lassen.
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

    private static func negotiate(
        channel: any PairingChannel, neededSourceIDs: [UUID], receiver: PairingKeyPair, sessionID: UUID,
        perConnectionTimeout: TimeInterval
    ) async throws -> PairingReceiveOutcome {
        // W4: JEDER Ausgang dieser Verhandlung (Erfolg, Ablehnung, Parse-/Krypto-Fehler, Timeout-
        // Cancel) baut den Kanal sofort ab, statt auf einen nicht-deterministischen `deinit`-
        // Zeitpunkt zu warten.
        defer { channel.close() }
        try await channel.send(PairingMessage.need(sourceIDs: neededSourceIDs, sessionID: sessionID).encoded())

        // Phase 1: nur das Warten auf ein gültiges `.ack` der PASSENDEN Sitzung
        // bekommt das kurze `perConnectionTimeout` — ein Gerät, das nie antwortet, die falsche
        // Sitzung kennt oder Müll schickt, blockiert weiterhin nur diese kurze Zeit.
        //
        // Sicherheits-Audit: „passende Sitzung" prüft nicht mehr ein Klartext-`sessionID`-
        // Echo, sondern `PairingCrypto.verifyControl` — ein Gerät ohne den Empfänger-Public-Key AUS
        // DEM QR kann keinen gültigen Tag berechnen (s. `PairingMessage.ack`-Doku). `verifyControl`
        // wirft bei jedem Fehlschlag; der Fehler propagiert unverändert bis zum `try?` in
        // `startNegotiation` (Aufrufer von `negotiate`) und wird dort identisch zu
        // `NegotiationFailure.notThisConnection` behandelt: diese Verbindung überspringen.
        try await PairingTimeout.run(seconds: perConnectionTimeout) {
            switch try PairingMessage.decoded(from: try await channel.receive()) {
            case .ack(let senderPublicKey, let tag):
                try PairingCrypto.verifyControl(
                    kind: .ack, senderPublicKey: senderPublicKey, tag: tag, receiver: receiver, sessionID: sessionID
                )
            // B-525 Task 6 (additiv): `.needDraft` in dieser Liste ist ein reiner
            // Exhaustiveness-Zwang des Compilers (neuer Enum-Case) — eine v1-Sitzung erhält dieses
            // Case in Produktion NIE (nur `runDraft`/`negotiateDraft` unten senden `.needDraft`),
            // Verhalten bleibt identisch: Müll/unerwartete Nachricht → diese Verbindung überspringen.
            case .need, .sealed, .declined, .needDraft:
                throw NegotiationFailure.notThisConnection
            }
        }

        // Phase 2: nach dem gültigen `.ack` wartet die TV OHNE eigenes Zeitlimit auf `.sealed`/
        // `.declined` — die Nutzerin darf am Bestätigungsdialog beliebig lange tippen. Begrenzt wird
        // diese Wartezeit nur noch durch die Gesamt-Deadline von `run(...)` ODER dadurch, dass eine
        // ANDERE, parallel verhandelte Verbindung zuerst gewinnt (`negotiateConcurrently` ruft dann
        // `cancelAll()` auf, s. dort) — beides propagiert über `channel.receive()`s
        // Cancellation-Handling.
        switch try PairingMessage.decoded(from: try await channel.receive()) {
        case .declined(let messageSessionID):
            // Kontroll-Ebene über authentifiziertes `.ack` gehärtet (Sicherheits-Audit): Phase 2
            // ist NUR über den obigen, kryptografisch geprüften `.ack` dieser Verbindung erreichbar —
            // wer hier ankommt, hat also bereits den Empfänger-Public-Key AUS DEM QR für GENAU diese
            // `sessionID` nachgewiesen (s. `PairingCrypto.verifyControl` oben). Ein Gerät, das nie
            // gescannt hat, kommt gar nicht bis hierher (scheitert schon in Phase 1). Der Vergleich hier
            // bleibt trotzdem als Defense-in-Depth stehen — ursprünglich (W2, VOR diesem Fix) war er die
            // EINZIGE Prüfung: die Kopplung lief vor der Verschlüsselung komplett unauthentifiziert, und
            // JEDES Gerät im selben LAN hätte mit einem `.declined` für eine FREMDE `sessionID` die
            // Sitzung beenden können. Ein Fremd-`.declined` wird weiterhin wie Müll behandelt: diese
            // Verbindung überspringen, Sitzung läuft weiter.
            guard messageSessionID == sessionID else { throw NegotiationFailure.notThisConnection }
            return .declined
        case .sealed(let senderPublicKey, let messageSessionID, let ciphertext):
            guard messageSessionID == sessionID else { throw NegotiationFailure.notThisConnection }
            let clear = try PairingCrypto.open(
                sealed: ciphertext, senderPublicKey: senderPublicKey, receiver: receiver, sessionID: sessionID
            )
            return .succeeded(try PairingPayload.decoded(from: clear))
        // B-525 Task 6 (additiv): `.needDraft` hier ebenfalls reiner Exhaustiveness-Zwang, s. Doku
        // in Phase 1 oben — Verhalten identisch (unerwartete Nachricht → Verbindung überspringen).
        case .ack, .need, .needDraft:
            throw NegotiationFailure.notThisConnection
        }
    }
}

// Draft-Sitzungen (v2, B-525 Task 6): additive `runDraft`/`negotiateDraft*`-Erweiterung dieses Typs
// in `ReceiverCoordinator+Draft.swift` (eigene Datei, file_length-Aufteilung wie im App-Bestand).
// `ChannelSource`/`NegotiationTuning`/`NegotiationFailure` oben sind dafür `internal` (statt
// `private`) — reine Sichtbarkeits-Weitung, keine Verhaltensänderung.

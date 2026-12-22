import Testing
import Foundation
@testable import IPTVPairing

@Test func endToEndTransfersOnlyNeededSecrets() async throws {
    let a = UUID(); let b = UUID(); let c = UUID()
    let (tvChannel, phoneChannel) = FakePairingTransport.connectedPair()
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()

    async let received = ReceiverCoordinator.run(
        neededSourceIDs: [a, b], receiver: receiver, sessionID: session,
        channels: FakePairingTransport.stream(of: [tvChannel]),
        deadline: Date().addingTimeInterval(30)
    )
    let info = QRHandshakeInfo(version: PairingProtocol.version, receiverPublicKey: receiver.publicKeyRaw,
                               serviceName: "svc", sessionID: session)
    let sent = try await SenderCoordinator.run(info: info,
                                               availableSecrets: [a: Data("A".utf8), c: Data("C".utf8)],
                                               channel: phoneChannel, handoffGate: .unrestricted, confirm: { _ in true })
    guard case .succeeded(let payload) = try await received else {
        Issue.record("Erwartete .succeeded"); return
    }
    guard case .sent(let ids) = sent else {
        Issue.record("Erwartete .sent"); return
    }
    #expect(Set(ids) == [a])
    #expect(payload.secretsBySourceID == [a: Data("A".utf8)])
}

@Test func garbageConnectionIsSkippedAndSecondConnectionSucceeds() async throws {
    // K3: eine Verbindung, die nur Müll liefert, darf die Sitzung nicht beenden.
    let a = UUID()
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let garbage = GarbageChannel(garbage: Data("not-json".utf8))
    let (tvChannel, phoneChannel) = FakePairingTransport.connectedPair()

    async let received = ReceiverCoordinator.run(
        neededSourceIDs: [a], receiver: receiver, sessionID: session,
        channels: FakePairingTransport.stream(of: [garbage, tvChannel]),
        deadline: Date().addingTimeInterval(30)
    )
    let info = QRHandshakeInfo(version: PairingProtocol.version, receiverPublicKey: receiver.publicKeyRaw,
                               serviceName: "svc", sessionID: session)
    _ = try await SenderCoordinator.run(info: info, availableSecrets: [a: Data("A".utf8)],
                                       channel: phoneChannel, handoffGate: .unrestricted, confirm: { _ in true })
    guard case .succeeded(let payload) = try await received else {
        Issue.record("Erwartete .succeeded trotz Müll-Verbindung zuerst"); return
    }
    #expect(payload.secretsBySourceID == [a: Data("A".utf8)])
}

/// K2: unterscheidet sich bewusst von `.declined` — hier wird die Nutzerin NIE gefragt, weil
/// schlicht keine der vom TV benötigten Quellen lokal verfügbar ist (vorher gaben beide Ausgänge
/// dasselbe `[]` zurück, die UI konnte sie nicht unterscheiden).
@Test func nothingToSendWhenNoNeededSecretIsAvailable() async throws {
    let a = UUID(); let unrelated = UUID()
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (tvChannel, phoneChannel) = FakePairingTransport.connectedPair()

    async let received = ReceiverCoordinator.run(
        neededSourceIDs: [a], receiver: receiver, sessionID: session,
        channels: FakePairingTransport.stream(of: [tvChannel]),
        deadline: Date().addingTimeInterval(0.3)
    )
    let info = QRHandshakeInfo(version: PairingProtocol.version, receiverPublicKey: receiver.publicKeyRaw,
                               serviceName: "svc", sessionID: session)
    let sent = try await SenderCoordinator.run(
        info: info, availableSecrets: [unrelated: Data("X".utf8)], channel: phoneChannel, handoffGate: .unrestricted, confirm: { _ in true }
    )
    #expect(sent == .nothingToSend)
    // Das iPhone sendet nach `.nothingToSend` gar nichts zurück — die TV-Seite läuft bis zur
    // (kurzen Test-)Deadline und meldet `.timedOut`.
    #expect(try await received == .timedOut)
}

@Test func declinedConfirmationEndsSessionCleanly() async throws {
    // W5: Ablehnung am iPhone beendet die TV-Sitzung SAUBER statt sie bis zum Timeout offen zu lassen.
    let a = UUID()
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (tvChannel, phoneChannel) = FakePairingTransport.connectedPair()

    async let received = ReceiverCoordinator.run(
        neededSourceIDs: [a], receiver: receiver, sessionID: session,
        channels: FakePairingTransport.stream(of: [tvChannel]),
        deadline: Date().addingTimeInterval(30)
    )
    let info = QRHandshakeInfo(version: PairingProtocol.version, receiverPublicKey: receiver.publicKeyRaw,
                               serviceName: "svc", sessionID: session)
    let sent = try await SenderCoordinator.run(info: info, availableSecrets: [a: Data("A".utf8)],
                                               channel: phoneChannel, handoffGate: .unrestricted, confirm: { _ in false })
    #expect(sent == .declined)
    #expect(try await received == .declined)
}

@Test func cancelledConfirmationPropagatesInsteadOfSendingDeclined() async throws {
    // B-520/B-531: `confirm` kann jetzt werfen — simuliert eine
    // Task-Cancellation des Aufrufers (z. B. Zurück-navigieren am iPhone, während der
    // Bestätigungsdialog offen ist). Vorher hätte ein `false`-Rückgabewert hier ununterscheidbar
    // von einer echten Ablehnung ausgesehen und `SenderCoordinator.run` hätte versucht, ein
    // `.declined`-Frame zu senden — aus einer bereits abgebrochenen Task heraus unzuverlässig.
    // `run(...)` muss den Fehler UNGEFANGEN weiterreichen, statt `.declined` zurückzugeben, UND
    // darf kein Frame senden — die Empfangsseite läuft deshalb bis zur (kurzen Test-)Deadline und
    // meldet `.timedOut`, nicht `.declined`.
    let a = UUID()
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (tvChannel, phoneChannel) = FakePairingTransport.connectedPair()

    async let received = ReceiverCoordinator.run(
        neededSourceIDs: [a], receiver: receiver, sessionID: session,
        channels: FakePairingTransport.stream(of: [tvChannel]),
        deadline: Date().addingTimeInterval(0.3)
    )
    let info = QRHandshakeInfo(version: PairingProtocol.version, receiverPublicKey: receiver.publicKeyRaw,
                               serviceName: "svc", sessionID: session)
    await #expect(throws: CancellationError.self) {
        _ = try await SenderCoordinator.run(
            info: info, availableSecrets: [a: Data("A".utf8)], channel: phoneChannel,
            handoffGate: .unrestricted, confirm: { _ in throw CancellationError() }
        )
    }
    #expect(try await received == .timedOut)
}

@Test func deadlineWinsWhenPeerReceivesNeedAndStaysSilent() async throws {
    // B-520: Eine Verbindung, die `.need` empfängt und NIE antwortet (kein `.sealed`,
    // kein `.declined`), darf `run()` nicht für immer hängen lassen. Die Phone-Seite bleibt hier
    // absichtlich unangetastet — das erzwingt GENAU den Deadline/Timeout-Pfad in der `TaskGroup`,
    // inklusive der cancellation-sicheren `FakeQueue.receive()` beim anschließenden `cancelAll()`.
    let a = UUID()
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (tvChannel, _) = FakePairingTransport.connectedPair() // Phone-Seite antwortet nie.

    let clock = ContinuousClock()
    let start = clock.now
    let outcome = try await ReceiverCoordinator.run(
        neededSourceIDs: [a], receiver: receiver, sessionID: session,
        channels: FakePairingTransport.stream(of: [tvChannel]),
        deadline: Date().addingTimeInterval(0.3)
    )
    let elapsed = start.duration(to: clock.now)

    #expect(outcome == .timedOut)
    // Die Schranke trennt zwei Verhalten (B-690): Normalfall ist die Deadline selbst (0,3 s), die
    // Regression ist gar kein Ende. Weit von beidem entfernt misst sie den Code statt der Maschine.
    #expect(elapsed < .seconds(10))
}

@Test func senderHandshakeTimesOutWhenPeerNeverSendsNeed() async throws {
    // `connect(to:)` KANN gegen eine Gegenstelle gelingen (Kanal ist offen), die aber NIE
    // die erste `.need`-Nachricht sendet — ein veralteter/gefälschter LAN-Dienst, oder die TV ist
    // gerade mit einem ANDEREN Peer beschäftigt. Ohne den Fix (eigenes `handshakeTimeout` in
    // `SenderCoordinator.run`) hinge dieser Test für immer, statt mit `handshakeTimedOut`
    // zurückzukehren — die TV-Seite bleibt hier absichtlich unangetastet, um genau das zu erzwingen.
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (_, phoneChannel) = FakePairingTransport.connectedPair() // TV-Seite sendet nie `.need`.
    let info = QRHandshakeInfo(version: PairingProtocol.version, receiverPublicKey: receiver.publicKeyRaw,
                               serviceName: "svc", sessionID: session)

    await #expect(throws: PairingSessionError.handshakeTimedOut) {
        _ = try await SenderCoordinator.run(
            info: info, availableSecrets: [:], channel: phoneChannel, handshakeTimeout: 0.2,
            handoffGate: .unrestricted, confirm: { _ in true }
        )
    }
}

@Test func senderRejectsMismatchedSessionID() async throws {
    // O1: das iPhone prüft die `sessionID` aus `.need` gegen die aus dem gescannten QR — bei
    // Abweichung („falsches Gerät/abgelaufene Sitzung") bricht der Sender SOFORT ab, ohne zu senden.
    let receiver = PairingCrypto.makeKeyPair()
    let (tvChannel, phoneChannel) = FakePairingTransport.connectedPair()
    let scannedSession = UUID()
    let actualSession = UUID() // TV nennt eine ANDERE Session als die im gescannten QR
    Task { try? await tvChannel.send(PairingMessage.need(sourceIDs: [UUID()], sessionID: actualSession).encoded()) }
    let info = QRHandshakeInfo(version: PairingProtocol.version, receiverPublicKey: receiver.publicKeyRaw,
                               serviceName: "svc", sessionID: scannedSession)
    await #expect(throws: PairingSessionError.sessionMismatch) {
        _ = try await SenderCoordinator.run(
            info: info, availableSecrets: [:], channel: phoneChannel, handoffGate: .unrestricted, confirm: { _ in true }
        )
    }
}

@Test func silentConnectionDoesNotBlockSubsequentValidConnection() async throws {
    // W2: eine Verbindung, die `.need` empfängt und NIE antwortet, darf die ÜBRIGEN Verbindungen
    // nicht blockieren — vorher wartete `negotiate` hier UNBEGRENZT, bis zur GESAMT-Deadline
    // (in Produktion `PairingProtocol.sessionDuration`). Ein kurzes Pro-Verbindung-Zeitlimit lässt die Schleife zur
    // nächsten (echten) Verbindung weiterziehen.
    let a = UUID()
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (silentTV, _) = FakePairingTransport.connectedPair() // Phone-Seite antwortet nie.
    let (goodTV, goodPhone) = FakePairingTransport.connectedPair()

    let clock = ContinuousClock()
    let start = clock.now
    async let received = ReceiverCoordinator.run(
        neededSourceIDs: [a], receiver: receiver, sessionID: session,
        channels: FakePairingTransport.stream(of: [silentTV, goodTV]),
        deadline: Date().addingTimeInterval(30),
        perConnectionTimeout: 0.2
    )
    let info = QRHandshakeInfo(version: PairingProtocol.version, receiverPublicKey: receiver.publicKeyRaw,
                               serviceName: "svc", sessionID: session)
    let sent = try await SenderCoordinator.run(info: info, availableSecrets: [a: Data("A".utf8)],
                                               channel: goodPhone, handoffGate: .unrestricted, confirm: { _ in true })
    guard case .succeeded(let payload) = try await received else {
        Issue.record("Erwartete .succeeded trotz vorheriger stummer Verbindung"); return
    }
    let elapsed = start.duration(to: clock.now)
    #expect(sent == .sent([a]))
    #expect(payload.secretsBySourceID == [a: Data("A".utf8)])
    // Großzügige obere Schranke — der Punkt ist "die stumme Verbindung hält nicht bis zur
    // Gesamt-Deadline auf", nicht Millisekunden-Präzision.
    #expect(elapsed < .seconds(10))
}

@Test func delayedConfirmationStillSucceedsWithShortPerConnectionTimeout() async throws {
    // Zweigeteiltes Zeitlimit: `perConnectionTimeout` umschloss bisher die KOMPLETTE Verhandlung —
    // also auch das Warten auf den Bestätigungsdialog am iPhone, den die Nutzerin beliebig lange
    // offen lassen darf. Wer länger als `perConnectionTimeout` zum Lesen/Tippen braucht, dessen
    // Kopplung scheiterte: die TV schloss den Kanal, das iPhone sendete anschließend in einen toten
    // Socket. Dieser Test simuliert genau das (Bestätigung dauert 0,4 s, `perConnectionTimeout` ist
    // NUR 0,2 s) und MUSS ohne den `.ack`-Fix rot sein.
    let a = UUID()
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (tvChannel, phoneChannel) = FakePairingTransport.connectedPair()

    async let received = ReceiverCoordinator.run(
        neededSourceIDs: [a], receiver: receiver, sessionID: session,
        channels: FakePairingTransport.stream(of: [tvChannel]),
        deadline: Date().addingTimeInterval(30),
        perConnectionTimeout: 0.2
    )
    let info = QRHandshakeInfo(version: PairingProtocol.version, receiverPublicKey: receiver.publicKeyRaw,
                               serviceName: "svc", sessionID: session)
    let sent = try await SenderCoordinator.run(info: info, availableSecrets: [a: Data("A".utf8)],
                                               channel: phoneChannel, handoffGate: .unrestricted, confirm: { _ in
        // Nutzerin „tippt" 0,4 s lang — länger als `perConnectionTimeout` (0,2 s), aber weit
        // innerhalb der Gesamt-Deadline (30 s in diesem Test, s. oben).
        try? await Task.sleep(nanoseconds: 400_000_000)
        return true
    })
    guard case .succeeded(let payload) = try await received else {
        Issue.record("Erwartete .succeeded trotz Bestätigung, die länger als perConnectionTimeout dauert")
        return
    }
    #expect(sent == .sent([a]))
    #expect(payload.secretsBySourceID == [a: Data("A".utf8)])
}

@Test func silentConnectionNeverSendingAckDoesNotBlockSubsequentValidConnection() async throws {
    // Zweigeteiltes Zeitlimit, zweiter Teil: eine Verbindung, die `.need` empfängt und NIE
    // antwortet (also insbesondere NIE ein `.ack` sendet), darf trotz des jetzt zweigeteilten
    // Zeitlimits nicht länger blockieren als `perConnectionTimeout` — und die nachfolgende
    // ECHTE Verbindung (inkl. ihrer verzögerten Bestätigung) muss trotzdem gelingen.
    let a = UUID()
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (silentTV, _) = FakePairingTransport.connectedPair() // Phone-Seite sendet nie ein `.ack`.
    let (goodTV, goodPhone) = FakePairingTransport.connectedPair()

    let clock = ContinuousClock()
    let start = clock.now
    async let received = ReceiverCoordinator.run(
        neededSourceIDs: [a], receiver: receiver, sessionID: session,
        channels: FakePairingTransport.stream(of: [silentTV, goodTV]),
        deadline: Date().addingTimeInterval(30),
        perConnectionTimeout: 0.2
    )
    let info = QRHandshakeInfo(version: PairingProtocol.version, receiverPublicKey: receiver.publicKeyRaw,
                               serviceName: "svc", sessionID: session)
    let sent = try await SenderCoordinator.run(info: info, availableSecrets: [a: Data("A".utf8)],
                                               channel: goodPhone, handoffGate: .unrestricted, confirm: { _ in
        try? await Task.sleep(nanoseconds: 400_000_000) // ebenfalls verzögert, s. Test oben.
        return true
    })
    guard case .succeeded(let payload) = try await received else {
        Issue.record("Erwartete .succeeded trotz vorheriger Verbindung ohne .ack"); return
    }
    let elapsed = start.duration(to: clock.now)
    #expect(sent == .sent([a]))
    #expect(payload.secretsBySourceID == [a: Data("A".utf8)])
    // Wie oben (B-690): 0,2 s erlaubter Zeitanteil gegen 30 s Gesamt-Deadline — die Grenze liegt
    // weit von beidem entfernt.
    #expect(elapsed < .seconds(10))
}

@Test func foreignDeclinedSessionIDIsIgnored() async throws {
    // Sicherheits-Audit, Härtungsbeweis 1 — Teardown abgewehrt: Prämisse dieses Tests hat
    // sich verschoben. Vorher konnte JEDES LAN-Gerät die im Klartext übertragene `.need`-`sessionID`
    // echoen, bestand damit Phase 1 sofort (reines `.ack(sessionID:)`-Echo) und der eigentliche Test
    // bewies, dass ein ANSCHLIESSENDES `.declined` mit fremder `sessionID` trotzdem ignoriert wird.
    // Jetzt scheitert das Rogue-Gerät schon VOR diesem `.declined`-Check: es kennt den echten
    // Empfänger-Public-Key aus dem QR nicht (nie gescannt) und kann deshalb keinen gültigen
    // `.ack`-Tag bilden (s. `PairingCrypto.verifyControl`). Der Test beweist dieselbe Eigenschaft aus
    // Nutzersicht weiter: ein Teardown-Versuch (gefälschtes `.ack` + `.declined`) darf die Sitzung
    // NICHT beenden — das echte iPhone verbindet sich danach und gewinnt.
    let a = UUID()
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let foreignSession = UUID()
    let (rogueTV, roguePhone) = FakePairingTransport.connectedPair()
    let (goodTV, goodPhone) = FakePairingTransport.connectedPair()

    async let received = ReceiverCoordinator.run(
        neededSourceIDs: [a], receiver: receiver, sessionID: session,
        channels: FakePairingTransport.stream(of: [rogueTV, goodTV]),
        deadline: Date().addingTimeInterval(30)
    )
    // Das "Rogue"-Gerät bekommt `.need` (das `sessionID` bewusst im Klartext trägt, s.
    // `PairingProtocol`), kennt aber NICHT den echten Empfänger-Public-Key — sein `.ack` ist deshalb
    // strukturell gültig codiert, aber gegen ein EIGENES, mit der Sitzung unverbundenes Schlüsselpaar
    // authentifiziert und damit kryptografisch wertlos. Scheitert bereits in Phase 1, das
    // nachfolgende `.declined` für eine FREMDE Session (W2) wird nie mehr ausgewertet.
    Task {
        _ = try? await roguePhone.receive()
        if let forgedAck = try? PairingCrypto.authenticateControl(
            kind: .ack, toReceiverPublicKey: PairingCrypto.makeKeyPair().publicKeyRaw, sessionID: session
        ) {
            try? await roguePhone.send(
                PairingMessage.ack(senderPublicKey: forgedAck.senderPublicKey, tag: forgedAck.tag).encoded()
            )
        }
        try? await roguePhone.send(PairingMessage.declined(sessionID: foreignSession).encoded())
    }
    let info = QRHandshakeInfo(version: PairingProtocol.version, receiverPublicKey: receiver.publicKeyRaw,
                               serviceName: "svc", sessionID: session)
    let sent = try await SenderCoordinator.run(info: info, availableSecrets: [a: Data("A".utf8)],
                                               channel: goodPhone, handoffGate: .unrestricted, confirm: { _ in true })
    guard case .succeeded(let payload) = try await received else {
        Issue.record("Erwartete .succeeded trotz gefälschtem Rogue-.ack + fremder .declined-sessionID"); return
    }
    #expect(sent == .sent([a]))
    #expect(payload.secretsBySourceID == [a: Data("A".utf8)])
}

@Test func ackThenSilentConnectionDoesNotBlockConcurrentValidConnection() async throws {
    // Nebenläufige Verhandlungen (Sicherheits-Audit,
    // Härtungsbeweis 2 — Slot-Belegung abgewehrt): Ursprünglich bewies dieser Test, dass eine
    // Verbindung, die die im Klartext übertragene `.need`-`sessionID` bloß ECHOTE (bestand Phase 1
    // damit sofort) und danach schwieg, dank nebenläufiger Verhandlung keinen exklusiven Slot mehr
    // blockiert. Dieser Angriffsvektor ist mit dem authentifizierten `.ack` bereits VOR Phase 2
    // geschlossen (s. `PairingMessage.ack`-Doku): ein Gerät ohne den Empfänger-Public-Key aus dem QR
    // kann gar kein gültiges `.ack` mehr erzeugen. Der Test bleibt als Härtungsbeweis bestehen: das
    // feindselige Gerät echot ein UNGÜLTIGES `.ack` (eigenes, mit der Sitzung unverbundenes
    // Schlüsselpaar) und schweigt danach — scheitert damit bereits in Phase 1 (statt erst durch
    // Schweigen in Phase 2 aufzufallen) und wird binnen `perConnectionTimeout` verworfen, während die
    // ECHTE Verbindung nebenläufig gewinnt.
    let a = UUID()
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (hostileTV, hostilePhone) = FakePairingTransport.connectedPair()
    let (goodTV, goodPhone) = FakePairingTransport.connectedPair()

    let clock = ContinuousClock()
    let start = clock.now
    async let received = ReceiverCoordinator.run(
        neededSourceIDs: [a], receiver: receiver, sessionID: session,
        channels: FakePairingTransport.stream(of: [hostileTV, goodTV]),
        deadline: Date().addingTimeInterval(30)
    )
    // Feindseliger Client: bekommt `.need`, kennt aber NICHT den echten Empfänger-Public-Key (nie
    // den QR gescannt) — sein `.ack` authentifiziert gegen ein EIGENES, unabhängiges Schlüsselpaar
    // und scheitert deshalb an `PairingCrypto.verifyControl`. Schweigt danach für immer.
    Task {
        _ = try? await hostilePhone.receive()
        if let forgedAck = try? PairingCrypto.authenticateControl(
            kind: .ack, toReceiverPublicKey: PairingCrypto.makeKeyPair().publicKeyRaw, sessionID: session
        ) {
            try? await hostilePhone.send(
                PairingMessage.ack(senderPublicKey: forgedAck.senderPublicKey, tag: forgedAck.tag).encoded()
            )
        }
    }
    let info = QRHandshakeInfo(version: PairingProtocol.version, receiverPublicKey: receiver.publicKeyRaw,
                               serviceName: "svc", sessionID: session)
    let sent = try await SenderCoordinator.run(info: info, availableSecrets: [a: Data("A".utf8)],
                                               channel: goodPhone, handoffGate: .unrestricted, confirm: { _ in true })
    guard case .succeeded(let payload) = try await received else {
        Issue.record("Erwartete .succeeded trotz paralleler ack-Fälschung-dann-still-Verbindung"); return
    }
    let elapsed = start.duration(to: clock.now)
    #expect(sent == .sent([a]))
    #expect(payload.secretsBySourceID == [a: Data("A".utf8)])
    // Wie oben (B-690): "wartet nicht auf die feindselige Verbindung bis zur Gesamt-Deadline
    // (30 s)" — nicht Millisekunden-Präzision und erst recht nicht die Tagesform der Maschine.
    #expect(elapsed < .seconds(10))
}

// MARK: - Regression (Verteiler-Deadlock)
//
// Alle Tests oben nutzen `FakePairingTransport.stream(of:)`, der seinen Strom SOFORT `finish()`t
// (endlich) — genau das verbarg den `fillPool()`-Deadlock: ein weiterer `iterator.next()`-Aufruf
// NACH dem letzten Kanal liefert dort sofort `nil` statt zu blockieren. Der echte Produktions-Strom
// (`NetworkPairingAdvertiser.advertise`) endet NIE von selbst. Die folgenden Tests nutzen deshalb
// `FakePairingTransport.openEndedStream(of:)`, der das nachbildet — bei GENAU einer verbindenden
// echten Verbindung blockierte die vorherige Implementierung auf einem WEITEREN `iterator.next()`,
// obwohl die Verhandlung für die eine Verbindung bereits erfolgreich abgeschlossen war; das Ergebnis
// wurde erst gelesen, nachdem die GESAMTE Deadline verstrichen war (`.timedOut` statt `.succeeded`).

@Test func p1RegressionSingleConnectionOnOpenStreamSucceedsQuickly() async throws {
    // Der Standardfall am echten Gerät: GENAU EIN iPhone koppelt, der Bonjour-Strom bleibt danach
    // offen (es kommt keine zweite Verbindung). Ohne den Fix hängt die Auswertung des bereits
    // erfolgreichen Ergebnisses an einem blockierenden `iterator.next()` bis zur vollen Deadline
    // (hier 30 s) und liefert `.timedOut` statt `.succeeded`. Der Normalfall braucht Bruchteile einer
    // Sekunde; die Grenze von 10 s liegt weit von beidem entfernt (B-690).
    let a = UUID()
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (tvChannel, phoneChannel) = FakePairingTransport.connectedPair()
    let (openStream, continuation) = FakePairingTransport.openEndedStream(of: [tvChannel])

    let clock = ContinuousClock()
    let start = clock.now
    async let received = ReceiverCoordinator.run(
        neededSourceIDs: [a], receiver: receiver, sessionID: session,
        channels: openStream,
        deadline: Date().addingTimeInterval(30)
    )
    let info = QRHandshakeInfo(version: PairingProtocol.version, receiverPublicKey: receiver.publicKeyRaw,
                               serviceName: "svc", sessionID: session)
    let sent = try await SenderCoordinator.run(info: info, availableSecrets: [a: Data("A".utf8)],
                                               channel: phoneChannel, handoffGate: .unrestricted, confirm: { _ in true })
    guard case .succeeded(let payload) = try await received else {
        Issue.record("Erwartete .succeeded auf offenem Strom mit genau EINER echten Verbindung")
        return
    }
    let elapsed = start.duration(to: clock.now)
    continuation.finish() // Aufräumen (s. `openEndedStream`-Doku) — erst NACH der Auswertung.
    #expect(sent == .sent([a]))
    #expect(payload.secretsBySourceID == [a: Data("A".utf8)])
    #expect(elapsed < .seconds(10))
}

@Test func p1RegressionAckThenSilentConnectionOnOpenStreamStillSucceeds() async throws {
    // Kombiniert die nebenläufigen Verhandlungen (ack-Fälschung-dann-schweigen blockiert keinen exklusiven Slot) mit dem
    // offenen Produktions-Strom (Verteiler-Deadlock) — beide Fixes müssen ZUSAMMEN greifen: die feindselige
    // Verbindung darf weder den Slot noch den Verteiler-Task blockieren, während die echte
    // Verbindung parallel verhandelt.
    //
    // Sicherheits-Audit: das gefälschte `.ack` scheitert jetzt schon in Phase 1
    // (statt erst durch Schweigen in Phase 2 aufzufallen) — ein Gerät ohne den Empfänger-Public-Key
    // aus dem QR kann keinen gültigen Tag erzeugen (s. `PairingMessage.ack`-Doku). Die Assertions
    // bleiben unverändert, nur die Konstruktion des feindseligen `.ack` unten wechselt von einem
    // gültigen `sessionID`-Echo zu einer Fälschung mit einem eigenen, unabhängigen Schlüsselpaar.
    let a = UUID()
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (hostileTV, hostilePhone) = FakePairingTransport.connectedPair()
    let (goodTV, goodPhone) = FakePairingTransport.connectedPair()
    let (openStream, continuation) = FakePairingTransport.openEndedStream(of: [hostileTV, goodTV])

    let clock = ContinuousClock()
    let start = clock.now
    async let received = ReceiverCoordinator.run(
        neededSourceIDs: [a], receiver: receiver, sessionID: session,
        channels: openStream,
        deadline: Date().addingTimeInterval(30)
    )
    // Feindseliger Client: bekommt `.need`, kennt aber NICHT den echten Empfänger-Public-Key — sein
    // `.ack` authentifiziert gegen ein EIGENES Schlüsselpaar und scheitert deshalb an
    // `PairingCrypto.verifyControl`. Schweigt danach für immer.
    Task {
        _ = try? await hostilePhone.receive()
        if let forgedAck = try? PairingCrypto.authenticateControl(
            kind: .ack, toReceiverPublicKey: PairingCrypto.makeKeyPair().publicKeyRaw, sessionID: session
        ) {
            try? await hostilePhone.send(
                PairingMessage.ack(senderPublicKey: forgedAck.senderPublicKey, tag: forgedAck.tag).encoded()
            )
        }
    }
    let info = QRHandshakeInfo(version: PairingProtocol.version, receiverPublicKey: receiver.publicKeyRaw,
                               serviceName: "svc", sessionID: session)
    let sent = try await SenderCoordinator.run(info: info, availableSecrets: [a: Data("A".utf8)],
                                               channel: goodPhone, handoffGate: .unrestricted, confirm: { _ in true })
    guard case .succeeded(let payload) = try await received else {
        Issue.record("Erwartete .succeeded trotz ack-dann-schweigen-Verbindung auf offenem Strom")
        return
    }
    let elapsed = start.duration(to: clock.now)
    continuation.finish()
    #expect(sent == .sent([a]))
    #expect(payload.secretsBySourceID == [a: Data("A".utf8)])
    #expect(elapsed < .seconds(10))
}

@Test func p1RegressionParkedConnectionPromotesAfterPoolFrees() async throws {
    // `maxConcurrentConnections: 1` erzwingt Backpressure — die zweite (echte) Verbindung
    // aus dem offenen Strom wird geparkt (`pending`), bis die erste (stumme) Verhandlung an ihrem
    // `perConnectionTimeout` scheitert und ihren Slot freigibt; erst dann rückt die geparkte
    // Verbindung nach und wird verhandelt.
    let a = UUID()
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (silentTV, _) = FakePairingTransport.connectedPair() // Phone-Seite antwortet nie.
    let (goodTV, goodPhone) = FakePairingTransport.connectedPair()
    let (openStream, continuation) = FakePairingTransport.openEndedStream(of: [silentTV, goodTV])

    let clock = ContinuousClock()
    let start = clock.now
    async let received = ReceiverCoordinator.run(
        neededSourceIDs: [a], receiver: receiver, sessionID: session,
        channels: openStream,
        deadline: Date().addingTimeInterval(30),
        perConnectionTimeout: 0.2,
        maxConcurrentConnections: 1
    )
    let info = QRHandshakeInfo(version: PairingProtocol.version, receiverPublicKey: receiver.publicKeyRaw,
                               serviceName: "svc", sessionID: session)
    let sent = try await SenderCoordinator.run(info: info, availableSecrets: [a: Data("A".utf8)],
                                               channel: goodPhone, handoffGate: .unrestricted, confirm: { _ in true })
    guard case .succeeded(let payload) = try await received else {
        Issue.record("Erwartete .succeeded nach Nachrücken der geparkten Verbindung"); return
    }
    let elapsed = start.duration(to: clock.now)
    continuation.finish()
    #expect(sent == .sent([a]))
    #expect(payload.secretsBySourceID == [a: Data("A".utf8)])
    #expect(elapsed < .seconds(10))
}

@Test func p1RegressionAckThenSilentOnOpenStreamTimesOutPromptly() async throws {
    // Ohne eine zweite, echte Verbindung MUSS die Sitzung trotz des offenen Produktions-Stroms
    // zeitnah nach der (kurzen Test-)Deadline mit `.timedOut` zurückkehren — kein Hänger am
    // blockierenden Acceptor.
    //
    // Sicherheits-Audit: das gefälschte `.ack` scheitert jetzt schon in Phase 1 (statt
    // erst durch Schweigen in Phase 2) — Assertion (`.timedOut`, zeitnah) bleibt unverändert.
    let a = UUID()
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (hostileTV, hostilePhone) = FakePairingTransport.connectedPair()
    let (openStream, continuation) = FakePairingTransport.openEndedStream(of: [hostileTV])

    Task {
        _ = try? await hostilePhone.receive()
        if let forgedAck = try? PairingCrypto.authenticateControl(
            kind: .ack, toReceiverPublicKey: PairingCrypto.makeKeyPair().publicKeyRaw, sessionID: session
        ) {
            try? await hostilePhone.send(
                PairingMessage.ack(senderPublicKey: forgedAck.senderPublicKey, tag: forgedAck.tag).encoded()
            )
        }
    }

    let clock = ContinuousClock()
    let start = clock.now
    let outcome = try await ReceiverCoordinator.run(
        neededSourceIDs: [a], receiver: receiver, sessionID: session,
        channels: openStream,
        deadline: Date().addingTimeInterval(0.3)
    )
    let elapsed = start.duration(to: clock.now)
    continuation.finish()
    #expect(outcome == .timedOut)
    #expect(elapsed < .seconds(10))
}

@Test func p1RegressionNoConnectionOnOpenStreamTimesOutPromptly() async throws {
    // Variante ohne jede Verbindung: der offene Strom liefert NIE einen Kanal — der Verteiler-Task
    // muss trotzdem korrekt auf die Deadline reagieren statt am blockierenden Acceptor hängen zu bleiben.
    let a = UUID()
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (openStream, continuation) = FakePairingTransport.openEndedStream(of: [])

    let clock = ContinuousClock()
    let start = clock.now
    let outcome = try await ReceiverCoordinator.run(
        neededSourceIDs: [a], receiver: receiver, sessionID: session,
        channels: openStream,
        deadline: Date().addingTimeInterval(0.3)
    )
    let elapsed = start.duration(to: clock.now)
    continuation.finish()
    #expect(outcome == .timedOut)
    #expect(elapsed < .seconds(10))
}

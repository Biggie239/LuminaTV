import Testing
import Foundation
@testable import IPTVPairing

/// „Unbegrenztes confirm-Await vs. Session-Lebenszyklus" (B-520, STRUKTURELL):
/// `SenderCoordinator.run` wartete nach dem `.ack`-Send bisher
/// UNBEGRENZT auf `confirm`. Stirbt die TV-Sitzung währenddessen (Gesamt-Deadline, „Neu anzeigen",
/// Screen verlassen), schließt die Empfangsseite ihre Verbindung bereits zuverlässig — aber der
/// Sender hörte währenddessen NICHT auf dem Socket, der Bestätigungsdialog blieb auf einer toten
/// Session für immer offen. Diese Tests MÜSSEN ohne den Fix ROT sein (Hang/Timeout des Test-Runners
/// bzw. ein falscher Ausgang statt `.expired`).
///
/// `delayedConfirmationStillSucceedsWithShortPerConnectionTimeout` und
/// `cancelledConfirmationPropagatesInsteadOfSendingDeclined` (beide in
/// `PairingCoordinatorEndToEndTests.swift`) bleiben die Regressionswächter für den Happy-Path bzw.
/// echte Cancellation — hier absichtlich nicht dupliziert.

@Test func senderExpiresWhenReceiverDeadlineEndsDuringConfirmation() async throws {
    // End-to-End über die Close-Propagation des Fakes: die ECHTE `ReceiverCoordinator`-Deadline
    // (0,3 s) bricht die TV-seitige Verhandlung ab, ihr `defer { channel.close() }` schließt
    // `tvChannel` — das muss über `FakeQueue.close(error:)` bis zum Sender durchschlagen, während
    // dessen `confirm` noch (cancellation-fähig) wartet.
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

    let clock = ContinuousClock()
    let start = clock.now
    let sent = try await SenderCoordinator.run(
        info: info, availableSecrets: [a: Data("A".utf8)], channel: phoneChannel,
        handoffGate: .unrestricted, confirm: { _ in
            // Nutzerin tippt NIE — nur eine cancellation-fähige Wartezeit, deutlich länger als die
            // Empfänger-Deadline. Ohne den Fix hinge `run` hier für immer.
            try await Task.sleep(nanoseconds: 60_000_000_000)
            return true
        }
    )
    let elapsed = start.duration(to: clock.now)
    #expect(sent == .expired)
    #expect(try await received == .timedOut)
    // Die Schranke trennt ZWEI VERHALTEN, sie misst nicht die Maschine (B-688): Ohne den Fix
    // wartet `run` die 60 Sekunden der Bestätigungs-Attrappe ab; mit ihm kehrt es unmittelbar nach
    // dem Kanaltod zurück (im Normalfall in Bruchteilen einer Sekunde). Jeder Wert deutlich
    // zwischen beiden trägt — die vorherigen 3 Sekunden lagen dagegen nah genug am Normalfall, um
    // unter Last eines sequenziellen Simulatorlaufs zuzuschlagen, ohne dass sich am Verhalten
    // etwas geändert hätte. Genau so eine Zusicherung flattert.
    #expect(elapsed < .seconds(30))
}

@Test func senderExpiresWhenTVClosesConnectionExplicitlyAfterAck() async throws {
    // Direktere Variante ohne Abhängigkeit von `ReceiverCoordinator`s Deadline-Timing: eine von Hand
    // nachgebildete TV-Rolle schließt die Verbindung SOFORT nach dem `.ack` — deckt denselben Pfad
    // deterministisch ab (Deadline, „Neu anzeigen", Screen verlassen, TV-Absturz — jeder dieser
    // Fälle endet aus Sender-Sicht identisch: die Verbindung ist weg).
    let a = UUID()
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (tvChannel, phoneChannel) = FakePairingTransport.connectedPair()
    let info = QRHandshakeInfo(version: PairingProtocol.version, receiverPublicKey: receiver.publicKeyRaw,
                               serviceName: "svc", sessionID: session)

    Task {
        try? await tvChannel.send(PairingMessage.need(sourceIDs: [a], sessionID: session).encoded())
        _ = try? await tvChannel.receive() // liest das `.ack`
        tvChannel.close()
    }

    let sent = try await SenderCoordinator.run(
        info: info, availableSecrets: [a: Data("A".utf8)], channel: phoneChannel,
        handoffGate: .unrestricted, confirm: { _ in
            try await Task.sleep(nanoseconds: 60_000_000_000)
            return true
        }
    )
    #expect(sent == .expired)
}

@Test func unexpectedDataAfterAckExpiresSenderInsteadOfHanging() async throws {
    // Nicht nur ein FEHLER auf dem Kanal muss als "Gegenstelle weg" gelten, sondern JEDES Ende des
    // Wächter-`receive()`-Aufrufs — auch wenn tatsächlich (unerwartete) Daten ankommen, z. B. ein
    // Protokollverstoß/Bug auf TV-Seite. Ohne diese Breite würde der Wächter hier für immer auf ein
    // reguläres `.declined`/`.sealed` warten, das nie kommt.
    let a = UUID()
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (tvChannel, phoneChannel) = FakePairingTransport.connectedPair()
    let info = QRHandshakeInfo(version: PairingProtocol.version, receiverPublicKey: receiver.publicKeyRaw,
                               serviceName: "svc", sessionID: session)

    Task {
        try? await tvChannel.send(PairingMessage.need(sourceIDs: [a], sessionID: session).encoded())
        _ = try? await tvChannel.receive() // liest das `.ack`
        // Unerwartet: ein zweites `.need` statt eines regulären `.declined`/`.sealed`.
        try? await tvChannel.send(PairingMessage.need(sourceIDs: [a], sessionID: session).encoded())
    }

    let sent = try await SenderCoordinator.run(
        info: info, availableSecrets: [a: Data("A".utf8)], channel: phoneChannel,
        handoffGate: .unrestricted, confirm: { _ in
            try await Task.sleep(nanoseconds: 60_000_000_000)
            return true
        }
    )
    #expect(sent == .expired)
}

@Test func declinedSendFailureStillReportsDeclined() async throws {
    // Best-effort-Fix: das `.declined`-Frame ist reine Höflichkeit an eine ggf. bereits tote TV —
    // das Nutzer-Ergebnis IST "abgelehnt", unabhängig davon, ob dieses Frame noch ankommt. Ein
    // Sende-Fehler darf `.declined` deshalb NICHT in einen geworfenen Fehler verwandeln.
    let a = UUID()
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (tvChannel, phoneChannel) = FakePairingTransport.connectedPair()
    let wrapped = SendFailingAfterFirstChannel(base: phoneChannel, failure: PairingTransportError.notFound)

    Task { try? await tvChannel.send(PairingMessage.need(sourceIDs: [a], sessionID: session).encoded()) }

    let info = QRHandshakeInfo(version: PairingProtocol.version, receiverPublicKey: receiver.publicKeyRaw,
                               serviceName: "svc", sessionID: session)
    let sent = try await SenderCoordinator.run(
        info: info, availableSecrets: [a: Data("A".utf8)], channel: wrapped, handoffGate: .unrestricted, confirm: { _ in false }
    )
    #expect(sent == .declined)
}

/// Test-Helfer: umhüllt einen echten `PairingChannel`, lässt aber jeden `send()`-Aufruf NACH dem
/// ersten (das `.ack`) fehlschlagen — simuliert eine TV, die zwischen `.ack` und `.declined` bereits
/// die Verbindung verloren hat (WLAN-Pfadverlust, Absturz), WÄHREND `receive()` (der Wächter in
/// `SenderCoordinator`) unverändert auf die Basis durchgereicht wird.
private struct SendFailingAfterFirstChannel: PairingChannel {
    let base: any PairingChannel
    let failure: Error
    let sendCount = SendCounter()

    func send(_ data: Data) async throws {
        let isFirst = await sendCount.increment() == 1
        if isFirst {
            try await base.send(data)
        } else {
            throw failure
        }
    }
    func receive() async throws -> Data { try await base.receive() }
    func close() { base.close() }
}

private actor SendCounter {
    private var count = 0
    func increment() -> Int {
        count += 1
        return count
    }
}

import Testing
import Foundation
@testable import IPTVPairing

// B-525 Task 6 (Pairing v2, Draft-Sitzungen): additiv zu B-520, TDD RED→GREEN.
//
// Deckt laut Brief ab: Roundtrip des Draft-Payloads in EXAKT dem Bestandsformat (M3U-URL-UTF-8,
// `XtreamCredentialPayload`-JSON, TMDB-Key-UTF-8 — `IPTVPairingTests` darf `IPTVSync` NICHT
// importieren, Modul-Grenze, daher die Xtream-JSON-Form hier nur SIMULIERT als roher Byte-Blob),
// v2-QR-Decode, „alter Stand" lehnt v2 als `.unsupportedVersion` ab, und eine End-to-End
// Draft-Sitzung über das `FakePairingTransport`-Muster (wie die bestehenden B-520-E2E-Tests).
//
// B-520-Regressionsschutz: keine Zeile dieser Datei verändert bestehende Tests — alle
// `PairingCoordinatorEndToEndTests`/`QRHandshakeInfoTests`/etc. bleiben unverändert grün (separat
// verifiziert, s. Task-6-Report).

// MARK: - PairingDraftPayload Roundtrip (secret in EXAKT dem Bestandsformat)

@Test func pairingDraftPayloadRoundTripsM3U() throws {
    let secret = Data("http://example.com/playlist.m3u8".utf8)
    let payload = PairingDraftPayload(kind: .m3u, displayName: "CineStream 4K", secret: secret)
    let decoded = try PairingDraftPayload.decoded(from: try payload.encoded())
    #expect(decoded == payload)
    #expect(decoded.secret == secret)
}

@Test func pairingDraftPayloadRoundTripsXtream() throws {
    // Simuliert exakt die Form von `XtreamCredentialPayload.encoded()` (IPTVSync) — hier nicht
    // importierbar (Modulgrenze IPTVPairing/IPTVPairingTests → IPTVSync ist untersagt). Der Punkt
    // dieses Tests: `PairingDraftPayload` behandelt `secret` als opaken `Data`-Blob und darf ihn
    // beim Roundtrip nicht antasten — unabhängig vom tatsächlichen Inhalt.
    let json = """
    {"host":"example.com","port":443,"username":"user","password":"pass","https":true}
    """
    let secret = Data(json.utf8)
    let payload = PairingDraftPayload(kind: .xtream, displayName: "Mein Xtream", secret: secret)
    let decoded = try PairingDraftPayload.decoded(from: try payload.encoded())
    #expect(decoded == payload)
    #expect(decoded.secret == secret)
}

@Test func pairingDraftPayloadRoundTripsTMDBKey() throws {
    let secret = Data("abcdef0123456789abcdef0123456789".utf8)
    let payload = PairingDraftPayload(kind: .tmdbKey, displayName: "", secret: secret)
    let decoded = try PairingDraftPayload.decoded(from: try payload.encoded())
    #expect(decoded == payload)
    #expect(decoded.secret == secret)
}

// MARK: - PairingMessage.needDraft Roundtrip

@Test func needDraftMessageRoundTrips() throws {
    let session = UUID()
    let message = PairingMessage.needDraft(kinds: [.m3u, .xtream], sessionID: session)
    let decoded = try PairingMessage.decoded(from: try message.encoded())
    #expect(decoded == message)
}

// MARK: - QR v2 Decode

@Test func qrHandshakeInfoDecodesDraftVersionWhenExplicitlyAccepted() throws {
    let info = QRHandshakeInfo(version: PairingProtocol.draftVersion,
                              receiverPublicKey: Data(repeating: 0xCD, count: 32),
                              serviceName: "LuminaTV-Draft", sessionID: UUID())
    let decoded = try QRHandshakeInfo.decoded(
        from: info.encodedString(), acceptedVersions: [PairingProtocol.version, PairingProtocol.draftVersion]
    )
    #expect(decoded == info)
}

@Test func oldStandRejectsDraftVersionAsUnsupported() throws {
    // "Alter Stand": ruft `decoded(from:)` OHNE das neue `acceptedVersions`-Argument auf — GENAU
    // das Verhalten eines Builds, der `PairingDraftKind`/v2 noch nicht kennt (der Parameter trägt
    // einen Default, alte Call-Sites bleiben byte-identisch). Ein v2-QR muss daran sauber als
    // `.unsupportedVersion` scheitern statt (fälschlich) entschlüsselt zu werden.
    let info = QRHandshakeInfo(version: PairingProtocol.draftVersion,
                              receiverPublicKey: Data(repeating: 0xCD, count: 32),
                              serviceName: "LuminaTV-Draft", sessionID: UUID())
    #expect(throws: PairingDecodingError.unsupportedVersion(PairingProtocol.draftVersion)) {
        _ = try QRHandshakeInfo.decoded(from: info.encodedString())
    }
}

@Test func classicVersionStillDecodesWithoutAcceptedVersionsArgument() throws {
    // Byte-identisch-Nachweis: der klassische v1-Aufruf (kein `acceptedVersions`-Argument) bleibt
    // unverändert erfolgreich — dieselbe Assertion wie `QRHandshakeInfoTests.
    // qrHandshakeInfoRoundTrips`, hier zusätzlich als Teil der Task-6-Suite.
    let info = QRHandshakeInfo(version: PairingProtocol.version,
                              receiverPublicKey: Data(repeating: 0xAB, count: 32),
                              serviceName: "LuminaTV-8F3A", sessionID: UUID())
    #expect(try QRHandshakeInfo.decoded(from: info.encodedString()) == info)
}

// MARK: - Kurz-Code (reine Anzeige, kein Protokollfeld)

@Test func shortCodeIsDeterministicForSameSessionID() {
    let session = UUID()
    #expect(QRHandshakeInfo.shortCode(for: session) == QRHandshakeInfo.shortCode(for: session))
}

@Test func shortCodeIsFourDigits() {
    let code = QRHandshakeInfo.shortCode(for: UUID())
    #expect(code.count == 4)
    #expect(code.allSatisfy { $0.isNumber })
}

// MARK: - End-to-End Draft-Sitzung (FakePairingTransport-Muster wie B-520-E2E)

@Test func endToEndDraftSessionTransfersM3UPayload() async throws {
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (tvChannel, phoneChannel) = FakePairingTransport.connectedPair()

    async let received = ReceiverCoordinator.runDraft(
        acceptedKinds: [.m3u, .xtream], receiver: receiver, sessionID: session,
        channels: FakePairingTransport.stream(of: [tvChannel]),
        deadline: Date().addingTimeInterval(5)
    )
    let info = QRHandshakeInfo(version: PairingProtocol.draftVersion, receiverPublicKey: receiver.publicKeyRaw,
                              serviceName: "svc", sessionID: session)
    let payload = PairingDraftPayload(kind: .m3u, displayName: "CineStream", secret: Data("http://x/y.m3u8".utf8))
    let sent = try await SenderCoordinator.runDraft(info: info, channel: phoneChannel, handoffGate: .unrestricted) { _ in payload }

    guard case .succeeded(let receivedPayload) = try await received else {
        Issue.record("Erwartete .succeeded"); return
    }
    #expect(sent == .sent)
    #expect(receivedPayload == payload)
}

/// B-822 (PR 5b): Ein eigener TMDB-Schlüssel wird nicht mehr angenommen. Verlangt eine Empfängerseite
/// ausschließlich ihn, endet die Sitzung sofort mit `.declined` — ohne Listener und ohne Wartezeit.
@Test func draftReceiverDeclinesTMDBKeyOnlyRequestWithoutWaiting() async throws {
    let receiver = PairingCrypto.makeKeyPair()
    let (tvChannel, _) = FakePairingTransport.connectedPair()

    let outcome = try await ReceiverCoordinator.runDraft(
        acceptedKinds: [.tmdbKey], receiver: receiver, sessionID: UUID(),
        channels: FakePairingTransport.stream(of: [tvChannel]),
        deadline: Date().addingTimeInterval(30)
    )
    #expect(outcome == .declined)
}

/// Ein Gerät mit Version 1.1 fragt `.needDraft(kinds: [.tmdbKey])`. Der Sender (1.2) muss die
/// Nachricht noch lesen, den Handshake beantworten und dann ablehnen — ohne den Nutzer zu fragen
/// und ohne Absturz. Das Gegenstück hört `.declined`, wie bei einem Nein des Nutzers.
@Test func draftSenderDeclinesTMDBKeyOnlyRequestAsUnsupported() async throws {
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (tvChannel, phoneChannel) = FakePairingTransport.connectedPair()

    // Die Seite von Version 1.1: fragt den TMDB-Schlüssel an, prüft den Handshake, wartet auf die Antwort.
    let legacyReceiver = Task { () -> PairingMessage? in
        try await tvChannel.send(PairingMessage.needDraft(kinds: [.tmdbKey], sessionID: session).encoded())
        guard case .ack = try PairingMessage.decoded(from: try await tvChannel.receive()) else { return nil }
        return try PairingMessage.decoded(from: try await tvChannel.receive())
    }
    let info = QRHandshakeInfo(version: PairingProtocol.draftVersion, receiverPublicKey: receiver.publicKeyRaw,
                              serviceName: "svc", sessionID: session)
    let askedUser = AskedFlag()
    let outcome = try await SenderCoordinator.runDraft(info: info, channel: phoneChannel, handoffGate: .unrestricted) { _ in
        await askedUser.set()
        return nil
    }

    #expect(outcome == .unsupportedRequest)
    #expect(await askedUser.value == false, "Der Nutzer hat nichts zu wählen und darf nicht gefragt werden.")
    #expect(try await legacyReceiver.value == .declined(sessionID: session))
}

/// Verlangt die Empfängerseite mehrere Arten und ist `.tmdbKey` eine davon, sieht der Nutzer nur die
/// übrigen — der Entwurf kann den TMDB-Schlüssel nicht mehr tragen.
@Test func draftSenderOffersOnlySupportedKindsFromMixedRequest() async throws {
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (tvChannel, phoneChannel) = FakePairingTransport.connectedPair()
    Task {
        try? await tvChannel.send(PairingMessage.needDraft(kinds: [.m3u, .tmdbKey], sessionID: session).encoded())
    }
    let info = QRHandshakeInfo(version: PairingProtocol.draftVersion, receiverPublicKey: receiver.publicKeyRaw,
                              serviceName: "svc", sessionID: session)
    let offered = KindsBox()
    _ = try await SenderCoordinator.runDraft(info: info, channel: phoneChannel, handoffGate: .unrestricted) { kinds in
        await offered.set(kinds)
        return nil
    }
    #expect(await offered.value == [.m3u])
}

private actor AskedFlag {
    private(set) var value = false
    func set() { value = true }
}

private actor KindsBox {
    private(set) var value: Set<PairingDraftKind> = []
    func set(_ kinds: Set<PairingDraftKind>) { value = kinds }
}

@Test func draftSessionDeclinedEndsCleanly() async throws {
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (tvChannel, phoneChannel) = FakePairingTransport.connectedPair()

    async let received = ReceiverCoordinator.runDraft(
        acceptedKinds: [.m3u, .xtream], receiver: receiver, sessionID: session,
        channels: FakePairingTransport.stream(of: [tvChannel]),
        deadline: Date().addingTimeInterval(5)
    )
    let info = QRHandshakeInfo(version: PairingProtocol.draftVersion, receiverPublicKey: receiver.publicKeyRaw,
                              serviceName: "svc", sessionID: session)
    let sent = try await SenderCoordinator.runDraft(info: info, channel: phoneChannel, handoffGate: .unrestricted) { _ in nil }
    #expect(sent == .declined)
    #expect(try await received == .declined)
}

@Test func draftSessionTimesOutWhenPeerNeverConnects() async throws {
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (tvChannel, _) = FakePairingTransport.connectedPair() // Phone-Seite antwortet nie.

    let outcome = try await ReceiverCoordinator.runDraft(
        acceptedKinds: [.m3u], receiver: receiver, sessionID: session,
        channels: FakePairingTransport.stream(of: [tvChannel]),
        deadline: Date().addingTimeInterval(0.3)
    )
    #expect(outcome == .timedOut)
}

@Test func draftReceiverRejectsSessionMismatch() async throws {
    // Analog zu `PairingCoordinatorEndToEndTests.senderRejectsMismatchedSessionID` (O1): das
    // iPhone prüft die `sessionID` aus `.needDraft` gegen die aus dem gescannten QR.
    let receiver = PairingCrypto.makeKeyPair()
    let (tvChannel, phoneChannel) = FakePairingTransport.connectedPair()
    let scannedSession = UUID()
    let actualSession = UUID()
    Task {
        try? await tvChannel.send(PairingMessage.needDraft(kinds: [.tmdbKey], sessionID: actualSession).encoded())
    }
    let info = QRHandshakeInfo(version: PairingProtocol.draftVersion, receiverPublicKey: receiver.publicKeyRaw,
                              serviceName: "svc", sessionID: scannedSession)
    await #expect(throws: PairingSessionError.sessionMismatch) {
        _ = try await SenderCoordinator.runDraft(info: info, channel: phoneChannel, handoffGate: .unrestricted) { _ in nil }
    }
}

@Test func draftReceiverIgnoresConnectionSendingUnacceptedKindThenSecondConnectionSucceeds() async throws {
    // Sicherheits-/Robustheitstest (Härtungsbeweis, analog zu `garbageConnectionIsSkippedAnd
    // SecondConnectionSucceeds`): eine Verbindung, die korrekt authentifiziert, aber ein Payload
    // MIT NICHT angeforderter `kind` sendet (hier `.m3u` statt der verlangten `.xtream`), darf die
    // Sitzung nicht gewinnen — sie wird wie Müll übersprungen, die echte Verbindung gewinnt danach.
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (badTV, badPhone) = FakePairingTransport.connectedPair()
    let (goodTV, goodPhone) = FakePairingTransport.connectedPair()

    async let received = ReceiverCoordinator.runDraft(
        acceptedKinds: [.xtream], receiver: receiver, sessionID: session,
        channels: FakePairingTransport.stream(of: [badTV, goodTV]),
        deadline: Date().addingTimeInterval(5)
    )

    Task {
        guard let receivedData = try? await badPhone.receive() else { return }
        guard let needMessage = try? PairingMessage.decoded(from: receivedData),
              case .needDraft(_, let needSessionID) = needMessage
        else { return }
        guard let ack = try? PairingCrypto.authenticateControl(
            kind: .ack, toReceiverPublicKey: receiver.publicKeyRaw, sessionID: needSessionID,
            version: PairingProtocol.draftVersion
        ) else { return }
        try? await badPhone.send(PairingMessage.ack(senderPublicKey: ack.senderPublicKey, tag: ack.tag).encoded())
        guard let wrongKindPayload = try? PairingDraftPayload(
            kind: .m3u, displayName: "x", secret: Data("y".utf8)
        ).encoded() else { return }
        guard let sealed = try? PairingCrypto.seal(
            wrongKindPayload, toReceiverPublicKey: receiver.publicKeyRaw, sessionID: needSessionID,
            version: PairingProtocol.draftVersion
        ) else { return }
        try? await badPhone.send(PairingMessage.sealed(
            senderPublicKey: sealed.senderPublicKey, sessionID: needSessionID, ciphertext: sealed.sealed
        ).encoded())
    }

    let info = QRHandshakeInfo(version: PairingProtocol.draftVersion, receiverPublicKey: receiver.publicKeyRaw,
                              serviceName: "svc", sessionID: session)
    let goodPayload = PairingDraftPayload(kind: .xtream, displayName: "", secret: Data("key123".utf8))
    let sent = try await SenderCoordinator.runDraft(info: info, channel: goodPhone, handoffGate: .unrestricted) { _ in goodPayload }

    guard case .succeeded(let receivedPayload) = try await received else {
        Issue.record("Erwartete .succeeded trotz vorheriger Verbindung mit falscher kind"); return
    }
    #expect(sent == .sent)
    #expect(receivedPayload == goodPayload)
}

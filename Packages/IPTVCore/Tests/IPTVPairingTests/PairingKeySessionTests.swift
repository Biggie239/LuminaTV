import Testing
import Foundation
@testable import IPTVPairing

// B-909 PR 4: Schlüssel-Sitzung (QR-Fassung 3, Art `.mdblistKey`). Die festen Nachrichtenbeispiele unten
// stehen als Zeichenketten da und werden nicht aus den Typen erzeugt — sie sind das, was ein Gerät der
// Vorgängerfassung bzw. der neuen Fassung tatsächlich über den Draht oder im QR liefert. Ändert sich die
// Darstellung, schlägt der Test an, bevor ein Gerät mit der anderen Fassung stumm scheitert.

/// Ein QR der Fassung 2 (Quellen-Sitzung), Schlüsselbytes 0xCD, Sitzung `11111111-2222-3333-4444-555555555555`.
// swiftlint:disable line_length
private let fixedQRVersion2 =
    "eyJ2IjoyLCJrIjoiemMzTnpjM056YzNOemMzTnpjM056YzNOemMzTnpjM056YzNOemMzTnpjMD0iLCJzIjoiTHVtaW5hVFYtQUJDRDEyMzQiLCJpZCI6IjExMTExMTExLTIyMjItMzMzMy00NDQ0LTU1NTU1NTU1NTU1NSJ9"
/// Derselbe QR in der Fassung 3 (Schlüssel-Sitzung).
private let fixedQRVersion3 =
    "eyJ2IjozLCJrIjoiemMzTnpjM056YzNOemMzTnpjM056YzNOemMzTnpjM056YzNOemMzTnpjMD0iLCJzIjoiTHVtaW5hVFYtQUJDRDEyMzQiLCJpZCI6IjExMTExMTExLTIyMjItMzMzMy00NDQ0LTU1NTU1NTU1NTU1NSJ9"
// swiftlint:enable line_length

private let fixedSession = UUID(uuidString: "11111111-2222-3333-4444-555555555555")

// MARK: - Fassung 3 im QR

@Test func versionThreeQRDecodesOnlyOnTheNewCounterpart() throws {
    let decoded = try QRHandshakeInfo.decoded(from: fixedQRVersion3, acceptedVersions: PairingProtocol.scannableVersions)
    #expect(decoded.version == PairingProtocol.keyVersion)
    #expect(decoded.serviceName == "LuminaTV-ABCD1234")
    #expect(decoded.sessionID == fixedSession)
    #expect(decoded.receiverPublicKey == Data(repeating: 0xCD, count: 32))
}

/// Ein iPhone der Vorgängerfassung nimmt die Fassungen 1 und 2 an — und scheitert an Fassung 3 mit
/// `.unsupportedVersion`, was die Scanner-Ansicht auf „LuminaTV auf beiden Geräten aktualisieren“ abbildet.
@Test func olderPhoneRejectsVersionThreeAsUnsupportedVersion() {
    #expect(throws: PairingDecodingError.unsupportedVersion(3)) {
        _ = try QRHandshakeInfo.decoded(from: fixedQRVersion3, acceptedVersions: [1, 2])
    }
    #expect(throws: PairingDecodingError.unsupportedVersion(3)) {
        _ = try QRHandshakeInfo.decoded(from: fixedQRVersion3) // allerälteste Gegenstelle: nur Fassung 1
    }
}

/// Eine Quellen-Sitzung bleibt in Fassung 2 und für beide Seiten lesbar.
@Test func sourceSessionsKeepVersionTwoOnBothCounterparts() throws {
    let old = try QRHandshakeInfo.decoded(from: fixedQRVersion2, acceptedVersions: [1, 2])
    let new = try QRHandshakeInfo.decoded(from: fixedQRVersion2, acceptedVersions: PairingProtocol.scannableVersions)
    #expect(old == new)
    #expect(new.version == PairingProtocol.draftVersion)
}

@Test func versionsAreStable() {
    #expect(PairingProtocol.version == 1)
    #expect(PairingProtocol.draftVersion == 2)
    #expect(PairingProtocol.keyVersion == 3)
}

// MARK: - Art `.mdblistKey` auf dem Draht

/// Die Anfrage der Schlüssel-Sitzung, wie sie über den Draht geht.
private let fixedNeedDraftKey =
    #"{"tag":"needDraft","kinds":["mdblistKey"],"sessionID":"11111111-2222-3333-4444-555555555555"}"#

@Test func needDraftWithKeyKindDecodesFromFixedJSON() throws {
    let decoded = try PairingMessage.decoded(from: Data(fixedNeedDraftKey.utf8))
    #expect(decoded == .needDraft(kinds: [.mdblistKey], sessionID: try #require(fixedSession)))
}

/// Der Beleg für die eigene QR-Fassung: Ein Gerät der Vorgängerfassung kennt die Art nicht und scheitert
/// schon beim Dekodieren — nachgebildet mit dem alten Satz an Arten.
@Test func legacyKindSetCannotDecodeKeyKind() {
    enum LegacyKind: String, Codable { case m3u, xtream, tmdbKey }
    struct LegacyNeed: Decodable { let kinds: Set<LegacyKind> }
    #expect(throws: DecodingError.self) {
        _ = try JSONDecoder().decode(LegacyNeed.self, from: Data(fixedNeedDraftKey.utf8))
    }
    // Die bisherigen Anfragen bleiben dagegen lesbar.
    #expect(throws: Never.self) {
        _ = try JSONDecoder().decode(
            LegacyNeed.self, from: Data(#"{"kinds":["m3u","xtream"],"sessionID":"x"}"#.utf8)
        )
    }
}

@Test func oldRequestsStillDecodeOnTheNewVersion() throws {
    let old = #"{"tag":"needDraft","kinds":["m3u","xtream"],"sessionID":"11111111-2222-3333-4444-555555555555"}"#
    let tmdb = #"{"tag":"needDraft","kinds":["tmdbKey"],"sessionID":"11111111-2222-3333-4444-555555555555"}"#
    #expect(try PairingMessage.decoded(from: Data(old.utf8))
        == .needDraft(kinds: [.m3u, .xtream], sessionID: try #require(fixedSession)))
    #expect(try PairingMessage.decoded(from: Data(tmdb.utf8))
        == .needDraft(kinds: [.tmdbKey], sessionID: try #require(fixedSession)))
}

@Test func keyPayloadRoundTripsAndTMDBKeyStaysUnsupported() throws {
    let payload = PairingDraftPayload(kind: .mdblistKey, displayName: "", secret: Data("erfundenerschluessel123".utf8))
    #expect(try PairingDraftPayload.decoded(from: payload.encoded()) == payload)
    #expect(PairingDraftKind.supported == [.m3u, .xtream, .mdblistKey])
    #expect(!PairingDraftKind.supported.contains(.tmdbKey))
}

@Test func kindsAreCutToTheSessionVersion() {
    #expect(PairingDraftKind.supported(forVersion: PairingProtocol.draftVersion) == [.m3u, .xtream])
    #expect(PairingDraftKind.supported(forVersion: PairingProtocol.keyVersion) == [.mdblistKey])
    #expect(PairingDraftKind.supported(forVersion: PairingProtocol.version).isEmpty)
}

// MARK: - Sitzung Ende zu Ende

@Test func endToEndKeySessionTransfersTheKey() async throws {
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (tvChannel, phoneChannel) = FakePairingTransport.connectedPair()

    async let received = ReceiverCoordinator.runDraft(
        acceptedKinds: [.mdblistKey], receiver: receiver, sessionID: session,
        channels: FakePairingTransport.stream(of: [tvChannel]),
        deadline: Date().addingTimeInterval(5), version: PairingProtocol.keyVersion
    )
    let info = QRHandshakeInfo(
        version: PairingProtocol.keyVersion, receiverPublicKey: receiver.publicKeyRaw, serviceName: "svc",
        sessionID: session
    )
    let payload = PairingDraftPayload(kind: .mdblistKey, displayName: "", secret: Data("erfundenerschluessel123".utf8))
    let sent = try await SenderCoordinator.runDraft(info: info, channel: phoneChannel, handoffGate: .unrestricted) { kinds in
        #expect(kinds == [.mdblistKey])
        return payload
    }
    guard case .succeeded(let receivedPayload) = try await received else {
        Issue.record("Erwartete .succeeded"); return
    }
    #expect(sent == .sent)
    #expect(receivedPayload == payload)
}

/// Eine Quellen-Sitzung nimmt den Schlüssel nicht an, und die Schlüssel-Sitzung keine Quelle.
@Test func receiverCutsAcceptedKindsToItsSessionVersion() async throws {
    let receiver = PairingCrypto.makeKeyPair()
    let (sourceTV, _) = FakePairingTransport.connectedPair()
    let sourceSession = try await ReceiverCoordinator.runDraft(
        acceptedKinds: [.mdblistKey], receiver: receiver, sessionID: UUID(),
        channels: FakePairingTransport.stream(of: [sourceTV]), deadline: Date().addingTimeInterval(30)
    )
    #expect(sourceSession == .declined)

    let (keyTV, _) = FakePairingTransport.connectedPair()
    let keySession = try await ReceiverCoordinator.runDraft(
        acceptedKinds: [.m3u, .xtream], receiver: receiver, sessionID: UUID(),
        channels: FakePairingTransport.stream(of: [keyTV]), deadline: Date().addingTimeInterval(30),
        version: PairingProtocol.keyVersion
    )
    #expect(keySession == .declined)
}

@Test func senderOffersOnlyTheKeyKindInAKeySession() async throws {
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (tvChannel, phoneChannel) = FakePairingTransport.connectedPair()
    Task {
        try? await tvChannel.send(PairingMessage.needDraft(kinds: [.m3u, .mdblistKey], sessionID: session).encoded())
    }
    let info = QRHandshakeInfo(
        version: PairingProtocol.keyVersion, receiverPublicKey: receiver.publicKeyRaw, serviceName: "svc",
        sessionID: session
    )
    let offered = KindsBox()
    _ = try await SenderCoordinator.runDraft(info: info, channel: phoneChannel, handoffGate: .unrestricted) { kinds in
        await offered.set(kinds)
        return nil
    }
    #expect(await offered.value == [.mdblistKey])
}

/// Fordert eine Quellen-Sitzung (Fassung 2) den Schlüssel an, lehnt der Sender ab, ohne den Nutzer zu fragen.
@Test func senderDeclinesKeyKindInASourceSession() async throws {
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (tvChannel, phoneChannel) = FakePairingTransport.connectedPair()
    Task {
        try? await tvChannel.send(PairingMessage.needDraft(kinds: [.mdblistKey], sessionID: session).encoded())
    }
    let info = QRHandshakeInfo(
        version: PairingProtocol.draftVersion, receiverPublicKey: receiver.publicKeyRaw, serviceName: "svc",
        sessionID: session
    )
    let outcome = try await SenderCoordinator.runDraft(info: info, channel: phoneChannel, handoffGate: .unrestricted) { _ in
        Issue.record("Der Nutzer darf nicht gefragt werden.")
        return nil
    }
    #expect(outcome == .unsupportedRequest)
}

/// Verschlüsselung und Sitzungsbindung: Eine Nutzlast der Fassung 3 lässt sich nicht unter Fassung 2 öffnen.
@Test func keySessionPayloadDoesNotOpenUnderTheSourceVersion() throws {
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let sealed = try PairingCrypto.seal(
        Data("x".utf8), toReceiverPublicKey: receiver.publicKeyRaw, sessionID: session,
        version: PairingProtocol.keyVersion
    )
    #expect(throws: PairingCryptoError.openFailed) {
        _ = try PairingCrypto.open(
            sealed: sealed.sealed, senderPublicKey: sealed.senderPublicKey, receiver: receiver, sessionID: session,
            version: PairingProtocol.draftVersion
        )
    }
    let opened = try PairingCrypto.open(
        sealed: sealed.sealed, senderPublicKey: sealed.senderPublicKey, receiver: receiver, sessionID: session,
        version: PairingProtocol.keyVersion
    )
    #expect(opened == Data("x".utf8))
}

private actor KindsBox {
    private(set) var value: Set<PairingDraftKind> = []
    func set(_ kinds: Set<PairingDraftKind>) { value = kinds }
}

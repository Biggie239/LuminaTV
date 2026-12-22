import Foundation
import Testing
@testable import IPTVPairing

/// B-953: Die Freigabe gilt an der **Übergabe** des versiegelten Frames, nicht nur bei der Bestätigung.
/// Sperrt die App zwischen Bestätigung und Versand (Jugendschutz im Hintergrund), geht nichts hinaus; die Gegenseite
/// erhält eine Ablehnung statt eines Datenframes. Die Sperre wird hier **in** der Bestätigung gesetzt, also genau nach
/// der Freigabe und vor dem Versand.

/// Torzustand für die Tests: offen, bis `lock()` gerufen wird. Lebt wie das Jugendschutz-Modell auf dem Hauptakteur.
@MainActor
private final class TestGate {
    private(set) var isOpen = true
    func lock() { isOpen = false }
    var handoff: PairingHandoffGate { PairingHandoffGate { self.isOpen } }
}

private func classicInfo(_ receiver: PairingKeyPair, _ session: UUID) -> QRHandshakeInfo {
    QRHandshakeInfo(version: PairingProtocol.version, receiverPublicKey: receiver.publicKeyRaw,
                    serviceName: "svc", sessionID: session)
}

@Test func classicSessionSendsNothingWhenTheGateLocksAfterConfirmation() async throws {
    let source = UUID()
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (tvChannel, phoneChannel) = FakePairingTransport.connectedPair()
    let gate = await TestGate()

    async let received = ReceiverCoordinator.run(
        neededSourceIDs: [source], receiver: receiver, sessionID: session,
        channels: FakePairingTransport.stream(of: [tvChannel]),
        deadline: Date().addingTimeInterval(30)
    )
    let sent = try await SenderCoordinator.run(
        info: classicInfo(receiver, session), availableSecrets: [source: Data("A".utf8)], channel: phoneChannel,
        handoffGate: await gate.handoff,
        confirm: { _ in
            await gate.lock()
            return true
        }
    )
    #expect(sent == .declined)
    #expect(try await received == .declined, "Die Gegenseite bekommt eine Ablehnung, kein Datenframe.")
}

@Test func classicSessionSendsWhileTheGateStaysOpen() async throws {
    let source = UUID()
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (tvChannel, phoneChannel) = FakePairingTransport.connectedPair()
    let gate = await TestGate()

    async let received = ReceiverCoordinator.run(
        neededSourceIDs: [source], receiver: receiver, sessionID: session,
        channels: FakePairingTransport.stream(of: [tvChannel]),
        deadline: Date().addingTimeInterval(30)
    )
    let sent = try await SenderCoordinator.run(
        info: classicInfo(receiver, session), availableSecrets: [source: Data("A".utf8)], channel: phoneChannel,
        handoffGate: await gate.handoff,
        confirm: { _ in true }
    )
    #expect(sent == .sent([source]))
    guard case .succeeded(let payload) = try await received else {
        Issue.record("Erwartete .succeeded"); return
    }
    #expect(payload.secretsBySourceID == [source: Data("A".utf8)])
}

@Test func draftSessionSendsNothingWhenTheGateLocksAfterConfirmation() async throws {
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let (tvChannel, phoneChannel) = FakePairingTransport.connectedPair()
    let gate = await TestGate()

    async let received = ReceiverCoordinator.runDraft(
        acceptedKinds: [.m3u], receiver: receiver, sessionID: session,
        channels: FakePairingTransport.stream(of: [tvChannel]),
        deadline: Date().addingTimeInterval(5)
    )
    let info = QRHandshakeInfo(version: PairingProtocol.draftVersion, receiverPublicKey: receiver.publicKeyRaw,
                               serviceName: "svc", sessionID: session)
    let payload = PairingDraftPayload(kind: .m3u, displayName: "Demo", secret: Data("http://x/y.m3u8".utf8))
    let sent = try await SenderCoordinator.runDraft(
        info: info, channel: phoneChannel,
        handoffGate: await gate.handoff,
        confirm: { _ in
            await gate.lock()
            return payload
        }
    )
    #expect(sent == .declined)
    #expect(try await received == .declined, "Die Gegenseite bekommt eine Ablehnung, kein Datenframe.")
}

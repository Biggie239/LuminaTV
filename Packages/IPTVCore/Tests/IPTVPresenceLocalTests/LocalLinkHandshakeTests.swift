import CryptoKit
import Foundation
import Testing
import IPTVPresence
@testable import IPTVPresenceLocal

// Handschlag und Rahmen des Links (B-860 PR 3b, Entwurf Abschnitte 4 und 7). Fake-Transport, virtuelle Uhr, ein
// rohes Gegenüber mit eigener AAD-Bauanleitung; keine Schlafpausen als Synchronisation.
//
// Namensliste (L1 bis L13 folgen dem Entwurf; L8 bis L13 stehen in `LocalLinkConnectionTests`, die übrigen
// Abbruchgründe in `LocalLinkLimitsTests`):
//   L1  aHandshakeExchangesHellosAndRequiresAPresenceAsFirstSealedFrame
//   L2  aFrameSealedUnderAnotherConnectionsNoncesIsRejected
//   L3  anEchoedOwnFrameIsRejectedByDirectionAndSender
//   L4  aReplayedOrOutOfOrderSequenceClosesTheConnection
//       aSequenceGapClosesTheConnection
//   L5  aForeignKeyIDTriggersAtMostOneRefetchPerMinuteAndClosesSilently
//       aServiceThatStaysForeignIsRememberedForTheSessionAndNeverRetried
//       aStaleConnectionAfterOurOwnKeyChangeClosesWithoutAMismatchReport
//   L6  anUnsupportedHelloVersionClosesWithoutReply
//   L7  aFrameAboveTheCapIsRejectedBeforeAllocation
@Suite(.serialized) struct LocalLinkHandshakeTests {

    // MARK: L1

    @Test func aHandshakeExchangesHellosAndRequiresAPresenceAsFirstSealedFrame() async throws {
        // Zwei ehrliche Links im selben Netz finden und lesen einander.
        let network = FakeLocalNetwork()
        let clock = LinkTestClock()
        let alpha = LinkHarness.make(network: network, clock: clock, randomSeed: 1)
        let beta = LinkHarness.make(network: network, clock: clock, randomSeed: 90)
        _ = await alpha.start()
        _ = await beta.start()
        await eventually {
            alpha.recorder.ingested.contains { $0.payload.deviceID == beta.deviceID }
                && beta.recorder.ingested.contains { $0.payload.deviceID == alpha.deviceID }
        }
        await eventually { await alpha.link.reachableDevices() == [beta.deviceID] }
        await eventually { await beta.link.reachableDevices() == [alpha.deviceID] }
        // Der Verfall zählt ab unserem Empfang.
        #expect(alpha.recorder.ingested.allSatisfy { $0.receivedAt == clock.now })
        await alpha.link.stop()
        await beta.link.stop()

        // Die erste versiegelte Nachricht muss `presence` sein — ein `yieldRequest` zuerst schließt.
        let harness = LinkHarness.make()
        let name = await harness.start()
        let violator = try await harness.rawInitiator(service: name)
        try await violator.sendHello()
        try await violator.readHello()
        try await violator.send(.yieldRequest(account: "acct", reason: .playback))
        await eventually { violator.isClosed }
        #expect(harness.recorder.yieldRequests.isEmpty)
        #expect(harness.recorder.ingested.isEmpty)
        #expect(await harness.link.reachableDevices().isEmpty)

        // Gegenprobe: mit `presence` zuerst wird dasselbe Gegenüber angenommen.
        let honest = try await harness.rawInitiator(service: name)
        let linkPresence = try await honest.handshake()
        #expect(linkPresence.deviceID == harness.deviceID)
        await eventually { harness.recorder.ingested.count == 1 }
        #expect(await harness.link.reachableDevices() == [honest.deviceID])
        await harness.link.stop()
    }

    // MARK: L2

    @Test func aFrameSealedUnderAnotherConnectionsNoncesIsRejected() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let name = await harness.start()
            let peerID = PresenceDeviceID()

            // Verbindung 1 ist gültig; ihren Rahmen merken wir uns.
            let first = try await harness.rawInitiator(deviceID: peerID, service: name)
            try await first.sendHello()
            try await first.readHello()
            let captured = try await first.send(.presence(first.payload(revision: 1)))
            await eventually { harness.recorder.ingested.count == 1 }

            // Verbindung 2 hat andere Zufallswerte; derselbe Rahmen wortgleich eingespielt wird abgewiesen.
            let second = try await harness.rawInitiator(deviceID: peerID, service: name)
            try await second.sendHello()
            try await second.readHello()
            try await second.send(captured)
            await eventually { second.isClosed }
            #expect(harness.recorder.ingested.count == 1)

            // Gegenprobe: ein für Verbindung 3 gebauter Rahmen wird angenommen.
            let third = try await harness.rawInitiator(deviceID: peerID, service: name)
            try await third.handshake(revision: 2)
            await eventually { harness.recorder.ingested.count == 2 }
            await harness.link.stop()

        }
    }

    // MARK: L3

    @Test func anEchoedOwnFrameIsRejectedByDirectionAndSender() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let name = await harness.start()
            let raw = try await harness.rawInitiator(service: name)
            try await raw.handshake()
            try await harness.awaitAuthenticated(raw)

            // Der Link schickt als zweiten Rahmen (seq 2) eine Anfrage; das Gegenüber spielt sie wortgleich zurück.
            // `seq` stimmt dann (der Link erwartet 2), `deviceID` spielt bei dieser Art keine Rolle — nur Richtung
            // und Absender in der AAD können den Rahmen noch entlarven.
            let peerID = raw.deviceID
            let outcome = Task { await harness.link.requestYield(to: peerID, account: "acct") }
            let echoed = try await raw.readFrame()
            #expect(echoed.kind == .yieldRequest)
            #expect(echoed.seq == 2)
            guard case .yieldRequest = try raw.open(echoed) else {
                Issue.record("Der Link schickte keine yieldRequest")
                return
            }
            try await raw.send(echoed)
            await eventually { raw.isClosed }
            #expect(harness.recorder.yieldRequests.isEmpty)
            try await harness.clock.advance(by: 4)
            #expect(await outcome.value == .unreachable)
            await harness.link.stop()

        }
    }

    // MARK: L4

    @Test func aReplayedOrOutOfOrderSequenceClosesTheConnection() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let name = await harness.start()

            // Wiederholung: seq 2 zweimal.
            let replayer = try await harness.rawInitiator(service: name)
            try await replayer.handshake()
            try await replayer.send(.presence(replayer.payload(revision: 2)))
            await eventually { harness.recorder.ingested.count == 2 }
            try await replayer.send(replayer.makeFrame(.presence(replayer.payload(revision: 3)), seq: 2))
            await eventually { replayer.isClosed }
            #expect(harness.recorder.ingested.count == 2)

            // Umordnung: Auf seq 2 folgt seq 1.
            let reorderer = try await harness.rawInitiator(service: name)
            try await reorderer.handshake()
            try await reorderer.send(.presence(reorderer.payload(revision: 2)), seq: 2)
            await eventually { harness.recorder.ingested.count == 4 }
            try await reorderer.send(.presence(reorderer.payload(revision: 3)), seq: 1)
            await eventually { reorderer.isClosed }
            #expect(harness.recorder.ingested.count == 4)

            // Start bei 0 ist keine gültige Nummer (die Zählung beginnt bei 1).
            let zero = try await harness.rawInitiator(service: name)
            try await zero.sendHello()
            try await zero.readHello()
            try await zero.send(.presence(zero.payload()), seq: 0)
            await eventually { zero.isClosed }
            #expect(harness.recorder.ingested.count == 4)
            await harness.link.stop()

        }
    }

    // MARK: L5

    @Test func aForeignKeyIDTriggersAtMostOneRefetchPerMinuteAndClosesSilently() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let name = await harness.start()
            let foreign = RawPeer.key(0x09)
            let foreignID = PresenceKeyID.make(for: foreign)

            // Erste fremde Verbindung: ein Nachholen, stilles Schließen.
            let first = try await harness.rawInitiator(service: name)
            try await first.sendHello()
            try await first.readHello()
            _ = try await first.readFrame()
            try await first.send(.presence(first.payload()), key: foreign)
            await eventually { first.isClosed }
            #expect(harness.recorder.mismatches == [foreignID])
            // Still: Nach dem Schließen kommt nichts mehr (keine Fehlerantwort).
            #expect(await first.drainRemaining().isEmpty)

            // Weitere innerhalb der Minute: kein weiterer Anruf beim Center.
            for _ in 0..<3 {
                let more = try await harness.rawInitiator(service: name)
                try await more.sendHello()
                try await more.readHello()
                try await more.send(.presence(more.payload()), key: foreign)
                await eventually { more.isClosed }
            }
            #expect(harness.recorder.mismatches.count == 1)
            try await harness.clock.advance(by: 59)
            let late = try await harness.rawInitiator(service: name)
            try await late.sendHello()
            try await late.readHello()
            try await late.send(.presence(late.payload()), key: foreign)
            await eventually { late.isClosed }
            #expect(harness.recorder.mismatches.count == 1)

            // Nach der Minute wieder einer.
            try await harness.clock.advance(by: 1)
            let again = try await harness.rawInitiator(service: name)
            try await again.sendHello()
            try await again.readHello()
            try await again.send(.presence(again.payload()), key: foreign)
            await eventually { again.isClosed }
            #expect(harness.recorder.mismatches.count == 2)
            #expect(harness.recorder.ingested.isEmpty)
            await harness.link.stop()

        }
    }

    @Test func aServiceThatStaysForeignIsRememberedForTheSessionAndNeverRetried() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            _ = await harness.start()
            let foreign = RawPeer.key(0x09)
            // Bleibt die keyID nach dem Nachholen fremd, wird der Dienst (hier: als Initiator verbunden) für die
            // Sitzung gemerkt und nie wieder angesprochen. Kein Log, keine Antwort.
            let rawTransport = harness.network.transport()
            let incoming = rawTransport.advertise(serviceName: "fremder-dienst")
            var iterator = incoming.makeAsyncIterator()
            guard let channel = await iterator.next() else {
                Issue.record("Der Link hat den entdeckten Dienst nicht angesprochen")
                return
            }
            let listener = RawPeer(channel: try #require(channel as? FakeChannel), role: .listener)
            try await listener.sendHello()
            try await listener.readHello()
            try await listener.send(.presence(listener.payload()), key: foreign)
            await eventually { listener.isClosed }
            await eventually { await harness.link.diagnostics().foreignServices == 1 }
            #expect(harness.recorder.mismatches.count == 1)
            try await harness.clock.advance(by: 120)
            #expect(harness.transport.attempts(to: "fremder-dienst") == 1)
            await harness.link.stop()

        }
    }

    @Test func aSequenceGapClosesTheConnection() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let name = await harness.start()
            let raw = try await harness.rawInitiator(service: name)
            try await raw.handshake()
            await eventually { harness.recorder.ingested.count == 1 }
            // Auf seq 1 muss seq 2 folgen; seq 3 hieße, dass ein Rahmen unterschlagen wurde.
            try await raw.send(.presence(raw.payload(revision: 2)), seq: 3)
            await eventually { raw.isClosed }
            #expect(harness.recorder.ingested.count == 1)
            await harness.link.stop()

        }
    }

    @Test func aStaleConnectionAfterOurOwnKeyChangeClosesWithoutAMismatchReport() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let name = await harness.start()
            let raw = try await harness.rawInitiator(service: name)
            try await raw.sendHello()
            try await raw.readHello()
            _ = try await raw.readFrame()
            // Unser Schlüssel wechselt, der Gegenüber kennt schon den neuen: Die Verbindung ist bloß veraltet.
            harness.recorder.setKey(byte: 0x02)
            try await raw.send(.presence(raw.payload()), key: RawPeer.key(0x02))
            await eventually { raw.isClosed }
            #expect(harness.recorder.mismatches.isEmpty)
            #expect(await harness.link.diagnostics().foreignServices == 0)
            await harness.link.stop()

        }
    }

    // MARK: L6

    @Test func anUnsupportedHelloVersionClosesWithoutReply() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let name = await harness.start()
            // Zu neu und zu alt: Weder Verhandlung noch Antwort.
            for version in [PresenceProtocol.currentVersion + 1, PresenceProtocol.minimumVersion - 1, 0, 99] {
                let raw = try await harness.rawInitiator(service: name)
                // Das eigene Hello des Links kommt immer sofort; danach darf nichts mehr folgen.
                try await raw.readHello()
                try await raw.sendHello(version: version)
                await eventually { raw.isClosed }
                #expect(await raw.drainRemaining().isEmpty)
            }
            #expect(harness.recorder.ingested.isEmpty)
            #expect(await harness.link.reachableDevices().isEmpty)
            await harness.link.stop()

        }
    }

    // MARK: L7

    @Test func aFrameAboveTheCapIsRejectedBeforeAllocation() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let name = await harness.start()

            // Nur der Kopf mit einer Länge über 64 KiB — es folgt kein einziges Rumpf-Byte. Der Link muss schon am
            // Kopf schließen, statt auf einen Rumpf zu warten.
            let oversized = try await harness.rawInitiator(service: name)
            try await oversized.handshake()
            try await oversized.sendRaw(header(length: UInt32(PresenceFraming.maxFrameLength) + 1))
            await eventually { oversized.isClosed }

            let huge = try await harness.rawInitiator(service: name)
            try await huge.handshake()
            try await huge.sendRaw(header(length: UInt32.max))
            await eventually { huge.isClosed }

            // Länge 0 ist kein Rahmen.
            let empty = try await harness.rawInitiator(service: name)
            try await empty.handshake()
            try await empty.sendRaw(header(length: 0))
            await eventually { empty.isClosed }

            // Auch das Hello hat einen Deckel (1 KiB).
            let hello = try await harness.rawInitiator(service: name)
            try await hello.sendRaw(header(length: UInt32(LocalLinkLimits.maxHelloLength) + 1))
            await eventually { hello.isClosed }
            await harness.link.stop()

        }
    }
}

// MARK: - Hilfen

/// Vier Byte Längenpräfix (Big Endian), ohne Rumpf.
func header(length: UInt32) -> Data {
    withUnsafeBytes(of: length.bigEndian) { Data($0) }
}

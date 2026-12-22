import CryptoKit
import Foundation
import Testing
import IPTVPresence
@testable import IPTVPresenceLocal

// Deckel, Selbsterkennung, Schlüsselwechsel, Fristen und Yield des Links (B-860 PR 3b, Entwurf Abschnitt 4 und 7).
// L1 bis L7 stehen in `LocalLinkHandshakeTests`, die übrigen Abbruchgründe in `LocalLinkLimitsTests`.
//
// Namensliste:
//   L8  connectionCapsHoldUnderAFloodOfUnauthenticatedPeers
//       aThirdAuthenticatedConnectionFromTheSamePeerEvictsTheOldest
//   L9  theOwnServiceIsRecognisedAndDropped
//   L10 aKeyChangeClosesAllConnectionsAndReconnects
//   L11 missingFirstPresenceWithinThreeSecondsClosesTheConnection
//       aMissingHelloWithinThreeSecondsClosesTheConnection
//   L12 aYieldTimeoutClosesTheConnectionSoALateReplyCannotMatchANewRequest
//       aYieldReplyInTimeResolvesTheRequestAndAnUnsolicitedReplyCloses
//       anIncomingYieldRequestIsAnsweredFromThePort
//   L13 aForeignDeviceIDInThePresenceDoesNotMatchTheHelloAndCloses
@Suite(.serialized) struct LocalLinkConnectionTests {

    // MARK: L8

    @Test func connectionCapsHoldUnderAFloodOfUnauthenticatedPeers() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let name = await harness.start()

            // Zwölf Verbindungen ohne ein Wort: höchstens vier unauthentifizierte bleiben offen.
            var connected: [RawPeer] = []
            for _ in 0..<12 { connected.append(try await harness.rawInitiator(service: name)) }
            let flood = connected
            await eventually { flood.filter(\.isClosed).count == 8 }
            let open = flood.filter { !$0.isClosed }
            #expect(open.count == LocalLinkLimits.maxUnauthenticated)
            #expect(await harness.link.diagnostics().unauthenticated == LocalLinkLimits.maxUnauthenticated)

            // Die vier authentifizieren sich (verschiedene Geräte); damit werden Plätze für vier weitere frei.
            for peer in open { try await peer.handshake() }
            await eventually { await harness.link.diagnostics().authenticated == 4 }
            var more: [RawPeer] = []
            for _ in 0..<4 { more.append(try await harness.rawInitiator(service: name)) }
            for peer in more { try await peer.handshake() }
            await eventually { await harness.link.diagnostics().authenticated == LocalLinkLimits.maxConnections }

            // Die neunte Verbindung wird sofort geschlossen.
            let ninth = try await harness.rawInitiator(service: name)
            await eventually { ninth.isClosed }
            let diagnostics = await harness.link.diagnostics()
            #expect(diagnostics.connections == LocalLinkLimits.maxConnections)
            #expect(diagnostics.unauthenticated == 0)
            await harness.link.stop()

        }
    }

    @Test func aThirdAuthenticatedConnectionFromTheSamePeerEvictsTheOldest() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let name = await harness.start()
            let peerID = PresenceDeviceID()
            let first = try await harness.rawInitiator(deviceID: peerID, service: name)
            try await first.handshake()
            let second = try await harness.rawInitiator(deviceID: peerID, service: name)
            try await second.handshake()
            await eventually { await harness.link.diagnostics().authenticated == LocalLinkLimits.maxPerPeer }

            // Die dritte, schlüsselgeprüfte Verbindung gewinnt; die älteste (womöglich halboffen) muss weichen.
            let third = try await harness.rawInitiator(deviceID: peerID, service: name)
            try await third.handshake()
            await eventually { first.isClosed }
            #expect(!second.isClosed && !third.isClosed)
            await eventually { await harness.link.diagnostics().authenticated == LocalLinkLimits.maxPerPeer }
            #expect(harness.recorder.ingested.count == 3)
            await harness.link.stop()

        }
    }

    // MARK: L9

    @Test func theOwnServiceIsRecognisedAndDropped() async throws {
        // Bonjour meldet den eigenen Dienst auch dem eigenen Browser.
        try await withLinkHarness(LinkHarness.make(discoversOwnService: true)) { harness in
            let name = await harness.start()
            await eventually { await harness.link.diagnostics().ownServices == 1 }
            await eventually { await harness.link.diagnostics().connections == 0 }
            // Nie wieder: auch nach Minuten kein zweiter Versuch.
            try await harness.clock.advance(by: 100)
            #expect(harness.transport.attempts(to: name) == 1)
            #expect(harness.recorder.ingested.isEmpty)
            #expect(await harness.link.reachableDevices().isEmpty)
            await harness.link.stop()

        }
    }

    // MARK: L10

    @Test func aKeyChangeClosesAllConnectionsAndReconnects() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let name = await harness.start()
            let rawTransport = harness.network.transport()
            let incoming = rawTransport.advertise(serviceName: "gegenstelle")
            var iterator = incoming.makeAsyncIterator()

            // Eine ausgehende Verbindung (Link als Initiator) und eine eingehende.
            guard let channel = await iterator.next() else {
                Issue.record("Der Link hat den entdeckten Dienst nicht angesprochen")
                return
            }
            let outgoing = RawPeer(channel: try #require(channel as? FakeChannel), role: .listener)
            try await outgoing.handshake()
            let inbound = try await harness.rawInitiator(service: name)
            try await inbound.handshake()
            await eventually { await harness.link.diagnostics().authenticated == 2 }

            // Der Schlüssel wechselt: alles zu, ohne Wartezeit neu verbinden.
            harness.recorder.setKey(byte: 0x02)
            await harness.link.keyDidChange()
            await eventually { outgoing.isClosed && inbound.isClosed }
            await eventually { harness.transport.attempts(to: "gegenstelle") == 2 }
            guard harness.transport.attempts(to: "gegenstelle") == 2, let again = await iterator.next() else { return }
            let reconnected = RawPeer(channel: try #require(again as? FakeChannel), role: .listener)
            // Der alte Schlüssel gilt nicht mehr; mit dem neuen steht die Verbindung.
            try await reconnected.handshake(key: RawPeer.key(0x02))
            await eventually { await harness.link.diagnostics().authenticated == 1 }
            #expect(await harness.link.reachableDevices() == [reconnected.deviceID])
            await harness.link.stop()

        }
    }

    // MARK: L11

    @Test func missingFirstPresenceWithinThreeSecondsClosesTheConnection() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let name = await harness.start()
            let raw = try await harness.rawInitiator(service: name)
            try await raw.sendHello()
            try await raw.readHello()
            // Die Frist läuft, sobald das Hello der Gegenseite da ist; der Link hat seine Präsenz gesendet.
            _ = try await raw.readMessage()
            try await harness.clock.advance(by: 2)
            #expect(!raw.isClosed)
            try await harness.clock.advance(by: 1)
            await eventually { raw.isClosed }
            #expect(harness.recorder.ingested.isEmpty)
            await harness.link.stop()

        }
    }

    @Test func aMissingHelloWithinThreeSecondsClosesTheConnection() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let name = await harness.start()
            let raw = try await harness.rawInitiator(service: name)
            // Erneuerungstick und Hello-Frist sind die beiden wartenden Schläfer.
            await eventually { harness.clock.pendingSleepers == 2 }
            try await harness.clock.advance(by: 2)
            #expect(!raw.isClosed)
            try await harness.clock.advance(by: 1)
            await eventually { raw.isClosed }
            await harness.link.stop()

        }
    }

    // MARK: L12

    @Test func aYieldTimeoutClosesTheConnectionSoALateReplyCannotMatchANewRequest() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let name = await harness.start()
            let raw = try await harness.rawInitiator(service: name)
            try await raw.handshake()
            try await harness.awaitAuthenticated(raw)

            let peerID = raw.deviceID
            let outcome = Task { await harness.link.requestYield(to: peerID, account: "acct-1") }
            guard case .yieldRequest(let account, _) = try await raw.readMessage() else {
                Issue.record("Der Link schickte keine yieldRequest")
                return
            }
            #expect(account == "acct-1")
            #expect(await harness.link.diagnostics().pendingYields == 1)
            // Eine offene Anfrage je Verbindung: Es gibt keine freie zweite.
            #expect(await harness.link.requestYield(to: raw.deviceID, account: "acct-2") == .unreachable)

            try await harness.clock.advance(by: 2)
            #expect(!raw.isClosed)
            #expect(await harness.link.diagnostics().pendingYields == 1)
            try await harness.clock.advance(by: 1)
            #expect(await outcome.value == .unreachable)
            await eventually { raw.isClosed }

            // Die späte Antwort kommt nirgends an, und eine neue Anfrage findet keine Verbindung vor.
            #expect((try? await raw.send(.yieldReply(.granted))) == nil)
            #expect(await harness.link.diagnostics().pendingYields == 0)
            #expect(await harness.link.requestYield(to: raw.deviceID, account: "acct-3") == .unreachable)
            await harness.link.stop()

        }
    }

    @Test func aYieldReplyInTimeResolvesTheRequestAndAnUnsolicitedReplyCloses() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let name = await harness.start()
            let raw = try await harness.rawInitiator(service: name)
            try await raw.handshake()
            try await harness.awaitAuthenticated(raw)

            let peerID = raw.deviceID
            let replies: [(PresenceYieldResult, LocalYieldOutcome)] = [
                (.granted, .granted), (.refused, .refused), (.notApplicable, .notApplicable)
            ]
            for (reply, expected) in replies {
                let outcome = Task { await harness.link.requestYield(to: peerID, account: "acct") }
                _ = try await raw.readMessage()
                try await raw.send(.yieldReply(reply))
                #expect(await outcome.value == expected)
                #expect(await harness.link.diagnostics().pendingYields == 0)
            }
            #expect(!raw.isClosed)

            // Eine Antwort ohne offene Anfrage ist ein Verstoß.
            try await raw.send(.yieldReply(.granted))
            await eventually { raw.isClosed }
            await harness.link.stop()

        }
    }

    @Test func anIncomingYieldRequestIsAnsweredFromThePort() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            harness.recorder.setYieldAnswer(.refused)
            let name = await harness.start()
            let raw = try await harness.rawInitiator(service: name)
            try await raw.handshake()
            try await raw.send(.yieldRequest(account: "acct-9", reason: .playback))
            guard case .yieldReply(let result) = try await raw.readMessage() else {
                Issue.record("Keine Antwort auf die yieldRequest")
                return
            }
            #expect(result == .refused)
            #expect(harness.recorder.yieldRequests.map(\.account) == ["acct-9"])
            #expect(harness.recorder.yieldRequests.first?.from == raw.deviceID)
            await harness.link.stop()

        }
    }

    // MARK: L13

    @Test func aForeignDeviceIDInThePresenceDoesNotMatchTheHelloAndCloses() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let name = await harness.start()
            let raw = try await harness.rawInitiator(service: name)
            try await raw.sendHello()
            try await raw.readHello()
            // Im Hello steht das Gerät des Gegenübers, in der Präsenz ein anderes.
            try await raw.send(.presence(raw.payload(deviceID: PresenceDeviceID())))
            await eventually { raw.isClosed }
            #expect(harness.recorder.ingested.isEmpty)
            #expect(await harness.link.reachableDevices().isEmpty)

            // Dasselbe später in der Verbindung: Auch eine spätere Präsenz muss zum Hello passen.
            let late = try await harness.rawInitiator(service: name)
            try await late.handshake()
            try await late.send(.presence(late.payload(revision: 2, deviceID: PresenceDeviceID())))
            await eventually { late.isClosed }
            #expect(harness.recorder.ingested.count == 1)
            await harness.link.stop()

        }
    }
}

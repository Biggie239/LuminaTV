import CryptoKit
import Foundation
import Testing
import IPTVPresence
@testable import IPTVPresenceLocal

// Die übrigen Abbruchgründe und Fristen des Links (B-860 PR 3b, Entwurf Abschnitt 4), neben L1 bis L13 aus
// `LocalLinkHandshakeTests`. Jeder Abbruchgrund hat einen Test.
//
// Namensliste:
//   aMalformedOrOversizedHelloClosesTheConnection
//   aReflectedOwnDeviceIDInTheHelloOfAnAcceptedConnectionCloses
//   aKeyIDChangingInsideAnOpenConnectionClosesIt
//   aTamperedCiphertextClosesTheConnection
//   aConnectionWithoutAnyFrameClosesAfterThreeHundredSeconds
//   aReceivedFrameRestartsTheIdleTimer
//   anyValidFrameRestartsTheIdleTimer
//   connectionAttemptsToOneServiceAreSpacedTenSeconds
//   aDeniedBrowserKeepsTheListenerRunning
//   theRenewalTickSendsAFreshPresenceEveryTwoMinutes
//   theVirtualClockWaitsForARenewalSleeperThatStartsLate
//   aConnectAttemptOfALostServiceKeepsTheClockWaiting
//   stopTearsDownEveryConnectionAndForgetsTheMarks
//   aLostServiceStopsReconnecting
@Suite(.serialized) struct LocalLinkLimitsTests {

    @Test func aMalformedOrOversizedHelloClosesTheConnection() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let name = await harness.start()
            let deviceID = PresenceDeviceID()

            // Kein JSON.
            let notJSON = try await harness.rawInitiator(service: name)
            try await notJSON.sendRaw(PresenceFraming.frame(Data("kein json".utf8)))
            await eventually { notJSON.isClosed }

            // JSON, aber die Nonce hat nicht 16 Byte.
            let shortNonce = try await harness.rawInitiator(service: name)
            let hello = LocalHello(version: 2, nonce: Data(repeating: 1, count: 8), deviceID: deviceID)
            try await shortNonce.sendRaw(PresenceFraming.frame(hello.encoded()))
            await eventually { shortNonce.isClosed }

            // Mehr als 1 KiB Klartext-Hello.
            let large = try await harness.rawInitiator(service: name)
            var padded = try hello.encoded()
            padded.append(Data(repeating: 0x20, count: LocalLinkLimits.maxHelloLength))
            try await large.sendRaw(PresenceFraming.frame(padded))
            await eventually { large.isClosed }
            #expect(harness.recorder.ingested.isEmpty)
            await harness.link.stop()

        }
    }

    @Test func aReflectedOwnDeviceIDInTheHelloOfAnAcceptedConnectionCloses() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let name = await harness.start()
            let raw = try await harness.rawInitiator(service: name)
            // Der Absender behauptet, wir selbst zu sein (Reflexion). Als Listener kennen wir den Dienstnamen nicht
            // und merken nichts; die Verbindung schließt trotzdem.
            try await raw.sendHello(deviceID: harness.deviceID)
            await eventually { raw.isClosed }
            #expect(await harness.link.diagnostics().ownServices == 0)
            #expect(harness.recorder.ingested.isEmpty)
            await harness.link.stop()

        }
    }

    @Test func aKeyIDChangingInsideAnOpenConnectionClosesIt() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let name = await harness.start()
            let raw = try await harness.rawInitiator(service: name)
            try await raw.handshake()
            await eventually { harness.recorder.ingested.count == 1 }
            // Die keyID ist durch den ersten Rahmen festgelegt; eine andere später ist ein Verstoß — und kein
            // Anlass, das Center zu bemühen.
            try await raw.send(.presence(raw.payload(revision: 2)), key: RawPeer.key(0x09))
            await eventually { raw.isClosed }
            #expect(harness.recorder.ingested.count == 1)
            #expect(harness.recorder.mismatches.isEmpty)
            await harness.link.stop()

        }
    }

    @Test func aTamperedCiphertextClosesTheConnection() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let name = await harness.start()
            let raw = try await harness.rawInitiator(service: name)
            try await raw.handshake()
            var frame = try raw.makeFrame(.presence(raw.payload(revision: 2)))
            var combined = frame.sealed.combined
            combined[combined.index(before: combined.endIndex)] ^= 0x01
            frame.sealed = SealedPresence(version: frame.sealed.version, keyID: frame.sealed.keyID, combined: combined)
            try await raw.send(frame)
            await eventually { raw.isClosed }
            #expect(harness.recorder.ingested.count == 1)

            // Ein Rahmen, dessen Klartext-`kind` nicht zur versiegelten Nachricht passt (Typverwechslung).
            let confused = try await harness.rawInitiator(service: name)
            try await confused.handshake()
            var wrongKind = try confused.makeFrame(.presence(confused.payload(revision: 2)))
            wrongKind.kind = .yieldReply
            try await confused.send(wrongKind)
            await eventually { confused.isClosed }
            #expect(harness.recorder.ingested.count == 2)
            await harness.link.stop()

        }
    }

    @Test func aConnectionWithoutAnyFrameClosesAfterThreeHundredSeconds() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let name = await harness.start()
            let raw = try await harness.rawInitiator(service: name)
            try await raw.handshake()
            await eventually { harness.recorder.ingested.count == 1 }
            try await harness.clock.advance(by: 299)
            #expect(!raw.isClosed)
            try await harness.clock.advance(by: 1)
            await eventually { raw.isClosed }
            #expect(await harness.link.reachableDevices().isEmpty)
            await harness.link.stop()

        }
    }

    @Test func aReceivedFrameRestartsTheIdleTimer() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let name = await harness.start()
            let raw = try await harness.rawInitiator(service: name)
            try await raw.handshake()
            // Sonst liefe noch die 3-s-Frist der ersten Präsenz statt des Leerlaufs.
            try await harness.awaitAuthenticated(raw)
            try await harness.clock.advance(by: 200)
            try await raw.send(.presence(raw.payload(revision: 2)))
            await eventually { harness.recorder.ingested.count == 2 }
            // 250 Sekunden nach dem letzten Rahmen, 450 nach dem Beginn: noch offen.
            try await harness.clock.advance(by: 250)
            #expect(!raw.isClosed)
            try await harness.clock.advance(by: 50)
            await eventually { raw.isClosed }
            await harness.link.stop()

        }
    }

    @Test func anyValidFrameRestartsTheIdleTimer() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let name = await harness.start()
            let raw = try await harness.rawInitiator(service: name)
            try await raw.handshake()
            // Sonst liefe noch die 3-s-Frist der ersten Präsenz statt des Leerlaufs.
            try await harness.awaitAuthenticated(raw)
            try await harness.clock.advance(by: 200)
            // Kein `presence`, sondern eine Anfrage: auch sie zählt als Lebenszeichen.
            try await raw.send(.yieldRequest(account: "acct", reason: .playback))
            _ = try await raw.readMessage()
            try await harness.clock.advance(by: 250)
            #expect(!raw.isClosed)
            try await harness.clock.advance(by: 50)
            await eventually { raw.isClosed }
            await harness.link.stop()

        }
    }

    @Test func connectionAttemptsToOneServiceAreSpacedTenSeconds() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            _ = await harness.start()
            harness.transport.setFailConnects(true)
            let rawTransport = harness.network.transport()
            // Der Strom muss leben, sonst zieht sich der Dienst mit dem Abbruch des Verbrauchers zurück.
            let incoming = rawTransport.advertise(serviceName: "unerreichbar")
            await eventually { harness.transport.attempts(to: "unerreichbar") == 1 }
            try await harness.clock.advance(by: 9)
            #expect(harness.transport.attempts(to: "unerreichbar") == 1)
            try await harness.clock.advance(by: 1)
            await eventually { harness.transport.attempts(to: "unerreichbar") == 2 }
            try await harness.clock.advance(by: 9)
            #expect(harness.transport.attempts(to: "unerreichbar") == 2)
            try await harness.clock.advance(by: 1)
            await eventually { harness.transport.attempts(to: "unerreichbar") == 3 }
            withExtendedLifetime(incoming) {}
            await harness.link.stop()

        }
    }

    @Test func aDeniedBrowserKeepsTheListenerRunning() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let name = await harness.start()
            harness.transport.emit(.permissionDenied)
            await eventually { await harness.link.diagnostics().browserDenied }
            // Andere Geräte erreichen uns weiter.
            let raw = try await harness.rawInitiator(service: name)
            try await raw.handshake()
            await eventually { await harness.link.reachableDevices() == [raw.deviceID] }
            await harness.link.stop()

        }
    }

    @Test func theRenewalTickSendsAFreshPresenceEveryTwoMinutes() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let name = await harness.start()
            let raw = try await harness.rawInitiator(service: name)
            let first = try await raw.handshake()
            try await harness.awaitAuthenticated(raw)
            try await harness.clock.advance(by: 120)
            guard case .presence(let renewed) = try await raw.readMessage() else {
                Issue.record("Kein Erneuerungsrahmen")
                return
            }
            // Frische Revision aus dem Center, nie dieselbe Nummer zweimal.
            #expect(renewed.revision > first.revision)
            #expect(renewed.deviceID == harness.deviceID)
            try await harness.clock.advance(by: 120)
            guard case .presence(let again) = try await raw.readMessage() else {
                Issue.record("Kein zweiter Erneuerungsrahmen")
                return
            }
            #expect(again.revision > renewed.revision)
            await harness.link.stop()

        }
    }

    /// Regression zu B-983: Ein spät gestarteter Erneuerungstakt darf von der virtuellen Uhr nicht überholt werden.
    @Test func theVirtualClockWaitsForARenewalSleeperThatStartsLate() async throws {
        try await withLinkHarness(LinkHarness.make(sleepStartDelay: .milliseconds(100))) { harness in
            let name = await harness.start()
            let raw = try await harness.rawInitiator(service: name)
            let first = try await raw.handshake()
            try await harness.awaitAuthenticated(raw)
            try await harness.clock.advance(by: 120)
            guard case .presence(let renewed) = try await raw.readMessage() else {
                Issue.record("Kein Erneuerungsrahmen")
                return
            }
            #expect(renewed.revision > first.revision)
        }
    }

    /// Ein Verbindungsversuch, dessen Dienst inzwischen verschwunden ist, darf die Schläferzahl nicht
    /// herunterrechnen: Bis er zurück ist, gilt der Link nicht als ruhend.
    @Test func aConnectAttemptOfALostServiceKeepsTheClockWaiting() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let gate = LinkGate()
            harness.transport.setConnectGate(gate)
            _ = await harness.start()
            harness.transport.emit(.found(serviceName: "verschwindet"))
            await eventually { await harness.link.pendingConnects == 1 }
            harness.transport.emit(.lost(serviceName: "verschwindet"))
            await eventually { await harness.link.connectors.isEmpty }
            #expect(await harness.link.expectedSleepers == nil)

            await gate.open()
            await eventually { await harness.link.expectedSleepers == 1 }
        }
    }

    @Test func stopTearsDownEveryConnectionAndForgetsTheMarks() async throws {
        try await withLinkHarness(LinkHarness.make(discoversOwnService: true)) { harness in
            let name = await harness.start()
            await eventually { await harness.link.diagnostics().ownServices == 1 }
            let raw = try await harness.rawInitiator(service: name)
            try await raw.handshake()
            await eventually { await harness.link.reachableDevices() == [raw.deviceID] }

            await harness.link.stop()
            #expect(raw.isClosed)
            let diagnostics = await harness.link.diagnostics()
            #expect(diagnostics == LocalLinkDiagnostics())
            #expect(await harness.link.serviceName == nil)
            // Kein Schläfer, kein Task bleibt (Hintergrund heißt: nichts läuft).
            await eventually { harness.clock.pendingSleepers == 0 }

        }
    }

    @Test func aLostServiceStopsReconnecting() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            _ = await harness.start()
            harness.transport.setFailConnects(true)
            let rawTransport = harness.network.transport()
            let incoming = rawTransport.advertise(serviceName: "verschwindet")
            await eventually { harness.transport.attempts(to: "verschwindet") == 1 }
            harness.transport.emit(.lost(serviceName: "verschwindet"))
            await eventually { await harness.link.connectors.isEmpty }
            try await harness.clock.advance(by: 60)
            #expect(harness.transport.attempts(to: "verschwindet") == 1)
            _ = incoming
            await harness.link.stop()

        }
    }
}

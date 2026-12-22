import Foundation
import Testing
import IPTVPresence
@testable import IPTVPresenceLocal

/// Der Prüfstand selbst (B-847): Eine Vorbedingung, die ausbleibt, muss den Test beenden,
/// statt in ein Lesen ohne Frist zu laufen.
@Suite(.serialized) struct LocalLinkHarnessTests {
    @Test func aMissingAuthenticationFailsWithinItsDeadlineAndCleansUp() async throws {
        let harness = LinkHarness.make()
        let name = await harness.start()
        let raw = try await harness.rawInitiator(service: name)
        // Nur das Hello, nie die erste `presence`: Der Link bleibt unauthentifiziert.
        try await raw.sendHello()
        try await raw.readHello()

        let started = ContinuousClock.now
        var thrown: (any Error)?
        do {
            try await harness.awaitAuthenticated(raw, timeout: .milliseconds(200))
        } catch {
            thrown = error
        }
        #expect(thrown is HarnessTimeout)
        #expect(ContinuousClock.now - started < .seconds(3))
        // Aufgeräumt: Kanal zu, Link gestoppt (kein Dienst mehr im Netz).
        #expect(raw.isClosed)
        #expect(harness.network.advertisedServiceNames().isEmpty)
    }

    @Test func aReadTimeoutTearsDownTheWholeHarnessThroughTheNormalErrorPath() async throws {
        let harness = LinkHarness.make()
        var raw: RawPeer?
        var outcome: Task<LocalYieldOutcome, Never>?
        var thrown: (any Error)?
        // Der Wurf läuft durch `withLinkHarness` wie bei jedem normalen Test; hier wird er nur beobachtet.
        do {
            try await withLinkHarness(harness) { harness in
                let name = await harness.start()
                let peer = try await harness.rawInitiator(service: name)
                raw = peer
                try await peer.handshake()
                try await harness.awaitAuthenticated(peer)
                peer.readTimeout = .milliseconds(200)
                let peerID = peer.deviceID
                outcome = Task { await harness.link.requestYield(to: peerID, account: "acct") }
                _ = try await peer.readMessage()   // die yieldRequest des Links
                _ = try await peer.readMessage()   // eine zweite Nachricht kommt nie: Lesefrist
                Issue.record("Das zweite Lesen hätte an der Frist scheitern müssen")
            }
        } catch {
            thrown = error
        }
        #expect(thrown is HarnessTimeout)
        #expect(raw?.isClosed == true)
        #expect(harness.network.advertisedServiceNames().isEmpty)
        #expect(harness.clock.pendingSleepers == 0)
        // Die offene Yield-Anfrage ist aufgelöst, der Task abgeschlossen.
        if let outcome { #expect(await outcome.value == .unreachable) } else { Issue.record("Kein Yield-Task") }
        #expect(await harness.link.diagnostics().pendingYields == 0)
    }

    /// Stellt ein Schläfer seine Frist nicht, wirft der Zeitschritt: Die Uhr bleibt stehen, und das Aufräumen löst
    /// die offene Yield-Anfrage auf, auf die der Test sonst ohne Ende wartete.
    @Test func aMissedSleeperEndsTheClockStepAndReleasesAnOpenYield() async throws {
        // Jeder Schlaf des Links beginnt erst nach 60 echten Sekunden, also nie innerhalb dieses Tests.
        let harness = LinkHarness.make(
            clock: LinkTestClock(restTimeout: .milliseconds(50)), sleepStartDelay: .seconds(60)
        )
        var outcome: Task<LocalYieldOutcome, Never>?
        var thrown: (any Error)?
        do {
            try await withLinkHarness(harness) { harness in
                let name = await harness.start()
                let peer = try await harness.rawInitiator(service: name)
                try await peer.handshake()
                try await harness.awaitAuthenticated(peer)
                let peerID = peer.deviceID
                outcome = Task { await harness.link.requestYield(to: peerID, account: "acct") }
                _ = try await peer.readMessage()   // die yieldRequest des Links
                try await harness.clock.advance(by: 3)
                Issue.record("Der Zeitschritt hätte am fehlenden Schläfer scheitern müssen")
            }
        } catch {
            thrown = error
        }
        #expect(thrown is HarnessTimeout)
        #expect(harness.clock.now == harness.clock.start)
        if let outcome { #expect(await outcome.value == .unreachable) } else { Issue.record("Kein Yield-Task") }
        #expect(await harness.link.diagnostics().pendingYields == 0)
    }

    @Test func aReadWithoutAnswerFailsInsteadOfHangingForever() async throws {
        let harness = LinkHarness.make()
        let name = await harness.start()
        let raw = try await harness.rawInitiator(service: name)
        try await raw.handshake()
        try await harness.awaitAuthenticated(raw)
        raw.readTimeout = .milliseconds(200)
        let started = ContinuousClock.now
        var thrown: (any Error)?
        do { _ = try await raw.readFrame() } catch { thrown = error }
        #expect(thrown is HarnessTimeout)
        #expect(ContinuousClock.now - started < .seconds(3))
        await harness.teardown()
    }
}

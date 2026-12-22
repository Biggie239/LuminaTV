import Foundation
import Testing
import IPTVPresence
@testable import IPTVPresenceLocal

// Das Tor der Bitte um Vorfahrt (B-907 PR 3b, S7).
//
// Namensliste:
//   T11 aClosedGateReturnsUnreachableAndLeavesNothingBehind
//       anOpenGateBehavesLikeBefore
@Suite struct LocalLinkYieldGateTests {

    /// **T11:** Bei geschlossenem Tor geht kein Rahmen hinaus, es entsteht keine offene Anfrage und kein
    /// Wecker — und die Verbindung bleibt für die nächste Anfrage frei.
    @Test func aClosedGateReturnsUnreachableAndLeavesNothingBehind() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let name = await harness.start()
            let raw = try await harness.rawInitiator(service: name)
            try await raw.handshake()
            try await harness.awaitAuthenticated(raw)
            // B-935: Erst auf den stabilen Zustand warten, dann zählen. Mit der ersten Präsenz setzt der Link die
            // Leerlauf-Frist neu (`armDeadline`); deren Task stellt seinen Wecker erst etwas später. Wer direkt nach
            // der Authentifizierung zählt, erwischt unter Last die Lücke (1 statt 2) und vergleicht danach gegen
            // einen Wecker, den nicht das Tor gestellt hat. Stabil sind genau zwei: Erneuerungstick und Leerlauf-Frist.
            await eventually { harness.clock.pendingSleepers == 2 }
            let sleepersBefore = harness.clock.pendingSleepers

            let closed = await harness.link.requestYield(
                to: raw.deviceID, account: "closed", sendingIf: { _ in false }
            )

            #expect(closed == .unreachable)
            #expect(await harness.link.diagnostics().pendingYields == 0)
            #expect(harness.clock.pendingSleepers == sleepersBefore)
            #expect(!raw.isClosed)

            // Der erste Rahmen, den das Gegenüber liest, gehört der nächsten (offenen) Anfrage.
            let peerID = raw.deviceID
            let outcome = Task { await harness.link.requestYield(to: peerID, account: "open") }
            guard case .yieldRequest(let account, _) = try await raw.readMessage() else {
                Issue.record("Der Link schickte keine yieldRequest")
                return
            }
            #expect(account == "open", "Bei geschlossenem Tor ging kein Rahmen hinaus.")
            try await raw.send(.yieldReply(.granted))
            #expect(await outcome.value == .granted)
        }
    }

    @Test func anOpenGateBehavesLikeBefore() async throws {
        try await withLinkHarness(LinkHarness.make()) { harness in
            let name = await harness.start()
            let raw = try await harness.rawInitiator(service: name)
            try await raw.handshake()
            try await harness.awaitAuthenticated(raw)
            let peerID = raw.deviceID

            let outcome = Task {
                await harness.link.requestYield(to: peerID, account: "acct", sendingIf: { body in
                    body()
                    return true
                })
            }
            guard case .yieldRequest(let account, _) = try await raw.readMessage() else {
                Issue.record("Der Link schickte keine yieldRequest")
                return
            }
            #expect(account == "acct")
            #expect(await harness.link.diagnostics().pendingYields == 1)
            try await raw.send(.yieldReply(.refused))
            #expect(await outcome.value == .refused)
            #expect(await harness.link.diagnostics().pendingYields == 0)
        }
    }
}

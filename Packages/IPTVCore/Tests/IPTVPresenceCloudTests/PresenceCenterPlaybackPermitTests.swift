import Foundation
import Testing
import IPTVModels
import IPTVPresence
@testable import IPTVPresenceCloud

// Die eigene Wiedergabe unter einer Startfreigabe (B-907 PR 3b, S10a).
//
// Namensliste:
//   C1 aRevokedPermitLeavesTheOwnPlaybackUntouchedAndWritesNothing
//   C2 aValidPermitAssignsAndWritesLikeTheBase
//      theUnconditionalPermitAssignsAndWritesLikeTheBase
@Suite(.serialized) struct PresenceCenterPlaybackPermitTests {

    private func writes(_ fixture: PresenceFixture) async -> Int {
        await fixture.client.savedPresences.count
    }

    @Test func aRevokedPermitLeavesTheOwnPlaybackUntouchedAndWritesNothing() async throws {
        let fixture = await PresenceFixture.make(hasSingleConnection: true, localKey: 0x01, serverKey: 0x01)
        try await withFixtureGate(fixture) {
            await fixture.center.start(accountID: "acct-a", deviceName: "iPhone")
            await fixture.center.appBecameActive()
            await fixture.time.advance(by: 5)
            let before = await writes(fixture)
            let source = PlaybackStartPermitSource()
            let permit = source.permit()
            source.revoke()

            let accepted = await fixture.center.setOwnPlayback(
                PresenceClaim(accounts: ["acct-a"], startedAt: fixture.time.now), permit: permit
            )
            await fixture.center.settle()
            await fixture.time.advance(by: 125)

            #expect(accepted == false)
            #expect(await fixture.center.ownPlayback == nil)
            #expect(await writes(fixture) == before, "Nach settle() schreibt nichts mehr.")
        }
    }

    @Test func aValidPermitAssignsAndWritesLikeTheBase() async throws {
        let fixture = await PresenceFixture.make(hasSingleConnection: true, localKey: 0x01, serverKey: 0x01)
        try await withFixtureGate(fixture) {
            await fixture.center.start(accountID: "acct-a", deviceName: "iPhone")
            await fixture.center.appBecameActive()
            await fixture.time.advance(by: 5)
            let before = await writes(fixture)
            let claim = PresenceClaim(accounts: ["acct-a"], startedAt: fixture.time.now)
            let source = PlaybackStartPermitSource()

            let accepted = await fixture.center.setOwnPlayback(claim, permit: source.permit())
            await fixture.time.advance(by: 125)

            #expect(accepted)
            #expect(await fixture.center.ownPlayback == claim)
            #expect(await writes(fixture) > before)
            // Dasselbe noch einmal ändert nichts, meldet aber `true`.
            #expect(await fixture.center.setOwnPlayback(claim, permit: source.permit()))
        }
    }

    @Test func theUnconditionalPermitAssignsAndWritesLikeTheBase() async throws {
        let fixture = await PresenceFixture.make(hasSingleConnection: true, localKey: 0x01, serverKey: 0x01)
        try await withFixtureGate(fixture) {
            await fixture.center.start(accountID: "acct-a", deviceName: "iPhone")
            await fixture.center.appBecameActive()
            await fixture.time.advance(by: 5)
            let before = await writes(fixture)
            let claim = PresenceClaim(accounts: ["acct-a"], startedAt: fixture.time.now)

            #expect(await fixture.center.setOwnPlayback(claim, permit: .unconditional))
            await fixture.time.advance(by: 125)

            #expect(await fixture.center.ownPlayback == claim)
            #expect(await writes(fixture) > before)
            #expect(await fixture.center.setOwnPlayback(nil, permit: .unconditional))
            #expect(await fixture.center.ownPlayback == nil)
        }
    }
}

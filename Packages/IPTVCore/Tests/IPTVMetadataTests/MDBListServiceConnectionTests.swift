import Foundation
import IPTVModels
import IPTVSync
import SwiftData
import Testing
@testable import IPTVMetadata

/// Verbinden, Trennen, Zustand und Abgleich (B-909, Plan 8.1).
@Suite struct MDBListServiceConnectionTests {
    private func fingerprint(_ key: String) -> String { MDBListKeyConfiguration.fingerprint(of: key) }

    // MARK: - Verbinden

    @Test(arguments: ["", "   ", "\n", "mit leerzeichen", "umläut", String(repeating: "a", count: 129)])
    func invalidInputCostsNoCallAndStoresNothing(input: String) async throws {
        let bed = try MDBListServiceBed()
        #expect(await bed.service.connect(input) == .invalidInput)
        #expect(bed.transport.urls.isEmpty)
        #expect(bed.keychain.isEmpty)
        #expect(bed.generation == 0)
    }

    @Test func aValidKeyConnectsStoresAndRemembersAccountAndQuota() async throws {
        let bed = try MDBListServiceBed()
        let outcome = await bed.service.connect("  \(mdblistTestKey)\n")

        #expect(outcome == .connected(username: "erfundener_nutzer"))
        #expect(bed.keychain.text == mdblistTestKey)
        #expect(bed.transport.accountCalls == 1)
        #expect(bed.generation == 1)
        #expect(bed.lastSeen == fingerprint(mdblistTestKey))
        #expect(bed.state?.fingerprint == fingerprint(mdblistTestKey))
        #expect(bed.state?.username == "erfundener_nutzer")
        #expect(bed.state?.quota?.remaining == 997)
        #expect(bed.dayCounter == nil)
        #expect(await bed.service.status() == .connected(
            username: "erfundener_nutzer", quota: bed.state?.quota, pausedUntil: nil, isDailyLimit: false
        ))
    }

    @Test func theKeyIsOnlyStoredAfterTheCheckSucceeds() async throws {
        let box = MDBListSeenBox()
        let bed = try MDBListServiceBed()
        let keychain = bed.keychain
        bed.transport.setReply { _ in
            box.record(keychain.isEmpty)
            return MDBListScriptedTransport.account()
        }
        _ = await bed.service.connect(mdblistTestKey)

        #expect(box.values == [true])
        #expect(!bed.keychain.isEmpty)
    }

    // Jede Zeile der Meldungstabelle (Plan 8.1).
    @Test func a401MeansInvalidKeyAndStoresNothing() async throws {
        let bed = try MDBListServiceBed(reply: { _ in MDBListScriptedTransport.status(401) })
        #expect(await bed.service.connect(mdblistTestKey) == .invalidKey)
        #expect(bed.keychain.isEmpty)
        #expect(bed.generation == 0)
        #expect(bed.state == nil)
        #expect(bed.lastSeen == nil)
    }

    @Test func a403MeansTheAccountIsRejected() async throws {
        let bed = try MDBListServiceBed(reply: { _ in MDBListScriptedTransport.status(403) })
        #expect(await bed.service.connect(mdblistTestKey) == .accountRejected)
        #expect(bed.keychain.isEmpty)
    }

    @Test func a429WithRetryAfterNamesTheTimeAndIsNoDailyLimit() async throws {
        let bed = try MDBListServiceBed(reply: { _ in MDBListScriptedTransport.status(429, retryAfter: 120) })
        let outcome = await bed.service.connect(mdblistTestKey)

        #expect(outcome == .rateLimited(until: bed.clock.now.addingTimeInterval(120), isDailyLimit: false))
        #expect(bed.keychain.isEmpty)
    }

    @Test func a429WithTheResetHeaderIsTheDailyLimit() async throws {
        let bed = try MDBListServiceBed(reply: { _ in
            MDBListScriptedTransport.status(429, limit: 1_000, remaining: 0, reset: MDBListScriptedTransport.resetUnix)
        })
        let outcome = await bed.service.connect(mdblistTestKey)

        let reset = Date(timeIntervalSince1970: TimeInterval(MDBListScriptedTransport.resetUnix))
        #expect(outcome == .rateLimited(until: reset, isDailyLimit: true))
    }

    @Test func a429WithoutAnyTimeFallsBackToFifteenMinutes() async throws {
        let bed = try MDBListServiceBed(reply: { _ in MDBListScriptedTransport.status(429) })
        #expect(await bed.service.connect(mdblistTestKey) == .rateLimited(until: bed.clock.now.addingTimeInterval(900), isDailyLimit: false))
    }

    @Test func tryingAgainDuringThePauseCostsNoCall() async throws {
        let bed = try MDBListServiceBed(reply: { _ in MDBListScriptedTransport.status(429, retryAfter: 120) })
        _ = await bed.service.connect(mdblistTestKey)
        bed.clock.advance(30)

        #expect(await bed.service.connect(mdblistTestKey) == .rateLimited(until: bed.clock.now.addingTimeInterval(90), isDailyLimit: false))
        #expect(bed.transport.accountCalls == 1)
    }

    @Test(arguments: [
        MDBListScriptedTransport.status(500), MDBListScriptedTransport.status(503),
        MDBListScriptedTransport.title(json: "kaputt", status: 200)
    ])
    func serverErrorsAndBrokenAnswersMeanUnreachable(reply: MDBListTransport.Response) async throws {
        let bed = try MDBListServiceBed(reply: { _ in reply })
        #expect(await bed.service.connect(mdblistTestKey) == .unreachable)
        #expect(bed.keychain.isEmpty)
        #expect(bed.state == nil)
    }

    @Test func noNetworkMeansUnreachable() async throws {
        let bed = try MDBListServiceBed(reply: { _ in throw URLError(.notConnectedToInternet) })
        #expect(await bed.service.connect(mdblistTestKey) == .unreachable)
        #expect(bed.keychain.isEmpty)
    }

    @Test func aKeychainFailureWhileSavingMeansStorageFailed() async throws {
        let bed = try MDBListServiceBed()
        bed.keychain.failSaves = true

        #expect(await bed.service.connect(mdblistTestKey) == .storageFailed)
        #expect(bed.keychain.isEmpty)
        #expect(bed.generation == 0)
        #expect(bed.lastSeen == nil)
        #expect(bed.state == nil)
    }

    @Test func aFailedAttemptLeavesTheOldKeyAndItsStateStanding() async throws {
        let bed = try MDBListServiceBed()
        #expect(await bed.service.connect(mdblistTestKey) == .connected(username: "erfundener_nutzer"))
        bed.transport.setReply { _ in MDBListScriptedTransport.status(401) }

        #expect(await bed.service.connect(mdblistOtherTestKey) == .invalidKey)
        #expect(bed.keychain.text == mdblistTestKey)
        #expect(bed.state?.fingerprint == fingerprint(mdblistTestKey))
        #expect(bed.generation == 1)
    }

    @Test func connectingTheSameKeyTwiceCountsOneChange() async throws {
        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        _ = await bed.service.connect(mdblistTestKey)
        #expect(bed.generation == 1)
    }

    @Test func aNewKeyReplacesTheOldOneAndKeepsTheRatings() async throws {
        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        try bed.seed()
        bed.transport.setReply { _ in MDBListScriptedTransport.account(username: "zweiter_nutzer") }

        #expect(await bed.service.connect(mdblistOtherTestKey) == .connected(username: "zweiter_nutzer"))
        #expect(bed.keychain.text == mdblistOtherTestKey)
        #expect(bed.state?.fingerprint == fingerprint(mdblistOtherTestKey))
        #expect(bed.generation == 2)
        #expect(try bed.hasRatings)
    }

    // MARK: - Trennen

    @Test func disconnectingClearsEverythingButTheDayCounter() async throws {
        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        try bed.seed()
        MDBListDayCounter(day: 20_000, count: 42).write(defaults: bed.defaults)

        #expect(await bed.service.disconnect() == .disconnected)
        #expect(bed.keychain.isEmpty)
        #expect(try !bed.hasRatings)
        #expect(bed.state == nil)
        #expect(bed.lastSeen == nil)
        #expect(bed.dayCounter == MDBListDayCounter(day: 20_000, count: 42))
        #expect(bed.generation == 2)
        #expect(await bed.service.status() == .notConnected)
    }

    @Test func aFailedRemovalLeavesEverythingStanding() async throws {
        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        try bed.seed()
        bed.keychain.ignoreDeletes = true

        #expect(await bed.service.disconnect() == .failed)
        #expect(bed.keychain.text == mdblistTestKey)
        #expect(try bed.hasRatings)
        #expect(bed.state?.username == "erfundener_nutzer")
        #expect(bed.lastSeen == fingerprint(mdblistTestKey))
        #expect(bed.generation == 1)
    }

    @Test func disconnectingWhenNothingIsStoredIsFineAndCountsNothing() async throws {
        let bed = try MDBListServiceBed()
        #expect(await bed.service.disconnect() == .disconnected)
        #expect(bed.generation == 0)
    }
}

/// Sammelt Werte aus einer `@Sendable`-Closure.
private final class MDBListSeenBox: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Bool] = []
    func record(_ value: Bool) { lock.withLock { recorded.append(value) } }
    var values: [Bool] { lock.withLock { recorded } }
}

import Foundation
import Testing
@testable import IPTVMetadata

/// `429` nur mit Reset-Kopfzeile und der Kontoname (Bereinigung, nie ein Schlüsselecho).
@Suite struct MDBListServiceRateLimitAndNameTests {
    // MARK: - 429 nur mit Reset-Kopfzeile

    @Test func aResetHeaderAloneCountsAsTheDailyLimitAtTheClient() async {
        let resetUnix = MDBListScriptedTransport.resetUnix
        let recorder = MDBListRecordingTransport(status: 429, reset: resetUnix)
        await #expect(throws: MDBListError.rateLimited(
            retryAfter: nil, resetAt: Date(timeIntervalSince1970: TimeInterval(resetUnix)), quota: nil
        )) {
            try await recorder.client().title(tmdbID: 603, mediaType: .movie)
        }
    }

    @Test func aResetHeaderAlonePausesUntilTheResetTimeAndSetsTheDailyLimit() async throws {
        let bed = try MDBListServiceBed.keyed(reply: { _ in
            MDBListScriptedTransport.status(429, reset: MDBListScriptedTransport.resetUnix)
        })
        let gate = bed.service
        let reset = Date(timeIntervalSince1970: TimeInterval(MDBListScriptedTransport.resetUnix))

        _ = await bed.titleError(gate)
        #expect(bed.accountState?.pause?.isDailyLimit == true)
        #expect(bed.accountState?.pause?.until == reset)
        #expect(await bed.denial(gate) == .serverPause(until: reset, isDailyLimit: true))
    }

    @Test func connectingMapsAResetHeaderAloneToADailyLimitUntilTheResetTime() async throws {
        let bed = try MDBListServiceBed(
            reply: { _ in MDBListScriptedTransport.status(429, reset: MDBListScriptedTransport.resetUnix) }
        )
        let reset = Date(timeIntervalSince1970: TimeInterval(MDBListScriptedTransport.resetUnix))

        #expect(await bed.service.connect(mdblistTestKey) == .rateLimited(until: reset, isDailyLimit: true))
        #expect(bed.keychain.isEmpty)
    }

    // MARK: - Kontoname

    @Test(arguments: [
        mdblistTestKey, mdblistTestKey.uppercased(), "name-\(mdblistTestKey)-x", "", "   ",
        String(repeating: "a", count: 65), "zwei\\nZeilen", "tab\\there"
    ])
    func anUnusableUsernameBecomesNilAtTheClient(raw: String) async throws {
        let json = MDBListFixtures.account(username: raw)
        let account = try await MDBListRecordingTransport(status: 200, json: json).client().account()
        #expect(account.username == nil)
    }

    @Test func aUsableUsernameIsTrimmedAndKept() async throws {
        let json = MDBListFixtures.account(username: "  erfundener_nutzer ")
        let account = try await MDBListRecordingTransport(status: 200, json: json).client().account()
        #expect(account.username == "erfundener_nutzer")
        let long = MDBListFixtures.account(username: String(repeating: "a", count: 64))
        #expect(try await MDBListRecordingTransport(status: 200, json: long).client().account().username?.count == 64)
    }

    @Test func aKeyEchoInTheUsernameReachesNeitherTheOutcomeNorTheDefaults() async throws {
        let bed = try MDBListServiceBed(
            reply: { _ in MDBListScriptedTransport.account(username: "x-\(mdblistTestKey)") }
        )

        let outcome = await bed.service.connect(mdblistTestKey)
        #expect(outcome == .connected(username: nil))
        #expect(bed.state?.username == nil)
        #expect(!String(describing: outcome).contains(mdblistTestKey))
        #expect(!String(reflecting: outcome).contains(mdblistTestKey))
        #expect(!bed.storedText.contains(mdblistTestKey))
        #expect(await bed.service.status() == .connected(username: nil, quota: bed.state?.quota, pausedUntil: nil, isDailyLimit: false))
    }
}

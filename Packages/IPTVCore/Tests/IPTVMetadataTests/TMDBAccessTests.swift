import Foundation
import Testing
@testable import IPTVMetadata

/// `TMDBAccess.perform` (B-902): Ein 401 wird an **einer** Stelle gemeldet — mit dem Abdruck, nie
/// mit dem Schlüssel; alle anderen Fehler melden nichts. Jeder Ausgang gibt den Platz im Deckel frei.
@Suite struct TMDBAccessTests {
    private func detailsCall(_ access: TMDBAccess) async throws -> TMDBTitleDetails {
        try await access.perform { try await $0.details(id: 603, mediaType: .movie) }
    }

    private func error(of access: TMDBAccess) async -> TMDBError? {
        do {
            _ = try await detailsCall(access)
            return nil
        } catch let error as TMDBError {
            return error
        } catch {
            return nil
        }
    }

    @Test func aSuccessReportsNothingAndFreesTheSlot() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/603", data: try tmdbFixture("tmdb2-movie-partial"))
        let recorder = TMDBRejectionRecorder()
        let gate = TMDBRequestGate.test()

        let details = try await detailsCall(.test(router, recorder: recorder, gate: gate))

        #expect(details.tmdbID == 603)
        #expect(recorder.fingerprints.isEmpty)
        #expect(await gate.runningCount == 0)
    }

    @Test func a401ReportsExactlyTheFingerprint() async {
        let router = TMDBRoutedTransport()
        router.respond("/3/", status: 401, json: #"{"status_code":7,"success":false}"#)
        let recorder = TMDBRejectionRecorder()
        let gate = TMDBRequestGate.test()

        let thrown = await error(of: .test(router, recorder: recorder, fingerprint: "fp-777", gate: gate))

        #expect(thrown == .unauthorized)
        #expect(recorder.fingerprints == ["fp-777"])
        #expect(!recorder.fingerprints.joined().contains(tmdbTestKey))
        #expect(await gate.runningCount == 0)
    }

    @Test func anEnvelopeRejectionOn200ReportsToo() async {
        let router = TMDBRoutedTransport()
        router.respond("/3/", status: 200, json: #"{"status_code":7,"success":false}"#)
        let recorder = TMDBRejectionRecorder()

        #expect(await error(of: .test(router, recorder: recorder, fingerprint: "fp-1")) == .unauthorized)
        #expect(recorder.fingerprints == ["fp-1"])
    }

    /// Mehrere getrennte Aufrufe dürfen denselben Abdruck melden — das Verwerfen ist idempotent.
    @Test func repeatedRejectionsReportTheSameFingerprintEachTime() async {
        let router = TMDBRoutedTransport()
        router.respond("/3/", status: 401, json: "{}")
        let recorder = TMDBRejectionRecorder()
        let access = TMDBAccess.test(router, recorder: recorder, fingerprint: "fp-9")

        _ = await error(of: access)
        _ = await error(of: access)
        _ = await error(of: access)

        #expect(recorder.fingerprints == ["fp-9", "fp-9", "fp-9"])
    }

    @Test func a401WithoutAReportHandlerStillThrows() async {
        let router = TMDBRoutedTransport()
        router.respond("/3/", status: 401, json: "{}")
        #expect(await error(of: .test(router)) == .unauthorized)
    }

    @Test(arguments: [
        (404, TMDBError.notFound), (500, .badResponse), (400, .badResponse), (429, .throttled(retryAfter: nil))
    ])
    func otherStatusCodesReportNothing(_ status: Int, _ expected: TMDBError) async {
        let router = TMDBRoutedTransport()
        router.respond("/3/", status: status, json: "{}")
        let recorder = TMDBRejectionRecorder()
        let gate = TMDBRequestGate.test(defaultThrottlePause: .milliseconds(10))

        #expect(await error(of: .test(router, recorder: recorder, gate: gate)) == expected)
        #expect(recorder.fingerprints.isEmpty, "HTTP \(status) ist keine Ablehnung des Schlüssels.")
        #expect(await gate.runningCount == 0)
    }

    @Test func networkAndFormatErrorsReportNothing() async {
        let recorder = TMDBRejectionRecorder()

        let offline = TMDBRoutedTransport()
        offline.fail("/3/", with: URLError(.notConnectedToInternet))
        #expect(await error(of: .test(offline, recorder: recorder)) == .network(.notConnectedToInternet))

        let broken = TMDBRoutedTransport()
        broken.respond("/3/", json: "kein JSON")
        #expect(await error(of: .test(broken, recorder: recorder)) == .badResponse)

        #expect(recorder.fingerprints.isEmpty)
    }

    @Test func aNonTMDBErrorFromTheOperationReportsNothingAndFreesTheSlot() async {
        struct Boom: Error {}
        let recorder = TMDBRejectionRecorder()
        let gate = TMDBRequestGate.test()
        let access = TMDBAccess.test(TMDBRoutedTransport(), recorder: recorder, gate: gate)

        await #expect(throws: Boom.self) {
            try await access.perform { _ -> Int in throw Boom() }
        }
        #expect(recorder.fingerprints.isEmpty)
        #expect(await gate.runningCount == 0)
    }

    @Test func a429PausesTheNextStartViaTheSharedGate() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/", status: 429, json: "{}")
        let gate = TMDBRequestGate.test(defaultThrottlePause: .milliseconds(500))
        let access = TMDBAccess.test(router, gate: gate)

        #expect(await error(of: access) == .throttled(retryAfter: nil))
        #expect(await gate.runningCount == 0)

        let clock = ContinuousClock()
        let start = clock.now
        _ = await error(of: access)
        #expect(start.duration(to: clock.now) >= .milliseconds(350), "Der zweite Start hätte warten müssen.")
        #expect(router.urls.count == 2)
    }

    @Test func aRetryAfterFromTheServerSetsThePause() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/", status: 429, json: "{}", retryAfter: 0.5)
        let gate = TMDBRequestGate.test(defaultThrottlePause: .seconds(30))
        let access = TMDBAccess.test(router, gate: gate)

        #expect(await error(of: access) == .throttled(retryAfter: 0.5))

        let clock = ContinuousClock()
        let start = clock.now
        _ = await error(of: access)
        #expect(start.duration(to: clock.now) >= .milliseconds(350))
    }

    @Test func theLanguageOfTheAccessReachesTheRequest() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/603", data: try tmdbFixture("tmdb2-movie-partial"))
        _ = try await detailsCall(.test(router, language: .english))
        #expect(router.urls.first?.tmdbQuery["language"] == "en-US")
    }

    @Test func withTransportKeepsKeyGateAndLanguage() async throws {
        let first = TMDBRoutedTransport()
        let second = TMDBRoutedTransport()
        second.respond("/3/movie/603", data: try tmdbFixture("tmdb2-movie-partial"))
        let access = TMDBAccess.test(first, language: .english).withTransport(second.transport)

        _ = try await detailsCall(access)

        #expect(first.urls.isEmpty)
        #expect(second.urls.count == 1)
        #expect(second.urls.first?.tmdbQuery["api_key"] == tmdbTestKey)
        #expect(second.urls.first?.tmdbQuery["language"] == "en-US")
    }
}

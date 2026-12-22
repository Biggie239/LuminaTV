import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Fehler im Lookup (B-902): Netz-, Drossel-, 401- und Formatfehler sind **nie** „kein Treffer" und
/// landen **nie** im Cache. Ein 401 wird gemeldet, ein Abbruch bleibt ein Abbruch.
@Suite struct TMDBLookupFailureTests {
    private typealias Fixture = TMDBStoreFixture

    private enum Failure: Sendable, CustomTestStringConvertible {
        case status(Int, TMDBError)
        case transport(URLError.Code)

        var expected: TMDBError {
            switch self {
            case .status(_, let error): error
            case .transport(let code): .network(code)
            }
        }

        func install(on router: TMDBRoutedTransport, prefix: String) {
            switch self {
            case .status(let code, _): router.respond(prefix, status: code, json: #"{"status_message":"x"}"#)
            case .transport(let code): router.fail(prefix, with: URLError(code))
            }
        }

        var testDescription: String {
            switch self {
            case .status(let code, _): "HTTP \(code)"
            case .transport(let code): "URLError \(code.rawValue)"
            }
        }
    }

    private static let failures: [Failure] = [
        .status(401, .unauthorized), .status(429, .throttled(retryAfter: nil)), .status(500, .badResponse),
        .transport(.notConnectedToInternet), .transport(.timedOut)
    ]

    // Ein Wegwerf-Tupel, das jeder Test sofort zerlegt; ein eigener Typ brächte hier nur Rauschen.
    // swiftlint:disable large_tuple
    private func make(
        _ router: TMDBRoutedTransport, recorder: TMDBRejectionRecorder? = nil
    ) throws -> (lookup: TMDBLookup, store: TMDBTitleStore, container: ModelContainer) {
    // swiftlint:enable large_tuple
        let (store, container) = try Fixture.makeStore()
        // Kurze Drosselpause: Nach einem 429 soll kein Test auf den Standardwert (10 s) warten.
        let access = TMDBAccess.test(
            router, recorder: recorder, gate: .test(defaultThrottlePause: .milliseconds(10))
        )
        return (TMDBLookup(access: access, store: store), store, container)
    }

    private func rowCount(_ container: ModelContainer) throws -> Int {
        try ModelContext(container).fetchCount(FetchDescriptor<CachedTMDBTitle>())
    }

    private func matrix(id: Int?) throws -> EnrichmentIdentity { try Fixture.identity("The Matrix", .movie, id: id) }

    private func thrown(
        _ lookup: TMDBLookup, _ identity: EnrichmentIdentity, full: Bool = false
    ) async -> TMDBError? {
        do {
            _ = try await lookup.resolve(identity, requiresFullDetails: full)
            return nil
        } catch let error as TMDBError {
            return error
        } catch {
            return nil
        }
    }

    @Test(arguments: failures)
    private func aFailedDirectCallIsThrownAndNothingIsCached(_ failure: Failure) async throws {
        let router = TMDBRoutedTransport()
        failure.install(on: router, prefix: "/3/movie/")
        let (lookup, store, container) = try make(router)

        #expect(await thrown(lookup, try matrix(id: 603)) == failure.expected)

        #expect(try rowCount(container) == 0)
        #expect(try await store.cached(try matrix(id: 603), contentLanguage: .german) == nil)
        #expect(router.urls.count == 1, "Kein Rückfall auf die Suche nach einem Fehler.")
    }

    @Test(arguments: failures)
    private func aFailedSearchIsThrownAndNothingIsCached(_ failure: Failure) async throws {
        let router = TMDBRoutedTransport()
        failure.install(on: router, prefix: "/3/search/")
        let (lookup, _, container) = try make(router)

        #expect(await thrown(lookup, try matrix(id: nil)) == failure.expected)
        #expect(try rowCount(container) == 0)
    }

    @Test(arguments: failures)
    private func aFailedDetailCallAfterASearchIsThrownAndNothingIsCached(_ failure: Failure) async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/movie", data: try tmdbFixture("tmdb2-search-movie"))
        failure.install(on: router, prefix: "/3/movie/")
        let (lookup, _, container) = try make(router)

        #expect(await thrown(lookup, try matrix(id: nil), full: true) == failure.expected)
        #expect(try rowCount(container) == 0, "Auch der Suchtreffer wird nicht eingetragen, wenn der Detailabruf scheitert.")
    }

    /// Scheitert nur das Vervollständigen einer gespeicherten Teil-Zeile, bekommt der Aufrufer
    /// die Teil-Zeile samt `completionError` zurück statt eines Fehlers.
    @Test(arguments: failures)
    private func aFailedCompletionOfAPartialRowReturnsThePartialRowWithTheError(_ failure: Failure) async throws {
        let router = TMDBRoutedTransport()
        failure.install(on: router, prefix: "/3/movie/")
        let (lookup, store, _) = try make(router)
        let identity = try matrix(id: nil)
        try await store.store(Fixture.details(603, full: false), searchKey: identity.searchKey)

        let result = try await lookup.resolve(identity, requiresFullDetails: true)

        #expect(result.completionError == failure.expected)
        #expect(result.details?.tmdbID == 603)
        #expect(result.details?.hasFullDetails == false)
        #expect(result.rich == nil)
        #expect(try await store.cached(identity, contentLanguage: .german)?.hasFullDetails == false)
    }

    /// Ein Fehler beim Direktabruf ist **keine** Zurückweisung der Kennung: nur „nicht gefunden" ist es.
    @Test(arguments: failures)
    private func aFailureIsNeverReportedAsARejectedKey(_ failure: Failure) async throws {
        let router = TMDBRoutedTransport()
        failure.install(on: router, prefix: "/3/movie/")
        let (lookup, _, _) = try make(router)
        let log = TMDBEventLog()

        do {
            _ = try await lookup.resolve(try matrix(id: 603)) { _ in log.append("rejected") }
            Issue.record("Erwartet: ein Fehler")
        } catch {}

        #expect(log.events.isEmpty)
    }

    @Test func a401IsReportedExactlyOncePerCallWithTheFingerprint() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/", status: 401, json: "{}")
        let recorder = TMDBRejectionRecorder()
        let (lookup, _, _) = try make(router, recorder: recorder)

        #expect(await thrown(lookup, try matrix(id: 603)) == .unauthorized)

        #expect(recorder.fingerprints == ["fp-test"])
    }

    @Test func otherFailuresNeverReportAKeyRejection() async throws {
        let recorder = TMDBRejectionRecorder()
        for failure in Self.failures where failure.expected != .unauthorized {
            let router = TMDBRoutedTransport()
            failure.install(on: router, prefix: "/3/")
            let (lookup, _, _) = try make(router, recorder: recorder)
            _ = await thrown(lookup, try matrix(id: 603))
        }
        #expect(recorder.fingerprints.isEmpty)
    }

    /// Ein 401 beim Direktabruf ist keine „nicht gefunden"-Antwort: Die Suche mit demselben Schlüssel entfällt.
    @Test func a401OnTheDirectCallStopsTheLookup() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/", status: 401, json: "{}")
        router.respond("/3/search/", data: try tmdbFixture("tmdb2-search-movie"))
        let (lookup, _, _) = try make(router)

        #expect(await thrown(lookup, try matrix(id: 603)) == .unauthorized)
        #expect(router.count(prefix: "/3/search/") == 0)
    }

    @Test func a404OnTheDetailCallAfterASearchHitIsThrownNotNoMatch() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/movie", data: try tmdbFixture("tmdb2-search-movie"))
        router.respond("/3/movie/603", status: 404, json: "{}")
        let (lookup, _, container) = try make(router)

        #expect(await thrown(lookup, try matrix(id: nil), full: true) == .notFound)
        #expect(try rowCount(container) == 0)
    }

    @Test func aFailureAfterARejectedKeyStillReportedTheRejectionFirst() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/999", status: 404, json: "{}")
        router.fail("/3/search/", with: URLError(.timedOut))
        let (lookup, _, container) = try make(router)
        let log = TMDBEventLog()

        do {
            _ = try await lookup.resolve(try matrix(id: 999)) { key in log.append("rejected \(key.id)") }
            Issue.record("Erwartet: ein Netzfehler")
        } catch {
            #expect((error as? TMDBError) == .network(.timedOut))
        }

        // Der Befund geht auch bei einem Fehler der Titelsuche nicht verloren.
        #expect(log.events == ["rejected 999"])
        #expect(try rowCount(container) == 0)
    }

    @Test func aBrokenBodyIsABadResponseNotNoMatch() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/", json: "<html>")
        let (lookup, _, container) = try make(router)

        #expect(await thrown(lookup, try matrix(id: nil)) == .badResponse)
        #expect(try rowCount(container) == 0)
    }

    @Test func aFailureIsNotRememberedTheNextCallTriesAgain() async throws {
        let router = TMDBRoutedTransport()
        router.fail("/3/movie/", with: URLError(.timedOut))
        let (lookup, _, _) = try make(router)
        let identity = try matrix(id: 603)

        #expect(await thrown(lookup, identity) == .network(.timedOut))
        router.respond("/3/movie/603", data: try tmdbFixture("tmdb2-movie-partial"))
        let result = try await lookup.resolve(identity)

        #expect(result.details?.tmdbID == 603)
        #expect(router.urls.count == 2)
    }
}

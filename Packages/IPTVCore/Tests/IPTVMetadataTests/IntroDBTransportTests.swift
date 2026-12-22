import Foundation
import Testing
@testable import IPTVMetadata

private func introDBResponse(length: Int64) throws -> URLResponse {
    let url = try #require(URL(string: "https://api.introdb.app/segments"))
    return URLResponse(url: url, mimeType: "application/json", expectedContentLength: Int(length), textEncodingName: nil)
}

private func introDBHTTP(status: Int, headers: [String: String] = [:]) throws -> HTTPURLResponse {
    let url = try #require(URL(string: "https://api.introdb.app/segments"))
    return try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers))
}

/// Zeitlimit, Antwortdeckel, Sitzungsform und Weiterleitung des IntroDB-Transports (B-907).
@Suite struct IntroDBTransportTests {
    @Test func theTimeoutIsEightSeconds() {
        #expect(IntroDBTransport.requestTimeout == 8)
    }

    @Test func theLimitIs64KiB() {
        #expect(IntroDBTransport.byteLimit == 64 * 1024)
    }

    @Test func aBodyUpToTheLimitIsReadCompletely() async throws {
        let collector = IntroDBLiveCollector(limit: 10)
        #expect(collector.receive(response: try introDBHTTP(status: 200)))
        #expect(collector.receive(data: Data([0, 1, 2])))
        #expect(collector.receive(data: Data([3, 4, 5, 6, 7, 8, 9])))
        collector.complete(error: nil)
        let response = try await collector.result()
        #expect(response.statusCode == 200)
        #expect(response.data == Data((0..<10).map { UInt8($0) }))
    }

    @Test func oneByteOverTheLimitIsABadResponseOfThisClient() async throws {
        let collector = IntroDBLiveCollector(limit: 10)
        #expect(collector.receive(response: try introDBHTTP(status: 200)))
        #expect(collector.receive(data: Data(count: 10)))
        #expect(!collector.receive(data: Data(count: 1)), "der Auftrag wird abgebrochen")
        collector.complete(error: URLError(.cancelled))
        await #expect(throws: IntroDBError.badResponse) { try await collector.result() }
    }

    @Test func anAnnouncedOversizeFails() async throws {
        let collector = IntroDBLiveCollector(limit: IntroDBTransport.byteLimit)
        #expect(!collector.receive(response: try introDBResponse(length: Int64(IntroDBTransport.byteLimit) + 1)))
        collector.complete(error: URLError(.cancelled))
        await #expect(throws: IntroDBError.badResponse) { try await collector.result() }
    }

    @Test func aWrongSmallContentLengthDoesNotLiftTheLimit() async throws {
        let collector = IntroDBLiveCollector(limit: 10)
        #expect(collector.receive(response: try introDBResponse(length: 5)))
        #expect(!collector.receive(data: Data(count: 50)))
        collector.complete(error: nil)
        await #expect(throws: IntroDBError.badResponse) { try await collector.result() }
    }

    @Test func theCollectorReportsExactlyOnceAndKeepsRetryAfter() async throws {
        let collector = IntroDBLiveCollector(limit: 10)
        _ = collector.receive(response: try introDBHTTP(status: 429, headers: ["Retry-After": "120"]))
        collector.complete(error: nil)
        collector.complete(error: URLError(.timedOut))
        let response = try await collector.result()
        #expect(response.statusCode == 429)
        #expect(response.retryAfter == 120)
    }

    @Test func aFinishedSuccessInACancelledTaskIsACancellation() async throws {
        let collector = IntroDBLiveCollector(limit: 10)
        #expect(collector.receive(response: try introDBHTTP(status: 200)))
        collector.complete(error: nil)
        // Der Collector ist mit Erfolg fertig; ein abgebrochener Task, der danach wartet, meldet Abbruch —
        // dieselbe Form wie `IntroDBTransport.live` (`withTaskCancellationHandler`, dann `checkCancellation`).
        let waiting = Task { () -> IntroDBTransport.Response in
            withUnsafeCurrentTask { $0?.cancel() }
            let response = try await withTaskCancellationHandler {
                try await collector.result()
            } onCancel: {
                collector.cancel()
            }
            try Task.checkCancellation()
            return response
        }
        await #expect(throws: CancellationError.self) { try await waiting.value }
    }

    @Test func theLiveResponseOfACancelledTaskIsACancellationAndStartAfterCancelResumesNothing() async throws {
        let url = try #require(URL(string: "https://api.introdb.app/segments?imdb_id=tt0123456&season=1&episode=1"))
        let call = IntroDBTransport.live.prepare(URLRequest(url: url))
        let waiting = Task { () -> IntroDBTransport.Response in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await call.response()
        }
        await #expect(throws: CancellationError.self) { try await waiting.value }
        // `start` nach dem Abbruch legt keinen laufenden Auftrag mehr an (kein `resume`).
        call.start()
    }

    @Test func aCancelWinsOverALaterCompletionExactlyOnce() async throws {
        let collector = IntroDBLiveCollector(limit: 10)
        #expect(collector.receive(response: try introDBHTTP(status: 200)))
        collector.cancel()
        collector.complete(error: nil)
        await #expect(throws: CancellationError.self) { try await collector.result() }
        // Die Antwort ist einmalig: ein zweites Abholen wirft sofort, statt zu hängen.
        await #expect(throws: IntroDBError.invalidRequest) { try await collector.result() }
    }

    @Test func nothingIsSentBeforeStart() throws {
        let fake = IntroDBScriptedTransport()
        let url = try #require(URL(string: "https://api.introdb.app/segments?imdb_id=tt0123456&season=1&episode=1"))
        let call = fake.transport.prepare(URLRequest(url: url))
        #expect(fake.calls == 0)
        call.start()
        #expect(fake.calls == 1)
    }

    @Test func theLiveCollectorRefusesRedirects() async throws {
        let url = try #require(URL(string: "https://api.introdb.app/segments"))
        let session = URLSession(configuration: IntroDBTransport.makeSessionConfiguration())
        let task = session.dataTask(with: url)
        let target = try #require(URL(string: "https://evil.example/x"))
        let followed = await IntroDBLiveCollector(limit: 10).urlSession(
            session, task: task, willPerformHTTPRedirection: try introDBHTTP(status: 302, headers: ["Location": "https://evil.example/x"]),
            newRequest: URLRequest(url: target)
        )
        #expect(followed == nil)
        session.invalidateAndCancel()
    }

    @Test func theSessionIsEphemeralWithoutCookiesAndCache() {
        let configuration = IntroDBTransport.makeSessionConfiguration()
        #expect(configuration.urlCache == nil)
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.httpShouldSetCookies == false)
        #expect(configuration.timeoutIntervalForRequest == 8)
        // Ephemer: Die Konfiguration schreibt nichts auf die Platte.
        #expect(configuration.identifier == nil)
    }

    @Test func retryAfterReusesTheSecondsForm() {
        #expect(TMDBTransport.retryAfterSeconds("120") == 120)
        #expect(TMDBTransport.retryAfterSeconds("Wed, 21 Oct 2026 07:28:00 GMT") == nil)
    }
}

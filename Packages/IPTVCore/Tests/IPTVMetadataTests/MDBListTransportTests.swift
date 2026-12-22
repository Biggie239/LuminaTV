import Foundation
import Testing
@testable import IPTVMetadata

private struct MDBListBytes: AsyncSequence {
    typealias Element = UInt8
    let count: Int

    struct Iterator: AsyncIteratorProtocol {
        let count: Int
        var index = 0
        mutating func next() async -> UInt8? {
            guard index < count else { return nil }
            defer { index += 1 }
            return UInt8(truncatingIfNeeded: index)
        }
    }

    func makeAsyncIterator() -> Iterator { Iterator(count: count) }
}

/// Zeitlimit, Größen-Deckel und Kopfzeilen des MDBList-Transports (B-909).
@Suite struct MDBListTransportTests {
    @Test func theTimeoutIsEightSeconds() {
        #expect(MDBListTransport.requestTimeout == 8)
    }

    @Test func theLimitIs512KiB() {
        #expect(MDBListTransport.byteLimit == 512 * 1024)
    }

    @Test func aBodyUpToTheLimitIsReadCompletely() async throws {
        let data = try await MDBListTransport.readLimited(MDBListBytes(count: 10), expectedLength: 10, limit: 10, bufferSize: 3)
        #expect(data == Data((0..<10).map { UInt8($0) }))
    }

    @Test func oneByteOverTheLimitIsABadResponseOfThisClient() async {
        await #expect(throws: MDBListError.badResponse) {
            try await MDBListTransport.readLimited(MDBListBytes(count: 11), expectedLength: -1, limit: 10, bufferSize: 3)
        }
    }

    @Test func anAnnouncedOversizeFails() async {
        await #expect(throws: MDBListError.badResponse) {
            try await MDBListTransport.readLimited(
                MDBListBytes(count: 5), expectedLength: Int64(MDBListTransport.byteLimit) + 1
            )
        }
    }

    @Test func aWrongSmallContentLengthDoesNotLiftTheLimit() async {
        await #expect(throws: MDBListError.badResponse) {
            try await MDBListTransport.readLimited(MDBListBytes(count: 50), expectedLength: 5, limit: 10)
        }
    }

    @Test func integerHeadersAreParsedTolerantly() {
        #expect(MDBListTransport.integerHeader("1000") == 1000)
        #expect(MDBListTransport.integerHeader(" 42 ") == 42)
        #expect(MDBListTransport.integerHeader("0") == 0)
        #expect(MDBListTransport.integerHeader("1795478400") == 1_795_478_400)
        #expect(MDBListTransport.integerHeader("12.0") == 12)
        for bad in [nil, "", "  ", "abc", "-1", "-0.5", "nan", "inf", "1e400"] as [String?] {
            #expect(MDBListTransport.integerHeader(bad) == nil, "\(bad ?? "nil")")
        }
    }

    @Test func retryAfterReusesTheSecondsForm() {
        #expect(TMDBTransport.retryAfterSeconds("120") == 120)
        #expect(TMDBTransport.retryAfterSeconds("Wed, 21 Oct 2026 07:28:00 GMT") == nil)
    }

    @Test func aResponseKeepsTheRawQuotaHeaders() {
        let response = MDBListTransport.Response(
            statusCode: 200, data: Data(), rateLimitLimit: 1000, rateLimitRemaining: 7, rateLimitReset: 1_795_478_400
        )
        #expect(MDBListQuota(headersOf: response)?.remaining == 7)
        #expect(MDBListQuota(headersOf: MDBListTransport.Response(statusCode: 200, data: Data())) == nil)
    }
}

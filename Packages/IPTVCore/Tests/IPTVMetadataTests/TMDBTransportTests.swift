import Foundation
import Testing
@testable import IPTVMetadata

private final class TMDBReadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() { lock.withLock { value += 1 } }
    var count: Int { lock.withLock { value } }
}

/// Liefert die Bytes **erst beim Abruf** und zählt jeden — ein `AsyncStream` füllte seinen Puffer schon beim Anlegen.
private struct TMDBCountingBytes: AsyncSequence {
    typealias Element = UInt8
    let count: Int
    let counter: TMDBReadCounter?

    func makeAsyncIterator() -> TMDBCountingIterator { TMDBCountingIterator(count: count, counter: counter) }
}

private struct TMDBCountingIterator: AsyncIteratorProtocol {
    let count: Int
    let counter: TMDBReadCounter?
    var index = 0

    mutating func next() async -> UInt8? {
        guard index < count else { return nil }
        counter?.increment()
        defer { index += 1 }
        return UInt8(truncatingIfNeeded: index)
    }
}

/// Gedeckeltes Lesen und `Retry-After` des TMDB-Transports (B-902).
@Suite struct TMDBTransportTests {
    private func stream(_ count: Int, counter: TMDBReadCounter? = nil) -> TMDBCountingBytes {
        TMDBCountingBytes(count: count, counter: counter)
    }

    @Test func theLimitIsFourMebibytes() {
        #expect(TMDBTransport.byteLimit == 4 * 1024 * 1024)
    }

    @Test func aBodyUpToTheLimitIsReadCompletely() async throws {
        let data = try await TMDBTransport.readLimited(stream(10), expectedLength: 10, limit: 10, bufferSize: 3)
        #expect(data == Data((0..<10).map { UInt8($0) }))
    }

    @Test func oneByteOverTheLimitFails() async {
        await #expect(throws: TMDBError.badResponse) {
            try await TMDBTransport.readLimited(stream(11), expectedLength: -1, limit: 10, bufferSize: 3)
        }
    }

    @Test func aWrongSmallContentLengthDoesNotLiftTheLimit() async {
        await #expect(throws: TMDBError.badResponse) {
            try await TMDBTransport.readLimited(stream(50), expectedLength: 5, limit: 10)
        }
    }

    @Test func anAnnouncedOversizeFailsBeforeTheFirstByte() async {
        let counter = TMDBReadCounter()
        await #expect(throws: TMDBError.badResponse) {
            try await TMDBTransport.readLimited(stream(5, counter: counter), expectedLength: 11, limit: 10)
        }
        #expect(counter.count == 0, "Die Folge darf nicht einmal angefangen werden.")
    }

    @Test func anEmptyBodyIsEmptyData() async throws {
        let data = try await TMDBTransport.readLimited(stream(0), expectedLength: 0, limit: 10)
        #expect(data.isEmpty)
    }

    @Test(arguments: [("30", 30.0), (" 5 ", 5.0), ("0", 0.0), ("120", 120.0)])
    func retryAfterAcceptsSeconds(_ header: String, _ expected: TimeInterval) {
        #expect(TMDBTransport.retryAfterSeconds(header) == expected)
    }

    @Test(arguments: ["-1", "1.5", "Wed, 21 Oct 2015 07:28:00 GMT", "", "abc"])
    func retryAfterIgnoresEverythingElse(_ header: String) {
        #expect(TMDBTransport.retryAfterSeconds(header) == nil)
    }

    @Test func retryAfterWithoutAHeaderIsNil() {
        #expect(TMDBTransport.retryAfterSeconds(nil) == nil)
    }
}

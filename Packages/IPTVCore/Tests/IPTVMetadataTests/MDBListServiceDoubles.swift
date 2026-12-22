import Foundation
@testable import IPTVMetadata

/// Zweiter erfundener Schlüssel, um einen Schlüsselwechsel nachzustellen.
let mdblistOtherTestKey = "zzkey9otherkey8only7fake6"

/// Wanduhr, monotone Zeit und Wartefunktion von Hand — nichts davon wartet wirklich.
final class MDBListTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var wallValue: Date
    private var monoValue: TimeInterval = 1_000
    private var recordedSleeps: [TimeInterval] = []
    private var sleepHook: (@Sendable (TimeInterval) async throws -> Void)?

    init(wall: Date = MDBListTestClock.start) { wallValue = wall }

    /// 2027-01-15 08:00 UTC.
    static let start = Date(timeIntervalSince1970: 1_800_000_000)

    var now: Date { lock.withLock { wallValue } }
    var sleeps: [TimeInterval] { lock.withLock { recordedSleeps } }

    /// Beide Uhren laufen weiter.
    func advance(_ seconds: TimeInterval) {
        lock.withLock {
            wallValue = wallValue.addingTimeInterval(seconds)
            monoValue += seconds
        }
    }

    /// Nur die Wanduhr springt (zurückgestellte oder umgestellte Uhr); die monotone Zeit läuft ungestört.
    func setWall(_ date: Date) { lock.withLock { wallValue = date } }

    func onSleep(_ hook: @escaping @Sendable (TimeInterval) async throws -> Void) {
        lock.withLock { sleepHook = hook }
    }

    var clock: MDBListClock {
        MDBListClock(
            wall: { [self] in now },
            monotonic: { [self] in lock.withLock { monoValue } },
            sleep: { [self] seconds in
                let hook = lock.withLock { () -> (@Sendable (TimeInterval) async throws -> Void)? in
                    recordedSleeps.append(seconds)
                    return sleepHook
                }
                try await hook?(seconds)
            }
        )
    }
}

/// Übergabepunkt ohne Zeitbezug: Wer `wait()` ruft, zählt als eingetroffen und hängt, bis `open()` kommt oder
/// sein Task abgebrochen wird.
actor MDBListTestLatch {
    private var isOpen = false
    private var arrivals = 0
    private var waiters: [UInt64: CheckedContinuation<Void, Error>] = [:]
    private var arrivalWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private var nextID: UInt64 = 0

    var arrived: Int { arrivals }

    func wait() async throws {
        arrivals += 1
        let ready = arrivalWaiters.filter { $0.count <= arrivals }
        arrivalWaiters.removeAll { $0.count <= arrivals }
        for entry in ready { entry.continuation.resume() }
        if isOpen { return }
        let id = nextID
        nextID += 1
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if isOpen {
                    continuation.resume()
                } else {
                    waiters[id] = continuation
                }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func cancel(_ id: UInt64) {
        waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }

    func open() {
        isOpen = true
        let all = waiters
        waiters.removeAll()
        for continuation in all.values { continuation.resume() }
    }

    /// Kehrt zurück, sobald mindestens `count` Aufrufer eingetroffen sind.
    func waitForArrivals(_ count: Int) async {
        if arrivals >= count { return }
        await withCheckedContinuation { continuation in
            arrivalWaiters.append((count, continuation))
        }
    }
}

/// Wartet ohne Uhr, bis eine Bedingung gilt (Übergabepunkte des Gates).
func mdblistEventually(_ condition: @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<200_000 {
        if await condition() { return true }
        await Task.yield()
    }
    return false
}

/// Transport mit Skript: zählt Abrufe je Art, misst die Gleichzeitigkeit und hängt auf Wunsch an einem Latch.
final class MDBListScriptedTransport: @unchecked Sendable {
    typealias Reply = @Sendable (URL) async throws -> MDBListTransport.Response

    private let lock = NSLock()
    private var seen: [URL] = []
    private var inFlight = 0
    private var peak = 0
    private var replyValue: Reply
    private var latchValue: MDBListTestLatch?

    init(_ reply: @escaping Reply = { _ in MDBListScriptedTransport.title() }) { replyValue = reply }

    func setReply(_ reply: @escaping Reply) { lock.withLock { replyValue = reply } }
    func setLatch(_ latch: MDBListTestLatch?) { lock.withLock { latchValue = latch } }

    var urls: [URL] { lock.withLock { seen } }
    var titleCalls: Int { urls.filter { $0.path.hasPrefix("/tmdb/") }.count }
    var accountCalls: Int { urls.filter { $0.path == "/user" }.count }
    var peakInFlight: Int { lock.withLock { peak } }

    var transport: MDBListTransport {
        MDBListTransport { [self] url in
            let (reply, latch) = lock.withLock { () -> (Reply, MDBListTestLatch?) in
                seen.append(url)
                inFlight += 1
                peak = max(peak, inFlight)
                return (replyValue, latchValue)
            }
            do {
                try await latch?.wait()
                let response = try await reply(url)
                lock.withLock { inFlight -= 1 }
                return response
            } catch {
                lock.withLock { inFlight -= 1 }
                throw error
            }
        }
    }

    // MARK: - Antworten

    static let resetUnix = 1_800_000_000 + 6 * 3_600

    static func title(
        json: String = MDBListFixtures.movie, status: Int = 200, retryAfter: TimeInterval? = nil,
        limit: Int? = 1_000, remaining: Int? = 900, reset: Int? = resetUnix
    ) -> MDBListTransport.Response {
        MDBListTransport.Response(
            statusCode: status, data: Data(json.utf8), retryAfter: retryAfter,
            rateLimitLimit: limit, rateLimitRemaining: remaining, rateLimitReset: reset
        )
    }

    static func account(
        username: String = "erfundener_nutzer", remaining: Int = 997, reset: Int = resetUnix
    ) -> MDBListTransport.Response {
        MDBListTransport.Response(
            statusCode: 200, data: Data(MDBListFixtures.account(username: username, remaining: remaining, reset: reset).utf8)
        )
    }

    static func status(
        _ code: Int, retryAfter: TimeInterval? = nil, limit: Int? = nil, remaining: Int? = nil, reset: Int? = nil
    ) -> MDBListTransport.Response {
        MDBListTransport.Response(
            statusCode: code, data: Data("{}".utf8), retryAfter: retryAfter,
            rateLimitLimit: limit, rateLimitRemaining: remaining, rateLimitReset: reset
        )
    }
}

/// Zählt Aufrufe aus einer `@Sendable`-Closure.
final class MDBListCallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
    var value: Int { lock.withLock { count } }
}

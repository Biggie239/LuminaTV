import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Hält eine Antwort des Test-Transports fest, bis der Test den Task abgebrochen hat — die Antwort
/// kommt also **nach** dem Abbruch an, wie bei einer weggescrollten Kachel. Der Transport ignoriert
/// den Abbruch bewusst (kein Cancellation-Handler): So gelangt die Antwort bis in den Lookup.
final class TMDBLateReplyGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var arrived = false
    private var released = false

    /// Im Transport: meldet das Eintreffen der Anfrage und wartet auf die Freigabe.
    func pass() async {
        lock.withLock { arrived = true }
        await withCheckedContinuation { (next: CheckedContinuation<Void, Never>) in
            let resumeNow = lock.withLock {
                if released { return true }
                continuation = next
                return false
            }
            if resumeNow { next.resume() }
        }
    }

    var hasArrived: Bool { lock.withLock { arrived } }

    func release() {
        let waiting: CheckedContinuation<Void, Never>? = lock.withLock {
            released = true
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume()
    }
}

/// Nach **jedem** Netz-Rücklauf des Lookups (Erfolg wie Fehler) wird der Abbruch geprüft, bevor das
/// Ergebnis ausgewertet, eine Nummer als tot vermerkt, eine Kennung zurückgewiesen oder eine Zeile
/// gespeichert wird (B-923: Abbruch setzt Zustand). Je Rücklauf-Stelle ein Test.
@Suite struct TMDBLookupLateReplyTests {
    private typealias Fixture = TMDBStoreFixture
    private typealias Bed = TMDBLoaderBed

    private static let name = "Bilinmeyen Film"
    private static let prefixed = "TR - Bilinmeyen Film"
    private static let notFoundBody = #"{"status_code":34,"success":false}"#

    private enum Step { case firstSearch, secondSearch, detail }

    /// Alle Antworten sind Erfolge (Erstsuche leer oder mit Treffer, Zweitsuche mit Treffer 105, Abruf);
    /// nur `gated` wartet auf die Freigabe und trägt gegebenenfalls einen eigenen Status.
    private func router(
        gate: TMDBLateReplyGate, gated: Step, status: Int = 200, body: String? = nil, firstHit: Bool = false
    ) -> TMDBRoutedTransport {
        let router = TMDBRoutedTransport()
        let hit = Bed.search(Bed.searchHit(105, Self.name, year: 1985))
        router.route("/3/search/movie") { url in
            let step: Step = url.tmdbQuery["language"] == "tr" ? .secondSearch : .firstSearch
            let isGated = step == gated
            if isGated { await gate.pass() }
            let fallback = (step == .secondSearch || firstHit) ? hit : Bed.emptySearch
            return TMDBTransport.Response(
                statusCode: isGated ? status : 200, data: Data(((isGated ? body : nil) ?? fallback).utf8), retryAfter: nil
            )
        }
        router.route("/3/movie/") { url in
            if gated == .detail { await gate.pass() }
            let id = Int(url.lastPathComponent) ?? 0
            let fallback = Bed.detail(id, Self.name, year: 1985)
            return TMDBTransport.Response(
                statusCode: gated == .detail ? status : 200,
                data: Data(((gated == .detail ? body : nil) ?? fallback).utf8), retryAfter: nil
            )
        }
        return router
    }

    // swiftlint:disable large_tuple
    private func make(
        _ router: TMDBRoutedTransport
    ) throws -> (lookup: TMDBLookup, store: TMDBTitleStore, container: ModelContainer) {
    // swiftlint:enable large_tuple
        let (store, container) = try Fixture.makeStore()
        let access = TMDBAccess.test(router, gate: .test(defaultThrottlePause: .milliseconds(10)), language: .german)
        return (TMDBLookup(access: access, store: store), store, container)
    }

    private func rows(_ container: ModelContainer) throws -> [CachedTMDBTitle] {
        try ModelContext(container).fetch(FetchDescriptor<CachedTMDBTitle>())
    }

    /// Startet die Arbeit, bricht sie ab, sobald die gehaltene Anfrage eingetroffen ist, und gibt dann
    /// die Antwort frei. Erwartet: ein Abbruch, kein Ergebnis und kein anderer Fehler.
    private func cancelWhileReplyIsPending(
        _ gate: TMDBLateReplyGate, _ work: @escaping @Sendable () async throws -> Void
    ) async throws {
        let task = Task { try await work() }
        var waited = 0
        while !gate.hasArrived, waited < 2_000 {
            try await Task.sleep(for: .milliseconds(5))
            waited += 1
        }
        #expect(gate.hasArrived, "Die gehaltene Anfrage ist nie eingetroffen.")
        task.cancel()
        gate.release()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    private func fullBody() throws -> String { String(bytes: try tmdbFixture("tmdb2-movie-full"), encoding: .utf8) ?? "" }

    // MARK: - Suchen

    @Test func anEmptyFirstSearchReplyAfterCancellationIsNoMiss() async throws {
        let gate = TMDBLateReplyGate()
        let router = router(gate: gate, gated: .firstSearch)
        let (lookup, _, container) = try make(router)
        let id = try Fixture.identity(Self.name, .movie)

        try await cancelWhileReplyIsPending(gate) { _ = try await lookup.resolve(id) }

        #expect(router.count(prefix: "/3/search/movie") == 1)
        #expect(try rows(container).isEmpty)
    }

    @Test func aFirstSearchHitAfterCancellationIsNotStored() async throws {
        let gate = TMDBLateReplyGate()
        let router = router(gate: gate, gated: .firstSearch, firstHit: true)
        let (lookup, _, container) = try make(router)
        let id = try Fixture.identity(Self.name, .movie)

        try await cancelWhileReplyIsPending(gate) { _ = try await lookup.resolve(id) }

        #expect(try rows(container).isEmpty)
    }

    @Test func anEmptySecondSearchReplyAfterCancellationIsNoMiss() async throws {
        let gate = TMDBLateReplyGate()
        let router = router(gate: gate, gated: .secondSearch, body: Bed.emptySearch)
        let (lookup, _, container) = try make(router)
        let id = try Fixture.identity(Self.prefixed, .movie)

        try await cancelWhileReplyIsPending(gate) { _ = try await lookup.resolve(id) }

        #expect(router.count(prefix: "/3/movie") == 0)
        #expect(try rows(container).isEmpty)
    }

    // MARK: - Abruf nach der Zweitsuche und nach der Erstsuche (fetchRecordingDeadID)

    @Test func aFollowUpCallReplyAfterCancellationIsNotStored() async throws {
        let gate = TMDBLateReplyGate()
        let router = router(gate: gate, gated: .detail)
        let (lookup, _, container) = try make(router)
        let id = try Fixture.identity(Self.prefixed, .movie)

        try await cancelWhileReplyIsPending(gate) { _ = try await lookup.resolve(id) }

        #expect(try rows(container).isEmpty)
    }

    @Test func aFollowUp404AfterCancellationIsACancellation() async throws {
        let gate = TMDBLateReplyGate()
        let router = router(gate: gate, gated: .detail, status: 404, body: Self.notFoundBody)
        let (lookup, _, container) = try make(router)
        let id = try Fixture.identity(Self.prefixed, .movie)

        try await cancelWhileReplyIsPending(gate) { _ = try await lookup.resolve(id) }

        #expect(try rows(container).isEmpty)
    }

    @Test func aFullDetailReplyAfterTheFirstSearchAndCancellationIsNotStored() async throws {
        let gate = TMDBLateReplyGate()
        let router = router(gate: gate, gated: .detail, body: try fullBody(), firstHit: true)
        let (lookup, _, container) = try make(router)
        let id = try Fixture.identity(Self.name, .movie)

        try await cancelWhileReplyIsPending(gate) { _ = try await lookup.resolve(id, requiresFullDetails: true) }

        #expect(try rows(container).isEmpty)
    }

    @Test func aFullDetail404AfterTheFirstSearchAndCancellationIsACancellation() async throws {
        let gate = TMDBLateReplyGate()
        let router = router(gate: gate, gated: .detail, status: 404, body: Self.notFoundBody, firstHit: true)
        let (lookup, _, container) = try make(router)
        let id = try Fixture.identity(Self.name, .movie)

        try await cancelWhileReplyIsPending(gate) { _ = try await lookup.resolve(id, requiresFullDetails: true) }

        #expect(try rows(container).isEmpty)
    }

    // MARK: - Anbieter-Kennung (resolveByProviderID)

    @Test func aProviderIDReplyAfterCancellationIsNotStored() async throws {
        let gate = TMDBLateReplyGate()
        let router = router(gate: gate, gated: .detail)
        let (lookup, _, container) = try make(router)
        let id = try Fixture.identity(Self.name, .movie, id: 603)

        try await cancelWhileReplyIsPending(gate) { _ = try await lookup.resolve(id) }

        #expect(try rows(container).isEmpty)
    }

    @Test func aProviderID404AfterCancellationRejectsNothing() async throws {
        let gate = TMDBLateReplyGate()
        let router = router(gate: gate, gated: .detail, status: 404, body: Self.notFoundBody)
        let (lookup, _, container) = try make(router)
        let id = try Fixture.identity(Self.name, .movie, id: 603)
        let log = TMDBEventLog()

        try await cancelWhileReplyIsPending(gate) {
            _ = try await lookup.resolve(id, onRejectedProviderKey: { _ in log.append("rejected") })
        }

        #expect(log.events.isEmpty, "Ein Abbruch weist die Kennung nicht zurück.")
        #expect(router.count(prefix: "/3/search") == 0)
        #expect(try rows(container).isEmpty)
    }

    // MARK: - Vervollständigung einer Teilzeile (completeFullDetails)

    @Test func aCompletionReplyAfterCancellationLeavesThePartialRow() async throws {
        let gate = TMDBLateReplyGate()
        let router = router(gate: gate, gated: .detail, body: try fullBody())
        let (lookup, store, container) = try make(router)
        let id = try Fixture.identity("The Matrix", .movie, id: 603)
        try await store.store(Fixture.details(603, full: false), searchKey: id.searchKey)

        try await cancelWhileReplyIsPending(gate) { _ = try await lookup.resolve(id, requiresFullDetails: true) }

        let stored = try rows(container)
        #expect(stored.count == 1)
        #expect(stored.first?.hasFullDetails == false)
    }

    @Test func aCompletion404AfterCancellationRejectsNothing() async throws {
        let gate = TMDBLateReplyGate()
        let router = router(gate: gate, gated: .detail, status: 404, body: Self.notFoundBody)
        let (lookup, store, container) = try make(router)
        let id = try Fixture.identity("The Matrix", .movie, id: 603)
        try await store.store(Fixture.details(603, full: false), searchKey: id.searchKey)
        let log = TMDBEventLog()

        try await cancelWhileReplyIsPending(gate) {
            _ = try await lookup.resolve(id, requiresFullDetails: true, onRejectedProviderKey: { _ in log.append("rejected") })
        }

        #expect(log.events.isEmpty)
        #expect(router.count(prefix: "/3/search") == 0)
        #expect(try rows(container).count == 1)
    }

    // MARK: - Ergänzungsabruf der Detailseite (supplement)

    @Test func aSupplementReplyAfterCancellationLeavesTheStoredRow() async throws {
        let gate = TMDBLateReplyGate()
        let router = router(gate: gate, gated: .detail, body: try fullBody())
        let (lookup, store, container) = try make(router)
        let id = try Fixture.identity("The Matrix", .movie, id: 603)
        try await store.store(Fixture.details(603, full: true), searchKey: id.searchKey)
        let before = try rows(container).first?.fetchedAt

        try await cancelWhileReplyIsPending(gate) { _ = try await lookup.resolveForDetail(id) }

        #expect(try rows(container).first?.fetchedAt == before, "Die Zeile wurde nicht neu geschrieben.")
    }

    @Test func aSupplement404AfterCancellationRejectsNothing() async throws {
        let gate = TMDBLateReplyGate()
        let router = router(gate: gate, gated: .detail, status: 404, body: Self.notFoundBody)
        let (lookup, store, _) = try make(router)
        let id = try Fixture.identity("The Matrix", .movie, id: 603)
        try await store.store(Fixture.details(603, full: true), searchKey: id.searchKey)
        let log = TMDBEventLog()

        try await cancelWhileReplyIsPending(gate) {
            _ = try await lookup.resolveForDetail(id, onRejectedProviderKey: { _ in log.append("rejected") })
        }

        #expect(log.events.isEmpty, "Ein Abbruch weist die Kennung nicht zurück.")
        #expect(router.count(prefix: "/3/search") == 0, "Nach dem Abbruch läuft keine Folgesuche.")
    }

    // MARK: - Allgemeine Fehlerrückläufe (HTTP 500 nach dem Abbruch)

    @Test func aLateGeneralErrorInResolveStepsIsACancellationEvenWithAStoredPartialRow() async throws {
        let gate = TMDBLateReplyGate()
        let router = router(gate: gate, gated: .firstSearch, status: 500, body: "{}")
        router.respond("/3/movie/999", status: 404, json: Self.notFoundBody)
        let (lookup, store, container) = try make(router)
        let id = try Fixture.identity(Self.name, .movie, id: 999)
        // Nach der Zurückweisung der Kennung bleibt diese Namens-Teilzeile als Rückfall bereit.
        try await store.store(Fixture.details(106, full: false), searchKey: id.searchKey)

        try await cancelWhileReplyIsPending(gate) { _ = try await lookup.resolve(id, requiresFullDetails: true) }

        #expect(router.count(prefix: "/3/search/movie") == 1)
        #expect(try rows(container).count == 1)
    }

    @Test func aLateGeneralErrorInResolveFromCacheIsACancellation() async throws {
        let gate = TMDBLateReplyGate()
        let router = router(gate: gate, gated: .detail, status: 500, body: "{}")
        let (lookup, store, container) = try make(router)
        let id = try Fixture.identity("The Matrix", .movie, id: 603)
        try await store.store(Fixture.details(603, full: false), searchKey: id.searchKey)

        try await cancelWhileReplyIsPending(gate) { _ = try await lookup.resolve(id, requiresFullDetails: true) }

        let stored = try rows(container)
        #expect(stored.count == 1)
        #expect(stored.first?.hasFullDetails == false)
    }

    @Test func aLateGeneralErrorInSupplementIsACancellation() async throws {
        let gate = TMDBLateReplyGate()
        let router = router(gate: gate, gated: .detail, status: 500, body: "{}")
        let (lookup, store, _) = try make(router)
        let id = try Fixture.identity("The Matrix", .movie, id: 603)
        try await store.store(Fixture.details(603, full: true), searchKey: id.searchKey)

        try await cancelWhileReplyIsPending(gate) { _ = try await lookup.resolveForDetail(id) }

        #expect(router.count(prefix: "/3/search") == 0)
    }
}

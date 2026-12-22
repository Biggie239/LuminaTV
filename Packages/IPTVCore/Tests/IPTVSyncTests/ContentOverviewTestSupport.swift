import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// Hilfen für die Tests der Übersicht „Inhalt" (B-906): Fixtures, ein anhaltbarer Leser und Schreiber
/// sowie ein Sperr-Double. Kein Zeitschlaf — alles läuft über Signale.
enum OverviewFixture {
    static func list(
        recognized: Bool = true, locked: Set<HiddenGroupKey> = [], exempt: Set<HiddenGroupKey> = []
    ) -> ContentLockList {
        ContentLockList(locksRecognizedAdult: recognized, lockedGroups: locked, exemptGroups: exempt)!
    }

    static func enforced(
        _ list: ContentLockList, catalog: Int = 0
    ) -> ContentLockEpoch {
        ContentLockEpoch(scope: ContentLockScope(snapshot: .enforced(list)), catalog: catalog)
    }

    static func unlocked(_ list: ContentLockList) -> ContentLockEpoch {
        ContentLockEpoch(scope: ContentLockScope(snapshot: .unlocked, marking: list), catalog: 0)
    }

    static func key(_ source: UUID, _ title: String?, _ kind: ChannelKind = .vod) -> HiddenGroupKey {
        HiddenGroupKey(sourceID: source, kind: kind, groupTitle: title)
    }

    static func row(
        _ source: UUID, _ title: String?, hidden: Bool = false, lock: ContentOverviewRow.LockState = .none,
        recognized: Bool = false
    ) -> ContentOverviewRow {
        ContentOverviewRow(
            key: key(source, title), channelCount: 10, isHidden: hidden, lockState: lock, isRecognized: recognized
        )
    }

    static func listing(
        _ rows: [ContentOverviewRow], total: Int? = nil, offset: Int = 0, hidden: Int = 0
    ) -> ContentOverviewListing {
        ContentOverviewListing(rows: rows, offset: offset, totalCount: total ?? rows.count, hiddenCount: hidden)
    }

    /// Legt Gruppenzeilen (Generation `nil`, wie ohne Import) und die Quelle an.
    static func seed(
        _ container: ModelContainer, source: UUID, kind: ChannelKind = .vod, groups: [(String?, Int)],
        adult: [String: Int] = [:]
    ) throws {
        try seedSource(sourceID: source, in: container)
        let context = ModelContext(container)
        for (title, count) in groups {
            context.insert(CachedChannelGroup(
                sourceID: source, kind: kind, groupTitle: title, channelCount: count,
                adultChannelCount: title.flatMap { adult[$0] } ?? 0
            ))
        }
        try context.save()
    }
}

/// Ein Zustandswert, den ein `@Sendable`-Closure liest, während der Test ihn ändert.
final class ScopeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: ContentLockScope
    private(set) var reads = 0

    init(_ value: ContentLockScope) { self.value = value }

    func set(_ new: ContentLockScope) { lock.withLock { value = new } }
    func read() -> ContentLockScope { lock.withLock { reads += 1; return value } }
}

/// Obergrenze für jedes Warten der Übersichts-Tests. Keine Bedingung wartet unbegrenzt: Bleibt sie aus,
/// endet das Warten mit einem Testfehler statt mit dem 480-Sekunden-Wächter des Testskripts.
enum OverviewWait {
    static let limit: Duration = .seconds(10)

    /// Wartet bedingungsgesteuert (kurze Pausen, kein Festzeit-Schlaf) bis `condition` gilt; `false` bei Ablauf.
    static func until(
        isolation: isolated (any Actor)? = #isolation, _ condition: () async -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: limit)
        while !(await condition()) {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return true
    }
}

/// Ein Tor, das ein Test öffnet. `wait()` ist begrenzt: Wird es nie geöffnet, kehrt es nach
/// `OverviewWait.limit` zurück, damit kein Schreiber oder Leser für immer hängt.
actor Latch {
    private var isOpen = false

    func wait() async {
        _ = await OverviewWait.until { isOpen }
    }

    func open() { isOpen = true }
}

/// Leser, dessen Antworten der Test einzeln anhält und freigibt.
actor HeldReader: ContentOverviewReading {
    struct Call: Equatable {
        let sourceID: UUID
        let kind: ChannelKind
        let locks: ContentLockScope
        let offset: Int
        let limit: Int
    }

    private(set) var calls: [Call] = []
    private var pending: [Int: CheckedContinuation<ContentOverviewListing, any Error>] = [:]
    private var immediate: ContentOverviewListing?

    /// Antwortet ab jetzt sofort mit dieser Liste.
    func autoReply(_ listing: ContentOverviewListing?) { immediate = listing }

    func contentOverview(
        sourceID: UUID, kind: ChannelKind, locks: ContentLockScope, offset: Int, limit: Int
    ) async throws -> ContentOverviewListing {
        let index = calls.count
        calls.append(Call(sourceID: sourceID, kind: kind, locks: locks, offset: offset, limit: limit))
        if let immediate { return immediate }
        // Eine nie beantwortete Lesung endet nach der Obergrenze mit einem Fehler statt zu hängen.
        Task { [weak self] in
            try? await Task.sleep(for: OverviewWait.limit * 3)
            await self?.fail(index, OverviewWriteError())
        }
        return try await withCheckedThrowingContinuation { pending[index] = $0 }
    }

    func waitForCalls(_ count: Int) async {
        let reached = await OverviewWait.until { calls.count >= count }
        if !reached { Issue.record("Leser: \(count) Aufrufe nicht erreicht (\(calls.count))") }
    }

    func reply(_ index: Int, _ listing: ContentOverviewListing) { pending.removeValue(forKey: index)?.resume(returning: listing) }
    func fail(_ index: Int, _ error: any Error) { pending.removeValue(forKey: index)?.resume(throwing: error) }
}

struct OverviewWriteError: Error {}

/// Schreiber, der Aufrufe festhält und auf Wunsch anhält oder scheitert.
actor HeldWriter: ContentOverviewHiddenWriting {
    private(set) var singles: [(Bool, HiddenGroupKey)] = []
    private(set) var bulks: [Bool] = []
    /// Sammel-Läufe, die nach dem Tor tatsächlich geschrieben hätten.
    private(set) var bulkWrites: [Bool] = []
    /// Die Schlüsselsätze der Aufrufe (`nil` = ohne Bestätigung).
    private(set) var bulkKeys: [Set<HiddenGroupKey>?] = []
    private var gate: Latch?
    private var failing = false
    private var failure: (any Error)?
    /// Was die Schreibwege als „geändert" melden (Vorgabe: ja).
    private var changed = true
    func setChanged(_ value: Bool) { changed = value }
    func setFailure(_ error: (any Error)?) { failure = error }

    func hold(_ latch: Latch?) { gate = latch }
    func setFailing(_ value: Bool) { failing = value }

    func setHidden(
        _ hidden: Bool, key: HiddenGroupKey, locks: @Sendable () async -> ContentLockScope
    ) async throws -> Bool {
        singles.append((hidden, key))
        if let gate { await gate.wait() }
        if let failure { throw failure }
        if failing { throw OverviewWriteError() }
        return changed
    }

    func setAllHidden(
        _ hidden: Bool, sourceID: UUID, kind: ChannelKind, confirmedKeys: Set<HiddenGroupKey>?,
        locks: @Sendable () async -> ContentLockScope
    ) async throws -> Int {
        bulks.append(hidden)
        bulkKeys.append(confirmedKeys)
        if let gate { await gate.wait() }
        // Wie das Repository: Erst nach dem Warten am Tor wird der Sperrstand gefragt; „alles gesperrt“ schreibt nichts.
        let scope = await locks()
        if case .lockEverything = scope.snapshot { return 0 }
        bulkWrites.append(hidden)
        if let failure { throw failure }
        if failing { throw OverviewWriteError() }
        return changed ? 1 : 0
    }

    func waitForBulks(_ count: Int) async {
        let reached = await OverviewWait.until { bulks.count >= count }
        if !reached { Issue.record("Schreiber: \(count) Sammel-Aufrufe nicht erreicht (\(bulks.count))") }
    }

    func waitForSingles(_ count: Int) async {
        let reached = await OverviewWait.until { singles.count >= count }
        if !reached { Issue.record("Schreiber: \(count) Einzel-Aufrufe nicht erreicht (\(singles.count))") }
    }
}

/// Sperr-Double mit frei setzbarer Epoche.
@MainActor
final class FakeOverviewLocking: ContentOverviewLocking {
    var lockEpoch: ContentLockEpoch
    var canOfferLocking = true
    var sessionEpoch = 0
    var lockWriteFailure: ParentalLockWriteFailure?
    var closeResult = true
    var openResult = true
    /// Wird beim Schreiben ausgeführt (z. B. um mitten im Schreiben wieder zu sperren).
    var onWrite: (@MainActor () -> Void)?
    private(set) var closed: [(HiddenGroupKey, Bool)] = []
    private(set) var opened: [(HiddenGroupKey, Bool)] = []
    private(set) var removed: [HiddenGroupKey] = []
    var removeResult = true

    init(_ epoch: ContentLockEpoch) { lockEpoch = epoch }

    func closeLock(group key: HiddenGroupKey, isRecognized: Bool) async -> Bool {
        closed.append((key, isRecognized))
        onWrite?()
        return closeResult
    }

    func openLock(group key: HiddenGroupKey, isRecognized: Bool) async -> Bool {
        opened.append((key, isRecognized))
        onWrite?()
        return openResult
    }

    func removeLock(group key: HiddenGroupKey) async -> Bool {
        removed.append(key)
        onWrite?()
        return removeResult
    }

    func dismissLockWriteFailure() { lockWriteFailure = nil }
}

/// Ein Speicher samt anhaltbarem Leser, Schreiber und Sperr-Double.
@MainActor
struct OverviewStoreRig {
    let reader = HeldReader()
    let writer = HeldWriter()
    let locking: FakeOverviewLocking
    let store: ContentOverviewStore

    init(epoch: ContentLockEpoch = .off) {
        let locking = FakeOverviewLocking(epoch)
        self.locking = locking
        store = ContentOverviewStore(reader: reader, writer: writer, locking: locking)
    }
}

import Testing
import Foundation
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// **Der Seitenleser der Senderliste** (B-905 PR 5d, Plan §23.6, Alphabet V-03, V-04, V-05, V-08).
///
/// Alle Warteschleifen haben einen Zeitdeckel (Fehlschlag statt Hängen; die CI bricht nach 480 s ab).
@MainActor
@Suite struct NowNextPageReaderTests {
    private typealias Lookup = LiveProgrammeLayout.ChannelLookup

    private func lookup(_ id: String) throws -> Lookup {
        try #require(LiveProgrammeLayout.channelLookup(tvgID: id, name: "Sender \(id)", shiftSeconds: nil))
    }

    nonisolated private static let version = EPGReadVersion(stores: [])
    nonisolated private static let programme = NowNext(
        now: ProgrammeInfo(title: "Jetzt", start: Date(timeIntervalSince1970: 0), stop: Date(timeIntervalSince1970: 60)),
        next: nil
    )

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var batches: [[Lookup]] = []
        private var active = 0
        private var peak = 0
        var recorded: [[Lookup]] { lock.withLock { batches } }
        var peakActive: Int { lock.withLock { peak } }
        func enter(_ lookups: [Lookup]) { lock.withLock { batches.append(lookups); active += 1; peak = max(peak, active) } }
        func leave() { lock.withLock { active -= 1 } }
    }

    private actor Gate {
        private var isOpen = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func wait() async {
            if isOpen { return }
            await withCheckedContinuation { waiting.append($0) }
        }
        func open() {
            isOpen = true
            let all = waiting
            waiting.removeAll()
            for continuation in all { continuation.resume() }
        }
    }

    private func reader(
        _ recorder: Recorder, gate: Gate? = nil, fail: Bool = false, maxBatch: Int = 64
    ) -> NowNextPageReader {
        NowNextPageReader(window: .milliseconds(20), maxBatch: maxBatch) { lookups, _ in
            recorder.enter(lookups)
            defer { recorder.leave() }
            await gate?.wait()
            if fail { throw EPGIconTestError.injected }
            return ProgrammeNowNextBatchRead(
                results: Dictionary(uniqueKeysWithValues: lookups.map { ($0, Self.programme) }), version: Self.version
            )
        }
    }

    /// Wartet begrenzt (Zahl der Versuche, keine Wanduhr-Schwelle) auf eine Bedingung.
    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<2_000 {
            if condition() { return true }
            await Task.yield()
        }
        return condition()
    }

    @Test func questionsWithinTheWindowBecomeOneRead() async throws {
        let recorder = Recorder()
        let reader = reader(recorder)
        let lookups = try ["a", "b", "c", "d"].map(lookup)
        let tasks = lookups.map { lookup in Task { @MainActor in await reader.answer(for: lookup, at: .now) } }
        var answers: [NowNextPageAnswer] = []
        for task in tasks { answers.append(await task.value) }
        #expect(recorder.recorded.count == 1)
        #expect(Set(recorder.recorded[0]) == Set(lookups))
        #expect(reader.readCount == 1)
        #expect(answers.allSatisfy { $0.outcome == .value(Self.programme) && $0.readNumber == 1 && $0.version == Self.version })
    }

    @Test func noMoreThan64DistinctLookupsPerRead() async throws {
        let recorder = Recorder()
        let reader = reader(recorder)
        let lookups = try (0..<150).map { try lookup("k\($0)") }
        let tasks = lookups.map { lookup in Task { @MainActor in await reader.answer(for: lookup, at: .now) } }
        for task in tasks { _ = await task.value }
        #expect(recorder.recorded.allSatisfy { $0.count <= 64 })
        #expect(recorder.recorded.reduce(0) { $0 + $1.count } == 150)
        #expect(reader.largestBatch == 64)
    }

    @Test func onlyOneReadAtATime() async throws {
        let recorder = Recorder()
        let gate = Gate()
        let reader = reader(recorder, gate: gate)
        let (a, b, c) = try (lookup("a"), lookup("b"), lookup("c"))
        let first = Task { @MainActor in await reader.answer(for: a, at: .now) }
        #expect(await waitUntil { !recorder.recorded.isEmpty })
        let second = Task { @MainActor in await reader.answer(for: b, at: .now) }
        let third = Task { @MainActor in await reader.answer(for: c, at: .now) }
        #expect(await waitUntil { reader.pendingCount == 2 })
        #expect(recorder.recorded.count == 1, "keine zweite Lesung, solange die erste läuft")
        await gate.open()
        let numbers = await [first.value.readNumber, second.value.readNumber, third.value.readNumber]
        #expect(numbers == [1, 2, 2])
        #expect(recorder.peakActive == 1)
        #expect(reader.peakActiveReads == 1)
    }

    @Test func aCancelledWaitingQuestionIsNeverRead() async throws {
        let recorder = Recorder()
        let gate = Gate()
        let reader = reader(recorder, gate: gate)
        let (a, b) = try (lookup("a"), lookup("b"))
        let first = Task { @MainActor in await reader.answer(for: a, at: .now) }
        #expect(await waitUntil { !recorder.recorded.isEmpty })
        let waiting = Task { @MainActor in await reader.answer(for: b, at: .now) }
        #expect(await waitUntil { reader.pendingCount == 1 })
        waiting.cancel()
        let answer = await waiting.value
        #expect(answer.outcome == .noAnswer)
        await gate.open()
        _ = await first.value
        #expect(recorder.recorded.count == 1, "der abgebrochene Sender wurde nie gelesen")
        #expect(reader.pendingCount == 0)
    }

    @Test func aFailedPageReadIsNoAnswer() async throws {
        let recorder = Recorder()
        let reader = reader(recorder, fail: true)
        let a = try lookup("a")
        let answer = await reader.answer(for: a, at: .now)
        #expect(answer.outcome == .noAnswer)
        #expect(answer.version == nil)
        #expect(reader.activeReads == 0)
        // Der Leser läuft nach einem Fehler weiter (kein Zustand bleibt hängen).
        #expect(reader.readCount == 1)
    }

    /// V-08 (Leserseite): Die Lesenummer wächst mit jeder Lesung, damit der Schreiber vertauschte Ankunft ordnen kann.
    @Test func readNumbersGrowWithEveryRead() async throws {
        let recorder = Recorder()
        let reader = reader(recorder)
        let (a, b) = try (lookup("a"), lookup("b"))
        let one = await reader.answer(for: a, at: .now)
        let two = await reader.answer(for: b, at: .now)
        #expect(one.readNumber == 1)
        #expect(two.readNumber == 2)
    }
}

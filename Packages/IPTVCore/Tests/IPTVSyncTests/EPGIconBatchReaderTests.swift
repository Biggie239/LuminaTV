import Testing
import Foundation
import IPTVModels
@testable import IPTVSync

/// **Der Sammelleser** (B-904, Plan §2.4 und Nachtrag A8): bündelt, liest genau eine Lesung zur
/// Zeit, und ein Lesefehler ist „keine Antwort“ — nie „kein Logo“.
@MainActor
@Suite struct EPGIconBatchReaderTests {
    private let source = UUID()

    private func key(_ id: String) -> EPGIconKey {
        EPGIconKey(sourceID: source, channelID: id, channelNames: [])
    }

    /// Ein Leser, der jede Lesung mitschreibt und die Antwort aus `addresses` baut.
    /// Schaltbare Pause: Solange `instant` gilt, entfällt das Sammelfenster; sonst das echte Warten.
    private final class SwitchablePause: @unchecked Sendable {
        private let lock = NSLock()
        private var instant = true
        func setInstant(_ value: Bool) { lock.withLock { instant = value } }
        func pause(_ duration: Duration) async {
            if lock.withLock({ instant }) { return }
            try? await Task.sleep(for: duration)
        }
    }

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var batches: [[EPGIconKey]] = []
        private var active = 0
        private var peak = 0
        let generation = UUID()

        var recorded: [[EPGIconKey]] { lock.withLock { batches } }
        var peakActive: Int { lock.withLock { peak } }

        func enter(_ keys: [EPGIconKey]) {
            lock.withLock { batches.append(keys); active += 1; peak = max(peak, active) }
        }
        func leave() { lock.withLock { active -= 1 } }
    }

    /// Die Lesefassung der Attrappe: Der Sammelleser verlangt sie je Playlist.
    nonisolated static let version = EPGReadVersion(stores: [])

    private func reader(
        recorder: Recorder, addresses: [String: String] = [:],
        gate: (@Sendable () async -> Void)? = nil, fail: Bool = false, maxBatch: Int = 64,
        pause: @escaping EPGIconBatchReader.Pause = { duration in try? await Task.sleep(for: duration) }
    ) -> EPGIconBatchReader {
        let quelle = source
        return EPGIconBatchReader(window: .milliseconds(20), maxBatch: maxBatch, pause: pause) { keys in
            recorder.enter(keys)
            defer { recorder.leave() }
            await gate?()
            if fail { throw EPGIconTestError.injected }
            var found: [EPGIconKey: String] = [:]
            for key in keys { if let id = key.channelID, let url = addresses[id] { found[key] = url } }
            return EPGIconRead(
                addresses: found, generations: [quelle: recorder.generation], queryCount: 1,
                versions: [quelle: Self.version]
            )
        }
    }

    @Test func requestsArrivingTogetherAreBundledIntoOneRead() async throws {
        let recorder = Recorder()
        let reader = reader(recorder: recorder, addresses: ["a": "https://l.example/a.png"])
        let keys = ["a", "b", "c", "d"].map(key)

        let tasks = keys.map { key in Task { @MainActor in await reader.answer(for: key) } }
        var answers: [String: EPGIconAnswer] = [:]
        for (key, task) in zip(keys, tasks) { answers[key.channelID ?? ""] = await task.value }

        #expect(recorder.recorded.count == 1)
        #expect(Set(recorder.recorded[0]) == Set(keys))
        #expect(reader.readCount == 1)
        #expect(reader.lastBatchSize == 4)
        #expect(reader.largestBatch == 4)
        #expect(answers["a"]?.outcome == .address("https://l.example/a.png"))
        #expect(answers["b"]?.outcome == EPGIconAnswer.Outcome.none)
        #expect(answers["a"]?.generation == recorder.generation)
    }

    @Test func theSameKeyAskedTwiceIsReadOnceAndBothGetTheAnswer() async throws {
        let recorder = Recorder()
        let reader = reader(recorder: recorder, addresses: ["a": "https://l.example/a.png"])
        async let first = reader.answer(for: key("a"))
        async let second = reader.answer(for: key("a"))
        let (one, two) = await (first, second)
        #expect(one == two)
        #expect(reader.readCount == 1)
        #expect(reader.lastBatchSize == 1)
    }

    /// Plan A8: höchstens EINE gleichzeitig aktive Lesung — auch wenn während einer laufenden
    /// weitere Fragen eintreffen. Die Lesungen laufen nacheinander, nie überlappend.
    @Test func readsNeverOverlap() async throws {
        let recorder = Recorder()
        let gate = Gate()
        let reader = reader(recorder: recorder, gate: { await gate.wait() })

        async let early = reader.answer(for: key("a"))
        // Die erste Lesung hängt am Tor; währenddessen kommen weitere Fragen.
        while recorder.recorded.isEmpty { await Task.yield() }
        async let late1 = reader.answer(for: key("b"))
        async let late2 = reader.answer(for: key("c"))
        while reader.pendingCount < 2 { await Task.yield() }
        #expect(recorder.recorded.count == 1, "keine zweite Lesung, solange die erste läuft")
        #expect(reader.activeReads == 1)

        await gate.open()
        let (first, second, third) = await (early, late1, late2)

        // B-904 PR 2: Die Lesenummer ordnet die Antworten, unabhängig von ihrer Ankunft.
        #expect(first.readNumber == 1)
        #expect(second.readNumber == 2)
        #expect(third.readNumber == 2)
        #expect(recorder.peakActive == 1)
        #expect(reader.peakActiveReads == 1)
        #expect(recorder.recorded.map(\.count) == [1, 2])
        #expect(reader.readCount == 2)
        #expect(reader.largestBatch == 2)
        #expect(reader.lastBatchSize == 2)
        #expect(reader.activeReads == 0)
    }

    /// Mehr als `maxBatch` verschiedene Schlüssel: der Rest wartet auf die nächste Lesung.
    @Test func anOversizedCollectionIsSplitIntoSequentialReads() async throws {
        let recorder = Recorder()
        let reader = reader(recorder: recorder, maxBatch: 3)
        let keys = (0..<7).map { key("k\($0)") }
        let tasks = keys.map { key in Task { @MainActor in await reader.answer(for: key) } }
        for task in tasks { _ = await task.value }
        #expect(recorder.recorded.allSatisfy { $0.count <= 3 })
        #expect(recorder.recorded.reduce(0) { $0 + $1.count } == 7)
        #expect(reader.largestBatch <= 3)
        #expect(reader.peakActiveReads == 1)
    }

    /// Der Leser hält nur feste Zähler, keinen Verlauf je Lesung.
    @Test func theStatisticsAreFixedCountersAcrossManyReads() async throws {
        let recorder = Recorder()
        // Die 60 Einzellesungen brauchen kein Sammelfenster; die Bündelprüfung danach schon.
        let switchable = SwitchablePause()
        let reader = reader(recorder: recorder, maxBatch: 5, pause: { await switchable.pause($0) })
        for round in 0..<60 {
            _ = await reader.answer(for: key("k\(round)"))
        }
        #expect(reader.readCount == 60)
        #expect(reader.largestBatch == 1)
        #expect(reader.lastBatchSize == 1)
        // Eine größere Sammlung hebt nur das Maximum und die letzte Größe an — mit echtem Fenster.
        switchable.setInstant(false)
        let tasks = (0..<12).map { index in Task { @MainActor in await reader.answer(for: key("x\(index)")) } }
        for task in tasks { _ = await task.value }
        #expect(reader.largestBatch == 5)
        #expect(reader.lastBatchSize == recorder.recorded.last?.count)
        #expect(reader.readCount == recorder.recorded.count)
    }

    /// Eine wartende Frage, deren Task abgebrochen wird, verlässt die
    /// Warteschlange, bevor gelesen wird — ihr Schlüssel wird nie gelesen.
    @Test func aCancelledWaitingCallerIsRemovedBeforeTheRead() async throws {
        let recorder = Recorder()
        let gate = Gate()
        let reader = reader(recorder: recorder, gate: { await gate.wait() })

        async let first = reader.answer(for: key("a"))
        while recorder.recorded.isEmpty { await Task.yield() }
        // Die erste Lesung hängt am Tor; „b“ wartet in der Schlange und wird abgebrochen.
        let waiting = Task { @MainActor in await reader.answer(for: key("b")) }
        while reader.pendingCount < 1 { await Task.yield() }
        waiting.cancel()
        let cancelledAnswer = await waiting.value
        #expect(cancelledAnswer.outcome == .noAnswer)
        #expect(reader.pendingCount == 0)

        await gate.open()
        _ = await first
        #expect(recorder.recorded.count == 1, "der abgebrochene Schlüssel wurde nie gelesen")
        #expect(reader.readCount == 1)
        #expect(reader.activeReads == 0)
    }

    /// Ein Abbruch vor dem Fragen führt nie zu einer Lesung.
    /// Die Übernahmegrenze selbst, deterministisch: Wer zuerst kommt,
    /// gewinnt endgültig.
    @Test func cancelBeforeTakeMeansNeverRead() {
        let state = EPGIconBatchReader.WaiterState()
        #expect(state.cancel())
        #expect(!state.take(), "eine abgebrochene Frage darf nicht mehr übernommen werden")
        #expect(state.isCancelled)
    }

    @Test func takeBeforeCancelMeansTheReadResultCounts() {
        let state = EPGIconBatchReader.WaiterState()
        #expect(state.take())
        #expect(!state.cancel(), "nach der Übernahme ändert ein Abbruch nichts mehr")
        #expect(!state.isCancelled)
    }

    @Test func anAlreadyCancelledCallerIsNeverRead() async throws {
        let recorder = Recorder()
        let reader = reader(recorder: recorder)
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await reader.answer(for: key("a"))
        }
        #expect(await task.value.outcome == .noAnswer)
        #expect(recorder.recorded.isEmpty)
        #expect(reader.pendingCount == 0)
    }

    /// Eine schon laufende gemeinsame Lesung bedient die übrigen Wartenden weiter, auch wenn ein
    /// Teilnehmer abgebrochen wird.
    @Test func aRunningSharedReadStillServesTheOthersWhenOneCallerIsCancelled() async throws {
        let recorder = Recorder()
        let gate = Gate()
        let reader = reader(
            recorder: recorder, addresses: ["a": "https://l.example/a.png", "b": "https://l.example/b.png"],
            gate: { await gate.wait() }
        )
        let one = Task { @MainActor in await reader.answer(for: key("a")) }
        let two = Task { @MainActor in await reader.answer(for: key("b")) }
        while recorder.recorded.isEmpty { await Task.yield() }
        #expect(Set(recorder.recorded[0]) == [key("a"), key("b")])

        one.cancel()
        await gate.open()
        #expect(await two.value.outcome == .address("https://l.example/b.png"))
        _ = await one.value
        #expect(reader.readCount == 1)
    }

    /// Ein Lesefehler ist KEINE Antwort — insbesondere nicht „kein Logo“.
    @Test func aReadFailureIsNoAnswerNeverNoIcon() async throws {
        let recorder = Recorder()
        let reader = reader(recorder: recorder, fail: true)
        let answer = await reader.answer(for: key("a"))
        #expect(answer.outcome == .noAnswer)
        #expect(answer.outcome != .none)
        #expect(reader.activeReads == 0)
    }

    /// Nach einem Fehler läuft der Leser weiter: Die nächste Frage wird wieder gelesen.
    @Test func theReaderRecoversAfterAFailure() async throws {
        let recorder = Recorder()
        let failing = Failing()
        let quelle = source
        let reader = EPGIconBatchReader(window: .milliseconds(5)) { keys in
            recorder.enter(keys)
            defer { recorder.leave() }
            if failing.shouldFail() { throw EPGIconTestError.injected }
            return EPGIconRead(
                addresses: Dictionary(uniqueKeysWithValues: keys.map { ($0, "https://l.example/x.png") }),
                generations: [quelle: nil], queryCount: 1, versions: [quelle: Self.version]
            )
        }
        #expect(await reader.answer(for: key("a")).outcome == .noAnswer)
        #expect(await reader.answer(for: key("a")).outcome == .address("https://l.example/x.png"))
        #expect(reader.readCount == 2)
    }

    /// Eine Quelle, die in der Lesung fehlt, ist unvollständig gelesen — keine Aussage „kein Logo“.
    @Test func aMissingSourceInTheReadIsNoAnswer() async throws {
        let reader = EPGIconBatchReader(window: .milliseconds(5)) { _ in
            EPGIconRead(addresses: [:], generations: [:], queryCount: 0)
        }
        #expect(await reader.answer(for: key("a")).outcome == .noAnswer)
    }

    @Test func aSourceThatNeverSwappedReportsANilGeneration() async throws {
        let quelle = source
        let reader = EPGIconBatchReader(window: .milliseconds(5)) { _ in
            EPGIconRead(addresses: [:], generations: [quelle: nil], queryCount: 1, versions: [quelle: Self.version])
        }
        let answer = await reader.answer(for: key("a"))
        #expect(answer.outcome == .none)
        #expect(answer.generation == nil)
    }
}

/// Abbruchfenster des Sammellesers.
extension EPGIconBatchReaderTests {
    /// Abbrüche von freien Threads, während die Schlange geräumt und
    /// übernommen wird, dürfen keine Frage ohne Antwort zurücklassen, und eine vor der Übernahme
    /// abgebrochene Frage wird nie gelesen. Die Abbrüche laufen hier **gleichzeitig mit** dem
    /// Öffnen der Lesung, damit sie in das Fenster zwischen Räumen und Übernahme fallen können.
    /// Die Zeitgrenze meldet eine verlorene Continuation als Testfehler; beenden kann sie den
    /// hängenden Lauf nicht (eine nie fortgesetzte Continuation reagiert auf keinen Abbruch). Dann
    /// greift der 480-Sekunden-Wächter des Testskripts, und der Lauf scheitert laut.
    @Test(.timeLimit(.minutes(1)))
    func concurrentCancellationsNeverLeaveACallerHanging() async throws {
        for round in 0..<40 {
            let recorder = Recorder()
            let gate = Gate()
            let reader = reader(recorder: recorder, gate: { await gate.wait() })
            async let blocker = reader.answer(for: key("blocker-\(round)"))
            while recorder.recorded.isEmpty { await Task.yield() }

            let keys = (0..<24).map { key("k\(round)-\($0)") }
            let tasks = keys.map { k in Task { @MainActor in await reader.answer(for: k) } }
            while reader.pendingCount < tasks.count { await Task.yield() }
            async let cancelling: Void = withTaskGroup(of: Void.self) { group in
                for (index, task) in tasks.enumerated() where index.isMultiple(of: 2) {
                    group.addTask { task.cancel() }
                }
            }
            await gate.open()
            _ = await blocker
            await cancelling

            var answers: [EPGIconAnswer] = []
            for task in tasks { answers.append(await task.value) }
            // Erst nach allen Antworten: Die Lesung der Wartenden läuft nach der des Blockers.
            let readKeys = Set(recorder.recorded.dropFirst().flatMap { $0 })
            for (index, answer) in answers.enumerated() {
                switch answer.outcome {
                case .noAnswer:
                    // Nur eine abgebrochene Frage darf ohne Antwort enden — und dann ungelesen.
                    #expect(index.isMultiple(of: 2), "nicht abgebrochene Frage ohne Antwort")
                    #expect(!readKeys.contains(keys[index]), "abgebrochene Frage wurde trotzdem gelesen")
                case .address, .none:
                    // Gelesen (der Testleser kennt keine Adressen, also „kein Logo“).
                    #expect(readKeys.contains(keys[index]))
                }
            }
            for index in tasks.indices where !index.isMultiple(of: 2) {
                #expect(readKeys.contains(keys[index]), "nicht abgebrochene Frage nie gelesen")
            }
            #expect(reader.pendingCount == 0)
        }
    }

    /// Der Abbruch genau im Fenster zwischen Räumen und Übernahme, im
    /// Sammelleser selbst erzwungen. Die abgebrochene Frage muss `.noAnswer` bekommen und darf nicht
    /// gelesen werden; die andere wird gelesen, und eine spätere Frage danach normal bedient.
    @Test func aCancellationBetweenSweepAndTakeIsNeverRead() async throws {
        let recorder = Recorder()
        let reader = reader(recorder: recorder, addresses: ["a": "https://l.example/a.png", "b": "https://l.example/b.png"])
        let cancelled = Task { @MainActor in await reader.answer(for: key("b")) }
        let kept = Task { @MainActor in await reader.answer(for: key("a")) }
        while reader.pendingCount < 2 { await Task.yield() }
        var fired = false
        reader.beforeTakeForTesting = {
            guard !fired else { return }
            fired = true
            // Setzt den Zustand synchron im Abbruchhandler; der Räum-Task käme erst später.
            cancelled.cancel()
        }

        let cancelledAnswer = await cancelled.value
        let keptAnswer = await kept.value
        #expect(fired)
        #expect(cancelledAnswer.outcome == .noAnswer)
        #expect(keptAnswer.outcome == .address("https://l.example/a.png"))
        #expect(recorder.recorded == [[key("a")]], "nur „a“ gelesen, „b“ nie")

        let later = await reader.answer(for: key("b"))
        #expect(later.outcome == .address("https://l.example/b.png"), "die nächste Lesung bedient normal")
        #expect(recorder.recorded.count == 2)
        #expect(reader.pendingCount == 0)
    }
}

private actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}

private final class Failing: @unchecked Sendable {
    private let lock = NSLock()
    private var first = true
    func shouldFail() -> Bool { lock.withLock { defer { first = false }; return first } }
}

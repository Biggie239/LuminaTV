import Foundation
import Testing
import IPTVDesignSystem
import IPTVSync
@testable import IPTVPlayer_iOS

// MARK: - Quellsignal bei offenem Schalter (B-905 PR 5d)

/// B-905 PR 5d (V-21): Das Quellsignal wird an **einer** Stelle geschrieben (`SourceSignalGate`), von beiden
/// Einstiegen (Lebenszyklusauftrag, Ereignis-Abo). Epoche und Auftragskennung werden dort im selben synchronen Abschnitt
/// geprüft wie die Zuweisung; geprüft wird, **was zugewiesen wird**, in beiden Richtungen. Zeitdeckel überall.
@Suite @MainActor struct ChannelGroupSourceSignalEpochHostedTests {
    private final class EpochBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: UInt64 = 5
        var current: UInt64 { lock.withLock { value } }
        func bump() { lock.withLock { value += 1 } }
    }

    private actor Answers {
        private var scripted: [Bool]
        private(set) var asked = 0
        private var held: [CheckedContinuation<Void, Never>] = []
        private var holdFirst: Bool
        init(_ scripted: [Bool], holdFirst: Bool = false) {
            self.scripted = scripted
            self.holdFirst = holdFirst
        }
        var holding: Int { held.count }
        func release() {
            let all = held
            held.removeAll()
            for continuation in all { continuation.resume() }
        }
        func next() async -> Bool {
            asked += 1
            let value = scripted.isEmpty ? false : scripted.removeFirst()
            if holdFirst, asked == 1 {
                await withCheckedContinuation { held.append($0) }
            }
            return value
        }
    }

    private final class Assigned {
        var values: [SourceProgrammeSignal] = []
    }

    private func guardian(_ epoch: EpochBox) -> EPGConsumerGuard {
        EPGConsumerGuard(isEnforced: true, epochSource: { epoch.current })
    }

    private func waitUntil(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<400 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await condition()
    }

    @Test(arguments: [(true, false), (false, true)])
    func aSignalAcrossAnEventIsNeverAssignedAndAskedAgainInBothDirections(old: Bool, new: Bool) async {
        let epoch = EpochBox()
        let script = Answers([old, new])
        let assigned = Assigned()
        await SourceSignalGate().refresh(
            read: {
                let value = await script.next()
                if await script.asked == 1 { epoch.bump() } // Veröffentlichung zwischen Frage und Zuweisung
                return value
            },
            consumerGuard: guardian(epoch), onFailure: { _ in }, assign: { assigned.values.append($0) }
        )
        #expect(await script.asked == 2)
        #expect(assigned.values == [SourceProgrammeSignal(readResult: .success(new))], "nur die neue Antwort wird zugewiesen")
    }

    @Test func aSignalThatKeepsCrossingEventsIsNeverAssigned() async {
        let epoch = EpochBox()
        let script = Answers([])
        let assigned = Assigned()
        await SourceSignalGate().refresh(
            read: { _ = await script.next(); epoch.bump(); return false },
            consumerGuard: guardian(epoch), onFailure: { _ in }, assign: { assigned.values.append($0) }
        )
        #expect(assigned.values.isEmpty, "nie ein erfundenes „kein Programm“")
        #expect(await script.asked == 3)
    }

    /// T-Q4 (Q2, **Sollwertwechsel** gegenüber `anOvertakenRequestFromEitherEntryNeverAssigns`): Die beiden Einstiege lesen
    /// strikt nacheinander und weisen in Lesereihenfolge zu; die später gestartete Lesung weist zuletzt zu. Früher galt „der
    /// ältere Auftrag wird überholt und weist nichts zu“ — das Tor macht das Überholen unmöglich.
    @Test func signalReadsNeverOverlapAndAssignInReadOrder() async {
        let epoch = EpochBox()
        let gate = SourceSignalGate()
        let slow = Answers([true], holdFirst: true)
        let fast = Answers([false])
        let assigned = Assigned()
        let lifecycle = Task { @MainActor in
            await gate.refresh(
                read: { await slow.next() }, consumerGuard: guardian(epoch), onFailure: { _ in },
                assign: { assigned.values.append($0) }
            )
        }
        #expect(await waitUntil { await slow.holding == 1 })
        let second = Task { @MainActor in
            await gate.refresh(
                read: { await fast.next() }, consumerGuard: guardian(epoch), onFailure: { _ in },
                assign: { assigned.values.append($0) }
            )
        }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await fast.asked == 0, "die zweite Lesung wartet, bis die erste fertig ist")
        await slow.release()
        #expect(await lifecycle.value == .assigned)
        #expect(await second.value == .assigned)
        #expect(assigned.values == [SourceProgrammeSignal(readResult: .success(true)), SourceProgrammeSignal(readResult: .success(false))])
    }

    /// T-Q5 (Q2): Der zweite Einstieg liest sich selbst nach der laufenden Lesung (nicht auf deren Wert verlassen).
    @Test func aSecondEntryReadsItselfAfterTheRunningRead() async {
        let epoch = EpochBox()
        let gate = SourceSignalGate()
        let first = Answers([true], holdFirst: true)
        let second = Answers([false])
        let assigned = Assigned()
        let one = Task { @MainActor in
            await gate.refresh(read: { await first.next() }, consumerGuard: guardian(epoch), onFailure: { _ in },
                               assign: { assigned.values.append($0) })
        }
        #expect(await waitUntil { await first.holding == 1 })
        let two = Task { @MainActor in
            await gate.refresh(read: { await second.next() }, consumerGuard: guardian(epoch), onFailure: { _ in },
                               assign: { assigned.values.append($0) })
        }
        await first.release()
        _ = await (one.value, two.value)
        let (firstReads, secondReads) = (await first.asked, await second.asked)
        #expect(firstReads == 1 && secondReads == 1, "jeder Einstieg las genau einmal selbst")
        #expect(assigned.values.last == SourceProgrammeSignal(readResult: .success(false)))
    }

    /// T-Q6 (Q2): Wer beim Warten abgebrochen wird, liest nie und weist nichts zu; die Reihenfolge der übrigen bleibt.
    @Test func aRequestCancelledWhileWaitingNeverReads() async {
        let epoch = EpochBox()
        let gate = SourceSignalGate()
        let running = Answers([true], holdFirst: true)
        let waiting = Answers([false])
        let later = Answers([true])
        let assigned = Assigned()
        let one = Task { @MainActor in
            await gate.refresh(read: { await running.next() }, consumerGuard: guardian(epoch), onFailure: { _ in },
                               assign: { assigned.values.append($0) })
        }
        #expect(await waitUntil { await running.holding == 1 })
        let cancelled = Task { @MainActor in
            await gate.refresh(read: { await waiting.next() }, consumerGuard: guardian(epoch), onFailure: { _ in },
                               assign: { assigned.values.append($0) })
        }
        let third = Task { @MainActor in
            await gate.refresh(read: { await later.next() }, consumerGuard: guardian(epoch), onFailure: { _ in },
                               assign: { assigned.values.append($0) })
        }
        try? await Task.sleep(for: .milliseconds(30))
        cancelled.cancel()
        #expect(await cancelled.value == .cancelled)
        await running.release()
        #expect(await one.value == .assigned)
        #expect(await third.value == .assigned)
        #expect(await waiting.asked == 0, "der Abgebrochene hat nie gelesen")
        #expect(assigned.values.count == 2)
    }
}

/// Weitere Tore-Tests (Q2) und der Lebenszyklus (Q4) — eigene Erweiterung wegen der Typlänge.
extension ChannelGroupSourceSignalEpochHostedTests {
    private final class Counter {
        var value = 0
    }

    /// Q2: Gleichzeitige Abbrüche zweier Wartender verlieren keinen Auftrag. Die erste Ordnung bricht B
    /// mitten in der Aufräumdurchsicht von A ab (die Lücke zwischen zwei Abfragen desselben Zustands), die zweite bricht beide
    /// hintereinander ab. Beide Abgebrochenen kehren zurück, keiner liest, ein dritter gültiger Auftrag liest genau einmal.
    @Test(arguments: [true, false])
    func concurrentCancellationsNeverLoseAWaitingRequest(cancelInsideTheScan: Bool) async {
        let epoch = EpochBox()
        let gate = SourceSignalGate()
        let running = Answers([true], holdFirst: true)
        let (first, second, third) = (Answers([]), Answers([]), Answers([false]))
        let assigned = Assigned()
        let returned = Counter()
        func start(_ answers: Answers) -> Task<SourceSignalGate.Outcome, Never> {
            Task { @MainActor in
                let outcome = await gate.refresh(
                    read: { await answers.next() }, consumerGuard: guardian(epoch), onFailure: { _ in },
                    assign: { assigned.values.append($0) }
                )
                returned.value += 1
                return outcome
            }
        }
        let holder = start(running)
        #expect(await waitUntil { await running.holding == 1 })
        let (taskA, taskB, taskC) = (start(first), start(second), start(third))
        try? await Task.sleep(for: .milliseconds(40)) // alle drei warten
        if cancelInsideTheScan {
            gate.afterCancelledScanForTesting = {
                taskB.cancel()
                gate.afterCancelledScanForTesting = nil
            }
            taskA.cancel()
        } else {
            taskB.cancel()
            taskA.cancel()
        }
        guard await waitUntil({ returned.value == 2 }) else {
            Issue.record("ein Abgebrochener kehrte nicht zurück: ein Wartender ging verloren")
            await running.release()
            return
        }
        await running.release()
        #expect(await holder.value == .assigned)
        #expect(await taskC.value == .assigned)
        let reads = (await first.asked, await second.asked, await third.asked)
        #expect(reads == (0, 0, 1), "die Abgebrochenen lasen nie, der dritte genau einmal")
        #expect(await taskA.value == .cancelled)
        #expect(await taskB.value == .cancelled)
    }

    // MARK: Lebenszyklus (Q4)

    /// T-Q1: Wurde das Raster seit Auftragsbeginn ersetzt (Ereignis), leert der ältere Lebenszyklusauftrag es nicht; die
    /// Liste lädt trotzdem genau einmal.
    @Test func aLifecycleOrderNeverInvalidatesAGridReplacedSinceItBegan() async throws {
        let fx = try EPGGridViewStoreCheckedReadHostedTests().makeFixture(enforced: true)
        var loads = 0
        var afterReplacement: Int?
        await ChannelGroupScreen.runLifecycleReload(
            refreshSignal: {
                fx.epoch.bump()
                fx.store.publicationChanged() // der Ereignis-Einstieg ersetzt das Raster, während der Auftrag liest
                afterReplacement = fx.store.epoch
            },
            gridMarker: { fx.store.lifecycleMarker() },
            invalidateGrid: { fx.store.invalidateForLifecycle(since: $0) },
            loadList: { loads += 1 }
        )
        #expect(fx.store.epoch == afterReplacement, "der ältere Auftrag hat das frisch geladene Raster nicht geleert")
        #expect(loads == 1)
    }

    /// T-Q2: Ein unangetastetes Raster invalidiert der Lebenszyklusauftrag genau einmal; die Liste lädt genau einmal.
    @Test func aLifecycleOrderInvalidatesAnUntouchedGridAndLoadsTheListOnce() async throws {
        let fx = try EPGGridViewStoreCheckedReadHostedTests().makeFixture(enforced: true)
        var loads = 0
        let before = fx.store.epoch
        await ChannelGroupScreen.runLifecycleReload(
            refreshSignal: {}, gridMarker: { fx.store.lifecycleMarker() },
            invalidateGrid: { fx.store.invalidateForLifecycle(since: $0) }, loadList: { loads += 1 }
        )
        #expect(fx.store.epoch == before + 1)
        #expect(loads == 1)
    }

    /// T-Q3: Geschlossen invalidiert der Lebenszyklusauftrag wie auf der Basis immer — auch ein inzwischen ersetztes Raster.
    @Test func closedGateLifecycleInvalidatesUnconditionally() async throws {
        let fx = try EPGGridViewStoreCheckedReadHostedTests().makeFixture(enforced: false)
        var afterReplacement = 0
        await ChannelGroupScreen.runLifecycleReload(
            refreshSignal: {
                fx.store.invalidateAll() // etwas anderes hat das Raster ersetzt
                afterReplacement = fx.store.epoch
            },
            gridMarker: { fx.store.lifecycleMarker() },
            invalidateGrid: { fx.store.invalidateForLifecycle(since: $0) },
            loadList: {}
        )
        #expect(fx.store.epoch == afterReplacement + 1, "unbedingt, wie `invalidateAll()` auf der Basis")
    }

    @Test func aCancelledRequestAssignsNothing() async {
        let epoch = EpochBox()
        let assigned = Assigned()
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            await SourceSignalGate().refresh(
                read: { true }, consumerGuard: guardian(epoch), onFailure: { _ in }, assign: { assigned.values.append($0) }
            )
        }
        await task.value
        #expect(assigned.values.isEmpty)
    }

    @Test func aReadFailureIsAssignedAsUnreadableNeverAsAbsent() async {
        struct Failure: Error {}
        let assigned = Assigned()
        await SourceSignalGate().refresh(
            read: { throw Failure() }, consumerGuard: guardian(EpochBox()), onFailure: { _ in },
            assign: { assigned.values.append($0) }
        )
        #expect(assigned.values == [.unreadable])
    }

    @Test func theEventLoopRefreshesOncePerEventAndStopsWhenTheStreamEnds() async {
        let (stream, continuation) = AsyncStream<Int>.makeStream()
        var refreshes = 0
        continuation.yield(1)
        continuation.yield(2)
        continuation.finish()
        await ChannelGroupScreen.followSignalEvents(stream, refresh: { refreshes += 1 })
        #expect(refreshes == 2)
    }
}

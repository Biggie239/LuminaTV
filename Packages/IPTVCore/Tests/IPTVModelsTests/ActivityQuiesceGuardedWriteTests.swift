import Foundation
import Testing
@testable import IPTVModels

private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    private var reason: ActivityQuiesceReason?
    private var seconds: TimeInterval = 0

    var isSet: Bool { lock.withLock { flag } }
    func set() { lock.withLock { flag = true } }
    var seenReason: ActivityQuiesceReason? { lock.withLock { reason } }
    func note(reason: ActivityQuiesceReason?) { lock.withLock { self.reason = reason } }
    var duration: TimeInterval { lock.withLock { seconds } }
    func note(duration: TimeInterval) { lock.withLock { seconds = duration } }
}

private func onThread(_ work: @escaping @Sendable () -> Void) async {
    await withCheckedContinuation { continuation in
        DispatchQueue.global().async {
            work()
            continuation.resume()
        }
    }
}

/// `performGuardedWrite` (B-902): Prüfung und Schreiben sind gegenüber `engage` atomar.
@Suite struct ActivityQuiesceGuardedWriteTests {
    @Test func anOpenGateRunsTheBlock() {
        let gate = ActivityQuiesce()
        let ran = Box()

        let result = gate.performGuardedWrite(sinceEpoch: gate.epoch) { ran.set() }

        #expect(result)
        #expect(ran.isSet)
    }

    @Test func anEngagedGateDoesNotRunTheBlock() {
        let gate = ActivityQuiesce()
        gate.engage()
        let ran = Box()

        let result = gate.performGuardedWrite(sinceEpoch: gate.epoch) { ran.set() }

        #expect(!result)
        #expect(!ran.isSet)
    }

    @Test func aChangedEpochDoesNotRunTheBlockEvenWhenReopened() {
        let gate = ActivityQuiesce()
        let epoch = gate.epoch
        gate.engage()
        gate.release()
        let ran = Box()

        let result = gate.performGuardedWrite(sinceEpoch: epoch) { ran.set() }

        #expect(!result, "engage und release dazwischen")
        #expect(!ran.isSet)
        #expect(gate.performGuardedWrite(sinceEpoch: gate.epoch) { ran.set() }, "mit der neuen Epoche läuft es")
    }

    @Test func aThrowingBlockPropagatesAndReleasesTheWriterCount() async {
        struct Boom: Error {}
        let gate = ActivityQuiesce()

        #expect(throws: Boom.self) {
            try gate.performGuardedWrite(sinceEpoch: gate.epoch) { throw Boom() }
        }

        let finished = Box()
        await onThread {
            let start = ContinuousClock.now
            gate.engage()
            finished.note(duration: (ContinuousClock.now - start).seconds)
        }
        #expect(finished.duration < 1, "kein hängengebliebener Schreiber")
    }

    /// `engage` kehrt erst zurück, wenn der laufende Block fertig ist; der Block darf währenddessen
    /// `blockReason` lesen (die Sperre wird nicht gehalten).
    @Test func engageWaitsForTheRunningBlockAndTheBlockMayReadTheReason() async {
        let gate = ActivityQuiesce()
        let inBlock = DispatchSemaphore(value: 0)
        let blockEnded = Box()
        let observed = Box()
        let engageReturned = Box()
        let engageSawBlockEnded = Box()

        let writing = Task {
            await onThread {
                gate.performGuardedWrite(sinceEpoch: gate.epoch) {
                    inBlock.signal()
                    // Warten, bis `engage` die Sperre gesetzt hat; dabei `blockReason` lesen.
                    let deadline = ContinuousClock.now + .seconds(3)
                    while gate.blockReason == nil, ContinuousClock.now < deadline { usleep(1_000) }
                    observed.note(reason: gate.blockReason)
                    usleep(200_000)
                    blockEnded.set()
                }
            }
        }
        await onThread { _ = inBlock.wait(timeout: .now() + 5) }

        let start = ContinuousClock.now
        await onThread {
            gate.engage()
            engageSawBlockEnded.note(reason: blockEnded.isSet ? .resetIncomplete : nil)
            engageReturned.set()
        }
        let elapsed = (ContinuousClock.now - start).seconds
        await writing.value

        #expect(observed.seenReason == .resetInProgress, "der Block sah die Sperre, ohne zu verklemmen")
        #expect(engageSawBlockEnded.seenReason != nil, "engage kehrte erst nach dem Ende des Blocks zurück")
        #expect(elapsed >= 0.15, "und hat tatsächlich gewartet (\(elapsed) s)")
        #expect(elapsed < 2, "aber nicht bis zum Deckel")
    }

    /// **Ohne Frist:** Auch ein Block, der länger als zwei Sekunden läuft, hält `engage`
    /// fest — und `engage` kehrt genau nach dem Blockende zurück, nicht früher. Eine Frist öffnete das
    /// Fenster wieder, gegen das das Warten schützt. Der Test hängt nie unbegrenzt: Der Block wartet
    /// höchstens acht Sekunden, und der Test gibt ihn selbst nach 2,5 s frei.
    @Test func engageStillWaitsAfterMoreThanTwoSecondsAndReturnsRightAfterTheBlockEnds() async throws {
        let gate = ActivityQuiesce()
        let inBlock = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let blockEnded = Box()
        let sawEnded = Box()
        let writing = Task {
            await onThread {
                gate.performGuardedWrite(sinceEpoch: gate.epoch) {
                    inBlock.signal()
                    _ = release.wait(timeout: .now() + 8)
                    blockEnded.set()
                }
            }
        }
        await onThread { _ = inBlock.wait(timeout: .now() + 5) }

        let start = ContinuousClock.now
        let engaging = Task {
            await onThread {
                gate.engage()
                sawEnded.note(reason: blockEnded.isSet ? .resetInProgress : nil)
            }
        }
        try await Task.sleep(for: .milliseconds(2500))
        let stillWaiting = sawEnded.seenReason == nil
        release.signal()
        await engaging.value
        let elapsed = (ContinuousClock.now - start).seconds
        await writing.value

        #expect(stillWaiting, "nach 2,5 s wartet engage noch")
        #expect(sawEnded.seenReason != nil, "engage kehrte erst nach dem Blockende zurück")
        #expect(elapsed >= 2.4, "es wurde über die frühere Frist hinaus gewartet (\(elapsed) s)")
        #expect(elapsed < 5, "und kehrte kurz nach dem Blockende zurück (\(elapsed) s)")
        #expect(gate.blockReason == .resetInProgress)
    }
}

private extension Duration {
    var seconds: TimeInterval {
        let parts = components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
}

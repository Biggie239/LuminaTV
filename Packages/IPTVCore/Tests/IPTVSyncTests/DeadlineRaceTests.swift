import Testing
import Foundation
@testable import IPTVSync

/// Tests für den Notausgang der Bildstufe (B-710). Geprüft wird die Zeit- und Eigentumsregel
/// selbst — ohne Netz, Bildspeicher und Oberfläche. Der Ende-zu-Ende-Weg über echte Poster
/// bleibt bewusst der Geräteabnahme im Flugmodus vorbehalten.
@Suite struct DeadlineRaceTests {
    /// Beobachtet von außen, was die Arbeit erlebt hat. Actor, weil beide Seiten des Rennens
    /// auf denselben Zustand sehen.
    private actor Observation {
        private(set) var didFinish = false
        private(set) var wasCancelled = false

        func markFinished() { didFinish = true }
        func markCancelled() { wasCancelled = true }
    }

    @Test func returnsAsSoonAsTheWorkFinishes() async {
        let observation = Observation()
        let clock = ContinuousClock()
        // Frist bewusst weit jenseits jeder Laufzeit: Wartete der Helfer sie ab, fiele es hier auf.
        let elapsed = await clock.measure {
            _ = await DeadlineRace.start({ await observation.markFinished() }, waitingAtMost: .seconds(30))
        }
        #expect(await observation.didFinish)
        #expect(elapsed < .seconds(5))
    }

    /// Die Kernzusage des PRs: Die Frist gilt **auch dann**, wenn die Arbeit selbst nicht
    /// abbrechbar ist. Nachgebaut ist die Struktur des echten Bildwegs — eine `detached`
    /// Dekodierung erbt keine Cancellation und läuft weiter.
    @Test func returnsWithinDeadlineEvenWhenWorkCannotBeCancelled() async {
        let observation = Observation()
        let clock = ContinuousClock()
        let elapsed = await clock.measure {
            _ = await DeadlineRace.start({
                await Task.detached { try? await Task.sleep(for: .milliseconds(600)) }.value
                await observation.markFinished()
            }, waitingAtMost: .milliseconds(50))
        }
        // Zurück nach der Frist, nicht nach der Arbeit: Das Vollbild fällt rechtzeitig.
        #expect(elapsed < .milliseconds(400))
        #expect(await observation.didFinish == false)
    }

    /// Die andere Hälfte derselben Regel: Die Arbeit wird nicht heimlich abgeräumt, sondern
    /// läuft weiter — sie gehört dem Aufrufer, der sie halten und später abbrechen muss.
    @Test func workKeepsRunningAfterTheDeadline() async {
        let observation = Observation()
        let task = await DeadlineRace.start({
            try? await Task.sleep(for: .milliseconds(200))
            await observation.markFinished()
        }, waitingAtMost: .milliseconds(50))
        #expect(await observation.didFinish == false)
        await task.value
        #expect(await observation.didFinish)
    }

    /// Der Besitzer kann die weiterlaufende Arbeit beenden — das ist der Weg, auf dem der
    /// Coordinator beim nächsten Wechsel den Nachlauf des vorigen abräumt.
    @Test func ownerCanCancelTheRemainingWork() async {
        let observation = Observation()
        let task = await DeadlineRace.start({
            do {
                try await Task.sleep(for: .seconds(30))
                await observation.markFinished()
            } catch {
                await observation.markCancelled()
            }
        }, waitingAtMost: .milliseconds(50))
        task.cancel()
        await task.value
        #expect(await observation.wasCancelled)
        #expect(await observation.didFinish == false)
    }

    /// Ein Abbruch von außen — der Wechsel selbst wird abgebrochen — beendet die Warte sofort,
    /// statt die Frist auszusitzen. Die Arbeit hält der Aufrufer über die zurückgegebene Aufgabe.
    @Test func outerCancellationEndsTheWait() async {
        let clock = ContinuousClock()
        let waiter = Task { () -> Duration in
            var started: Task<Void, Never>?
            let elapsed = await clock.measure {
                started = await DeadlineRace.start({
                    try? await Task.sleep(for: .milliseconds(300))
                }, waitingAtMost: .seconds(30))
            }
            started?.cancel()
            return elapsed
        }
        try? await Task.sleep(for: .milliseconds(50))
        waiter.cancel()
        let elapsed = await waiter.value
        #expect(elapsed < .seconds(5))
    }
}

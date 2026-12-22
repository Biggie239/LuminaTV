import Foundation
import Testing
@testable import IPTVPlayback

/// B-914: Der abgebaute Player lebt die Haltefrist lang und stirbt abseits des Hauptthreads.
@Suite struct DeferredPlayerReleaseTests {
    /// Hält fest, wann und auf welchem Thread das Objekt starb.
    private final class Probe: @unchecked Sendable {
        let lock = NSLock()
        private var _diedOnMainThread: Bool?

        var diedOnMainThread: Bool? {
            lock.withLock { _diedOnMainThread }
        }

        func noteDeath(onMain: Bool) {
            lock.withLock { _diedOnMainThread = onMain }
        }
    }

    private final class Tracked {
        let probe: Probe

        init(probe: Probe) {
            self.probe = probe
        }

        deinit {
            probe.noteDeath(onMain: Thread.isMainThread)
        }
    }

    @MainActor
    private func waitUntil(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @MainActor
    @Test func dasObjektLebtDieFristLangUndStirbtAbseitsDesHauptthreads() async {
        let probe = Probe()
        weak var weakObject: Tracked?
        do {
            let object = Tracked(probe: probe)
            weakObject = object
            DeferredPlayerRelease.release(object, after: 0.3)
        }
        // Die letzte eigene Referenz ist weg; die Freigabe hält es noch.
        #expect(weakObject != nil)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(weakObject != nil, "vor Ablauf der Frist freigegeben")
        #expect(await waitUntil(5) { probe.diedOnMainThread != nil }, "nach der Frist nicht freigegeben")
        #expect(probe.diedOnMainThread == false)
        #expect(weakObject == nil)
    }

    @MainActor
    @Test func dieVorgabeFristWirdGenutzt() async {
        let probe = Probe()
        let queue = DispatchQueue(label: "b914.test")
        let start = ContinuousClock.now
        DeferredPlayerRelease.release(Tracked(probe: probe), on: queue)
        #expect(await waitUntil(DeferredPlayerRelease.holdDuration + 5) { probe.diedOnMainThread != nil })
        let elapsed = ContinuousClock.now - start
        #expect(elapsed >= .milliseconds(Int(DeferredPlayerRelease.holdDuration * 1000) - 50))
    }
}

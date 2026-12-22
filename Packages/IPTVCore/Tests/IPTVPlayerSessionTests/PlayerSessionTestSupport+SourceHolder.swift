import Foundation
import IPTVDownloads
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// Die Wiedergabe-Sperre der Quelle (B-859 PR 2). `engineLoadsAtBegin` hält fest, wie viele Engines
/// beim Erwerb schon geladen hatten — die Reihenfolge „Sperre vor Laden" ohne Zeitbedingung.
actor FakeSourceHolder: PlaybackSourceHolding {
    private(set) var beginCalls: [UUID] = []
    private(set) var endCalls: [UUID] = []
    private(set) var engineLoadsAtBegin: [Int] = []
    private var loadCounter: (@Sendable () async -> Int)?

    func setLoadCounter(_ counter: @escaping @Sendable () async -> Int) {
        loadCounter = counter
    }

    private var grants = true

    func setGrants(_ grants: Bool) { self.grants = grants }

    /// Hält genau den **nächsten** Erwerb der Sperre am Tor an (B-907: Start wartet, Bindung wird entwertet).
    private var nextBeginGate: SessionTestSignal?

    func setNextBeginGate(_ gate: SessionTestSignal?) { nextBeginGate = gate }

    /// B-907 PR 3b / B-931: Der Fake **verbucht Wirkungen nur unter gültiger Freigabe** (`performIfValid`).
    /// `beginCalls` u. ä. zählen jeden Aufruf (Eingang), die `…Effects` nur, was unter der Freigabe wirkte;
    /// `…Permits` halten die übergebene Freigabe fest (seit B-931 tragen auch Filme und Live widerrufbare Freigaben).
    private(set) var beginEffects: [UUID] = []
    private(set) var beginPermits: [PlaybackStartPermit] = []

    func beginPlaybackHold(sourceID: UUID, permit: PlaybackStartPermit) async -> Bool {
        beginCalls.append(sourceID)
        beginPermits.append(permit)
        if let gate = nextBeginGate {
            nextBeginGate = nil
            await gate.wait()
        }
        if let loadCounter { engineLoadsAtBegin.append(await loadCounter()) }
        permit.performIfValid { beginEffects.append(sourceID) }
        return grants
    }

    /// Hält `endPlaybackHold` an, bis das Tor offen ist (Rennen zwischen Freigabe und Neustart).
    private var endGate: SessionTestSignal?

    func setEndGate(_ gate: SessionTestSignal?) { endGate = gate }

    func endPlaybackHold(sourceID: UUID) async {
        if let endGate { await endGate.wait() }
        endCalls.append(sourceID)
    }

    /// B-860 PR 2c: steuerbarer Verdrängungsstrom. Jedes Abonnement bekommt einen eigenen Strom und
    /// bleibt für Tests ansprechbar (auch ein bereits beendetes — für „späte Meldung“-Fälle).
    private(set) var displacementSubscriptions: [UUID] = []
    private var displacementContinuations: [AsyncStream<PlaybackDisplacement?>.Continuation] = []

    func displacementUpdates(sourceID: UUID) async -> AsyncStream<PlaybackDisplacement?> {
        displacementSubscriptions.append(sourceID)
        let (stream, continuation) = AsyncStream.makeStream(
            of: PlaybackDisplacement?.self, bufferingPolicy: .bufferingNewest(1)
        )
        displacementContinuations.append(continuation)
        return stream
    }

    /// Schickt `value` in das Abonnement mit dem Index `subscription` (Vorgabe: das jüngste).
    func sendDisplacement(_ value: PlaybackDisplacement?, toSubscription subscription: Int? = nil) {
        guard let index = subscription ?? displacementContinuations.indices.last else { return }
        displacementContinuations[index].yield(value)
    }

    /// B-860 PR 3b: Antwort auf `requestYield` und Mitschnitt, wie viele Engines dabei schon geladen hatten.
    private(set) var yieldCalls: [UUID] = []
    private(set) var engineLoadsAtYield: [Int] = []
    private var yieldOutcome = PlaybackYieldOutcome.unreachable

    func setYieldOutcome(_ outcome: PlaybackYieldOutcome) { yieldOutcome = outcome }

    private(set) var yieldEffects: [UUID] = []
    private(set) var yieldPermits: [PlaybackStartPermit] = []
    /// Hält genau die **nächste** Bitte um Vorfahrt am Tor an.
    private var nextYieldGate: SessionTestSignal?

    func setNextYieldGate(_ gate: SessionTestSignal?) { nextYieldGate = gate }

    func requestYield(sourceID: UUID, permit: PlaybackStartPermit) async -> PlaybackYieldOutcome {
        yieldCalls.append(sourceID)
        yieldPermits.append(permit)
        if let gate = nextYieldGate {
            nextYieldGate = nil
            await gate.wait()
        }
        if let loadCounter { engineLoadsAtYield.append(await loadCounter()) }
        permit.performIfValid { yieldEffects.append(sourceID) }
        return yieldOutcome
    }

    private(set) var assessCalls = 0
    private(set) var assessEffects: [UUID] = []
    private(set) var assessPermits: [PlaybackStartPermit] = []
    private var assessment = PlaybackStartAssessment.unrestricted

    func setAssessment(_ assessment: PlaybackStartAssessment) { self.assessment = assessment }

    /// Hält genau die **nächste** Auskunft am Tor an (spätere laufen durch) — für „A kehrt nach B zurück“.
    private var nextAssessmentGate: SessionTestSignal?

    func holdNextAssessment(at gate: SessionTestSignal) { nextAssessmentGate = gate }

    func playbackStartAssessment(sourceID: UUID, permit: PlaybackStartPermit) async -> PlaybackStartAssessment {
        assessCalls += 1
        assessPermits.append(permit)
        let answer = assessment
        if let gate = nextAssessmentGate {
            nextAssessmentGate = nil
            await gate.wait()
        }
        permit.performIfValid { assessEffects.append(sourceID) }
        return answer
    }
}

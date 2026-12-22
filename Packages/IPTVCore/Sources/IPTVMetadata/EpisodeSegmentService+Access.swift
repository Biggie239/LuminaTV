import Foundation
import IPTVModels

/// Der Zugang zum Abschnittsdienst innerhalb des einen Besitzers (B-907, Plan 3.4; Muster
/// `MDBListService+Access`): Platz, Tageszähler, Server-Pause, Fehlerpausen. Alles hier läuft synchron und nur
/// in zugelassenen Abschnitten (`performGuardedWrite`), außer den Platzfunktionen.
extension EpisodeSegmentService {
    // MARK: - Zugang

    func decisionInputs(
        for reference: EpisodeSegmentReference, sourceID: UUID, now: Date, mono: TimeInterval
    ) -> IntroDBGateDecision.Inputs {
        var inputs = IntroDBGateDecision.Inputs(now: now)
        // Beide nur Vorprüfung (Abkürzung); entschieden wird in `perform` unter der Fenstersperre.
        inputs.isEnabled = isEnabled()
        inputs.isOnline = clearance.isOpen(.network, sourceID: sourceID)
        inputs.serverPauseRemaining = IntroDBServerPause.read(defaults: defaults)?.remaining(now: now)
        let today = IntroDBDayCounter.utcDay(of: now)
        inputs.dayCount = IntroDBDayCounter.read(defaults: defaults)?.effectiveCount(on: today) ?? 0
        inputs.generalCooldownActive = (generalCooldownUntil ?? 0) > mono
        inputs.episodeCooldownActive = (episodeCooldowns[reference] ?? 0) > mono
        // Der eigene Platz ist schon belegt; fremde sind „die anderen“.
        inputs.fetchesRunning = max(0, running - 1)
        return inputs
    }

    func bookCall(on now: Date) {
        let today = IntroDBDayCounter.utcDay(of: now)
        let counter = IntroDBDayCounter.read(defaults: defaults) ?? IntroDBDayCounter(day: today, count: 0)
        counter.incremented(on: today).write(defaults: defaults)
    }

    // MARK: - Verbuchen

    /// Eine endgültige Antwort (200 oder 400) beendet die Fehlerserie und die Pause dieser Folge.
    func noteSuccess(_ reference: EpisodeSegmentReference) {
        consecutiveFailures = 0
        episodeCooldowns[reference] = nil
    }

    /// Abbrüche und nicht gesendete Abrufe sind keine Fehler der Gegenstelle. `429` setzt die Server-Pause;
    /// alles andere pausiert die Folge und zählt zur Serie, die nach drei Fehlern alle Abrufe anhält.
    func noteFailure(_ error: Error, reference: EpisodeSegmentReference, now: Date, mono: TimeInterval) {
        guard !(error is CancellationError) else { return }
        switch (error as? IntroDBError) ?? .badResponse {
        case .invalidRequest:
            return
        case .rateLimited(let retryAfter):
            let duration = IntroDBGateRules.serverPauseDuration(retryAfter: retryAfter)
            // Eine längere, schon laufende Pause bleibt (gleichzeitig eingetroffene Antworten).
            if let existing = IntroDBServerPause.read(defaults: defaults)?.remaining(now: now), existing >= duration {
                return
            }
            IntroDBServerPause(until: now.addingTimeInterval(duration), setAt: now).write(defaults: defaults)
        case .badResponse, .network:
            setEpisodeCooldown(reference, mono: mono)
            consecutiveFailures += 1
            if consecutiveFailures >= IntroDBGateRules.failuresBeforeGeneralPause {
                generalCooldownUntil = mono + IntroDBGateRules.generalErrorPause
                consecutiveFailures = 0
            }
        }
    }

    private func setEpisodeCooldown(_ reference: EpisodeSegmentReference, mono: TimeInterval) {
        episodeCooldowns = episodeCooldowns.filter { $0.value > mono }
        if episodeCooldowns.count >= IntroDBGateRules.episodeCooldownCapacity, episodeCooldowns[reference] == nil,
           let oldest = episodeCooldowns.min(by: { $0.value < $1.value })?.key {
            episodeCooldowns[oldest] = nil
        }
        episodeCooldowns[reference] = mono + IntroDBGateRules.episodeErrorPause
    }

    // MARK: - Platz

    func acquireSlot() async throws {
        try Task.checkCancellation()
        if running < IntroDBGateRules.maxConcurrent, waiters.isEmpty {
            running += 1
            return
        }
        let id = nextWaiterID
        nextWaiterID &+= 1
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                waiters.append(Waiter(id: id, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }
    }

    private func cancelWaiter(id: UInt64) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    /// Gibt den Platz frei oder reicht ihn an den ersten Wartenden weiter.
    func releaseSlot() {
        if waiters.isEmpty {
            running = max(0, running - 1)
        } else {
            waiters.removeFirst().continuation.resume()
        }
    }
}

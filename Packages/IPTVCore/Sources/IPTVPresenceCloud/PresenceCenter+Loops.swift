import Foundation
import IPTVModels
import IPTVPresence

/// Die beiden Schleifen: Erneuerung der eigenen Meldung und Abruf im Takt.
///
/// **Beide laufen nur im Vordergrund.** Im Hintergrund gibt es keine verlässlichen Timer; ein Download,
/// der im Hintergrund weiterläuft, verliert seine Präsenz nach 5 Minuten (dokumentierte Grenze,
/// Nutzerentscheid 3. Nov. 2026 — kein neues Nutzlastfeld).
///
/// **Der Abruf-Takt hat einen Zweck:** Er läuft nur, wenn wir selbst nicht-idle sind **oder** ein
/// Konsument abonniert ist **und** ein fremder Eintrag aktiv ist **oder** eine Charge zurückgestellt
/// wurde (`needsRetry`; nur mit Konsument — ohne ihn gibt es keine zusätzlichen Abrufe).
///
/// **Backoff:** Aufeinanderfolgende gescheiterte Zyklen verlängern den Abstand (30, 60, 120, 240, dann
/// höchstens 300 s); ein erfolgreicher setzt auf 30 s zurück. Das gilt auch für den normalen Takt. Das erfüllt F2 auf dem iPhone
/// (die wartende Zeile hat den anderen in der Tabelle, also pollt sie, bis er idle schreibt oder
/// verfällt) und lässt das Apple TV ohne Konsument und ohne Aktivität still.
extension PresenceCenter {

    /// Stellt die Schleifen nach jeder Änderung von Zustand, Vordergrund, Tabelle oder Konsumenten
    /// neu ein. Idempotent.
    func reevaluateLoops() {
        guard let current = session, !current.halted, foreground, conditionsHold() else {
            cancelLoops()
            return
        }
        if currentActivity.isIdle {
            cancelRenewal()
        } else if renewalTask == nil {
            startRenewal(epoch: current.epoch)
        }
        if wantsPolling(session: current) {
            if pollTask == nil { startPolling(epoch: current.epoch) }
        } else {
            cancelPolling()
        }
    }

    func cancelLoops() {
        cancelRenewal()
        cancelPolling()
    }

    private func cancelRenewal() {
        renewalTask?.cancel()
        renewalTask = nil
        renewalGeneration &+= 1
    }

    private func cancelPolling() {
        pollTask?.cancel()
        pollTask = nil
        pollSleepDelay = nil
        pollGeneration &+= 1
    }

    private func wantsPolling(session current: Session) -> Bool {
        if !currentActivity.isIdle { return true }
        guard !observers.isEmpty else { return false }
        return current.needsRetry
            || current.peers.activePeers(now: clock()).contains { !$0.payload.activity.isIdle }
    }

    private func startRenewal(epoch: UInt64) {
        renewalGeneration &+= 1
        let generation = renewalGeneration
        let interval = timing.renewalInterval
        let sleep = self.sleep
        renewalTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await sleep(interval) } catch { return }
                guard await self?.renewalTick(epoch: epoch, generation: generation) == true else { return }
            }
        }
    }

    private func renewalTick(epoch: UInt64, generation: UInt64) -> Bool {
        guard isCurrent(epoch), generation == renewalGeneration, foreground else { return false }
        guard conditionsHold() else {
            haltForCondition()
            return false
        }
        guard !currentActivity.isIdle else {
            renewalTask = nil
            return false
        }
        // Erneuerung ist ein Muss, kein Dedupe-Kandidat: Die Meldung verfällt 5 min nach der Serverzeit.
        requestWrite(force: true)
        return true
    }

    private func startPolling(epoch: UInt64) {
        pollGeneration &+= 1
        let generation = pollGeneration
        let sleep = self.sleep
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let interval = await self?.beginPollSleep() else { return }
                do { try await sleep(interval) } catch { return }
                guard await self?.pollTick(epoch: epoch, generation: generation) == true else { return }
            }
        }
    }

    /// 30 s ohne und nach dem ersten Fehlschlag, danach verdoppelt je weiterem aufeinanderfolgenden
    /// Fehlschlag (60, 120, 240), höchstens `pollBackoffCap` (300 s).
    private func pollDelay() -> Duration {
        let doublings = min(max((session?.failureStreak ?? 0) - 1, 0), 16)
        return min(timing.pollInterval * (1 << doublings), timing.pollBackoffCap)
    }

    private func beginPollSleep() -> Duration {
        let delay = pollDelay()
        pollSleepDelay = delay
        return delay
    }

    /// Gelingt ein Zyklus, den nicht der Poll-Task selbst ausgelöst hat (Push, `fetchNow`, Vordergrund),
    /// während dessen Schlaf wegen eines Backoffs länger als der Normalabstand ist, wird der Poll auf
    /// 30 s ab jetzt neu terminiert. Der Poll-Task selbst ist dann wach (`pollSleepDelay == nil`) und
    /// schläft ohnehin mit 30 s weiter. Ist der Takt aus, entsteht kein zusätzlicher Poll.
    func shortenBackoffAfterExternalSuccess() {
        guard let delay = pollSleepDelay, delay > timing.pollInterval, pollTask != nil,
              let epoch = session?.epoch else { return }
        cancelPolling()
        startPolling(epoch: epoch)
    }

    private func pollTick(epoch: UInt64, generation: UInt64) async -> Bool {
        guard isCurrent(epoch), generation == pollGeneration, foreground else { return false }
        pollSleepDelay = nil
        guard conditionsHold() else {
            haltForCondition()
            return false
        }
        guard let current = session, wantsPolling(session: current) else {
            pollTask = nil
            return false
        }
        _ = await fetchNow(reason: .poll)
        return isCurrent(epoch) && generation == pollGeneration
    }
}

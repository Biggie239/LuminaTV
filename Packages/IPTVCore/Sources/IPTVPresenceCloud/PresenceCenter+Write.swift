import Foundation
import IPTVModels
import IPTVPresence

/// Schreibtakt der eigenen Präsenz: 1 s Koaleszenz, Erneuerung alle 120 s (siehe `+Loops`), idle genau
/// einmal, Dedupe.
///
/// **Spiegel-Nebeneffekt (Spike 5):** Jede Schreibung stößt auf allen anderen Geräten einen kurzen
/// Import-Durchlauf des SwiftData-Spiegels an. Koaleszenz und Dedupe deckeln das Flattern; mehr als
/// ein Schreibvorgang je 2 min und Gerät plus Zustandswechsel fällt im Normalbetrieb nicht an.
extension PresenceCenter {

    /// Jede Zustandsänderung läuft über diese Koaleszenz: Flattert der Zustand (Begin→Suspend), wird
    /// nur der Endzustand geschrieben.
    func scheduleCoalescedWrite() {
        guard let epoch = session?.epoch else { return }
        coalesceTask?.cancel()
        coalesceGeneration &+= 1
        let generation = coalesceGeneration
        let delay = timing.writeCoalescing
        let sleep = self.sleep
        coalesceTask = Task { [weak self] in
            do { try await sleep(delay) } catch { return }
            await self?.flushCoalescedWrite(epoch: epoch, generation: generation)
        }
    }

    private func flushCoalescedWrite(epoch: UInt64, generation: UInt64) {
        guard isCurrent(epoch), generation == coalesceGeneration else { return }
        coalesceTask = nil
        requestWrite(force: false)
    }

    /// Single-Flight: Läuft schon ein Schreibvorgang, wird genau ein weiterer vorgemerkt. Zwei
    /// Schreibvorgänge überholen sich so nie (ein alter Zustand würde den neuen überschreiben).
    func requestWrite(force: Bool, registration: Bool = false) {
        guard let epoch = session?.epoch else { return }
        if force { writeForce = true }
        if registration { writeRegistration = true }
        if writeTask != nil {
            writeAgain = true
            return
        }
        writeTask = Task { await self.writeLoop(epoch: epoch) }
    }

    private func writeLoop(epoch: UInt64) async {
        repeat {
            writeAgain = false
            let force = writeForce
            let registration = writeRegistration
            writeForce = false
            writeRegistration = false
            await writeOwnPresenceOnce(epoch: epoch, force: force, registration: registration)
        } while writeAgain && isCurrent(epoch)
        if isCurrent(epoch) { writeTask = nil }
    }

    private struct PreparedWrite {
        let deviceID: PresenceDeviceID
        let activity: PresenceActivity
        let keyID: String
        let sealed: SealedPresence
        let at: Date
    }

    private func writeOwnPresenceOnce(epoch: UInt64, force: Bool, registration: Bool) async {
        guard isCurrent(epoch) else { return }
        guard let prepared = prepareWrite(force: force, registration: registration) else { return }
        // Die Sperre unmittelbar vor dem CloudKit-Schreiben, ohne `await` dazwischen.
        guard ResetGate.refuse() == nil else {
            haltForCondition()
            return
        }
        do {
            try await client.saveDevicePresence(name: prepared.deviceID.description, sealed: prepared.sealed)
        } catch {
            await handleWriteFailure(error, epoch: epoch, registration: registration)
            return
        }
        // Nach `stop()` (Sitzungs-Epoche) wird nichts mehr festgehalten oder veröffentlicht.
        guard isCurrent(epoch) else { return }
        session?.lastWritten = WrittenState(activity: prepared.activity, keyID: prepared.keyID, at: prepared.at)
        session?.hasWritten = true
        session?.dirty = false
    }

    /// Alles vor dem Netz: Voraussetzungen, Dedupe, Revision ablegen, versiegeln. `nil`: Es wird nicht
    /// geschrieben.
    private func prepareWrite(force: Bool, registration: Bool) -> PreparedWrite? {
        guard let current = session else { return nil }
        guard current.keyReady, let active = current.localKey else {
            // Ohne abgeglichenen Schlüssel nichts schreiben; der Abruf holt es nach.
            session?.dirty = true
            return nil
        }
        guard conditionsHold() else {
            haltForCondition()
            return nil
        }
        let activity = currentActivity
        // Nichts zu widerrufen und keine Registrierung: Ein idle-Gerät, das nie geschrieben hat, bleibt still.
        if activity.isIdle, !current.hasWritten, !registration { return nil }
        let now = clock()
        if !force, let last = current.lastWritten, last.activity == activity, last.keyID == active.keyID,
           now.timeIntervalSince(last.at) < timing.dedupeWindow {
            return nil
        }
        // **Revision vor dem Save persistieren:** Ein Absturz zwischen beiden darf keine Nummer
        // wiederverwenden. Die Sperre steht unmittelbar vor dem Schlüsselbund-Schreiben, ohne `await`.
        let revision = PresenceRevisionClock.next(after: current.lastRevision, now: now)
        guard ResetGate.refuse() == nil else {
            haltForCondition()
            return nil
        }
        do {
            try identity.saveRevision(revision)
        } catch {
            presenceLogger.error("Präsenz: Revision konnte nicht gespeichert werden")
            session?.dirty = true
            if registration { session?.registrationRequested = false }
            return nil
        }
        session?.lastRevision = revision
        do {
            let payload = PresencePayload(
                deviceID: current.deviceID, deviceName: current.deviceName, activity: activity, revision: revision
            )
            let sealed = try PresenceSealing.seal(payload, key: active.key)
            return PreparedWrite(
                deviceID: current.deviceID, activity: activity, keyID: active.keyID, sealed: sealed, at: now
            )
        } catch {
            presenceLogger.error("Präsenz: Versiegeln fehlgeschlagen")
            return nil
        }
    }

    private func handleWriteFailure(_ error: any Error, epoch: UInt64, registration: Bool) async {
        guard isCurrent(epoch) else { return }
        logCloudError(error, during: "saveDevicePresence")
        session?.dirty = true
        if registration { session?.registrationRequested = false }
        switch error as? PresenceCloudError {
        case .notAuthenticated:
            stopSession()
        case .zoneNotFound:
            // Kein sofortiger Wiederholversuch bei Transientem; die Zone aber wird neu aufgebaut.
            if await recoverFromMissingZone(epoch: epoch) { requestWrite(force: true) }
        default:
            // `.transient`: dirty bleibt, der nächste Anlass (Tick, Vordergrund) schreibt.
            break
        }
    }
}

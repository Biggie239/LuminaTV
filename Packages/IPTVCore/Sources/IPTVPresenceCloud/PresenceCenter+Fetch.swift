import Foundation
import IPTVModels
import IPTVPresence

/// Abruf der fremden Präsenz: Single-Flight mit einmaligem Nachlauf, Änderungstoken, Behandlung der
/// Fehlerklassen, Schlüsselnachholen je Charge.
extension PresenceCenter {

    /// Holt die fremde Präsenz jetzt. Läuft schon ein Abruf, wird genau **ein** Nachlauf vorgemerkt
    /// (egal wie viele Anlässe dazukommen) und auf das Ende gewartet. Der Aufrufer, der nicht warten
    /// will (Download-Start), verpackt den Aufruf in einen eigenen Task.
    public func fetchNow(reason: PresenceFetchReason) async -> PresenceFetchOutcome {
        guard let current = session else { return .skipped }
        if current.halted {
            guard conditionsHold() else { return .skipped }
            session?.halted = false
            lifecycleHandler?(.resumed)
        }
        return await beginFetch(epoch: current.epoch).value
    }

    @discardableResult
    func beginFetch(epoch: UInt64) -> Task<PresenceFetchOutcome, Never> {
        if let running = fetchTask {
            fetchFollowUp = true
            return running
        }
        let task = Task { await self.fetchLoop(epoch: epoch) }
        fetchTask = task
        return task
    }

    private func fetchLoop(epoch: UInt64) async -> PresenceFetchOutcome {
        var outcome = PresenceFetchOutcome.skipped
        repeat {
            fetchFollowUp = false
            outcome = await runFetchCycle(epoch: epoch)
            recordCycleOutcome(outcome, epoch: epoch)
        } while fetchFollowUp && isCurrent(epoch)
        if isCurrent(epoch) { fetchTask = nil }
        return outcome
    }

    /// Zählt aufeinanderfolgende Fehlschläge (jede Art: Abruf, Vorbereitung, Schlüsselnachholen); ein
    /// erfolgreicher Zyklus setzt zurück. Ein übersprungener ändert nichts.
    private func recordCycleOutcome(_ outcome: PresenceFetchOutcome, epoch: UInt64) {
        guard isCurrent(epoch) else { return }
        switch outcome {
        case .failed: session?.failureStreak += 1
        case .completed:
            session?.failureStreak = 0
            shortenBackoffAfterExternalSuccess()
        case .skipped: break
        }
    }

    // MARK: - Ein Abrufzyklus

    private struct FetchProgress {
        var since: Data?
        var fullFetch: Bool
        var staleNames: [String] = []
        var recoveredZone = false
        var restartedAfterExpiry = false
        var batches = 0
        /// Eine Charge blieb unverarbeitet; ihr Token wurde nicht übernommen.
        var deferred = false

        mutating func restartFromScratch() {
            since = nil
            fullFetch = true
            staleNames = []
        }
    }

    /// Höchstens so viele Chargen je Zyklus: Eine Zone mit Präsenz hält eine Handvoll Records.
    private static let maxBatchesPerCycle = 50

    private func runFetchCycle(epoch: UInt64) async -> PresenceFetchOutcome {
        guard isCurrent(epoch) else { return .skipped }
        guard conditionsHold() else {
            haltForCondition()
            return .skipped
        }
        if let early = await prepareCycle(epoch: epoch) { return early }
        var progress = FetchProgress(since: session?.token, fullFetch: session?.token == nil)
        if let early = await drainBatches(epoch: epoch, progress: &progress) { return early }
        // Eine zurückgestellte Charge macht den Zyklus nicht erfolgreich. Mit abonniertem Konsumenten hält
        // sie den Abruf-Takt am Laufen (siehe `wantsPolling`); ohne Konsument übernehmen die externen
        // Anlässe (Vordergrund, Push, `fetchNow`).
        session?.needsRetry = progress.deferred
        publishSnapshot()
        if progress.deferred { return isCurrent(epoch) ? .failed : .skipped }
        if session?.dirty == true { requestWrite(force: false) }
        if progress.fullFetch { await cleanUp(progress.staleNames, epoch: epoch) }
        await registerIfNeeded(epoch: epoch)
        return isCurrent(epoch) ? .completed : .skipped
    }

    /// Zone, Abo und Schlüssel in dieser Sitzung herstellen. `nil`: weiter mit dem Abruf; sonst das
    /// Ergebnis, mit dem der Zyklus endet.
    private func prepareCycle(epoch: UInt64) async -> PresenceFetchOutcome? {
        if session?.zoneReady != true {
            guard await bootstrapZone(epoch: epoch) else { return isCurrent(epoch) ? .failed : .skipped }
        }
        guard session?.keyReady != true else { return nil }
        let result = await ensureKey(epoch: epoch)
        guard isCurrent(epoch) else { return .skipped }
        guard result.ready else { return .failed }
        if result.changed {
            rewriteOwnPresenceAfterKeyChange()
        } else if !currentActivity.isIdle {
            // Ein schon vor dem Sitzungsstart vorhandener Download (wiederhergestellt, oder Neustart der
            // Sitzung mit unverändertem Claim) wird jetzt veröffentlicht, nicht erst beim
            // 120-s-Erneuerungstick — im Hintergrund liefe der nie. Über den normalen Schreibpfad.
            requestWrite(force: false)
        }
        return nil
    }

    /// Liest alle Chargen des Zyklus und trägt sie ein. `nil`: fertig, weiter mit dem Abschluss.
    private func drainBatches(epoch: UInt64, progress: inout FetchProgress) async -> PresenceFetchOutcome? {
        while true {
            let batch: PresenceChangeBatch
            switch await nextBatch(epoch: epoch, progress: &progress) {
            case .batch(let received): batch = received
            case .retry: continue
            case .stop(let outcome): return outcome
            }
            let processed = await apply(batch, epoch: epoch, progress: &progress)
            guard isCurrent(epoch) else { return .skipped }
            guard processed else {
                // Vorübergehend nicht verarbeitbar (Schlüssel nicht erreichbar oder nicht speicherbar):
                // Der Token bleibt, wo er war — der nächste Anlass liest dieselbe Charge erneut. Keine
                // sofortige Wiederholung. Der Abruf endet hier, die bis dahin eingetragenen Peers werden
                // noch veröffentlicht.
                progress.deferred = true
                return nil
            }
            session?.token = batch.token
            progress.since = batch.token
            progress.batches += 1
            guard batch.moreComing, progress.batches < Self.maxBatchesPerCycle else { return nil }
        }
    }

    private enum BatchResult {
        case batch(PresenceChangeBatch)
        case retry
        case stop(PresenceFetchOutcome)
    }

    private func nextBatch(epoch: UInt64, progress: inout FetchProgress) async -> BatchResult {
        do {
            let batch = try await client.fetchChanges(since: progress.since)
            return isCurrent(epoch) ? .batch(batch) : .stop(.skipped)
        } catch {
            guard isCurrent(epoch) else { return .stop(.skipped) }
            return await recover(from: error, epoch: epoch, progress: &progress)
        }
    }

    /// Die Fehlerklassen des Abrufs: fehlende Zone und verfallener Token heilen sich je einmal je Zyklus
    /// durch einen Vollabruf; alles andere beendet den Zyklus, der nächste Anlass versucht es erneut.
    private func recover(
        from error: any Error, epoch: UInt64, progress: inout FetchProgress
    ) async -> BatchResult {
        switch error as? PresenceCloudError {
        case .zoneNotFound:
            // Cloud-Reset eines anderen Geräts mitten im Abruf: Zone, Schlüssel und Registrierung neu.
            guard !progress.recoveredZone else { return .stop(.failed) }
            progress.recoveredZone = true
            let recovered = await recoverFromMissingZone(epoch: epoch)
            guard isCurrent(epoch) else { return .stop(.skipped) }
            guard recovered else { return .stop(.failed) }
            progress.restartFromScratch()
            return .retry
        case .changeTokenExpired:
            // Token verworfen, Tabelle leer, Vollabruf ab `nil` (liefert auch den eigenen Record; die
            // Tabelle ignoriert ihn).
            guard !progress.restartedAfterExpiry else { return .stop(.failed) }
            progress.restartedAfterExpiry = true
            resetPeersAndToken()
            progress.restartFromScratch()
            return .retry
        default:
            logCloudError(error, during: "fetchChanges")
            if case PresenceCloudError.notAuthenticated = error { stopSession() }
            return .stop(.failed)
        }
    }

    // MARK: - Bootstrap und Recovery

    func bootstrapZone(epoch: UInt64) async -> Bool {
        guard ResetGate.refuse() == nil else {
            haltForCondition()
            return false
        }
        do {
            try await client.ensureZone()
        } catch {
            handleBootstrapFailure(error, epoch: epoch, step: "ensureZone")
            return false
        }
        guard isCurrent(epoch) else { return false }
        guard ResetGate.refuse() == nil else {
            haltForCondition()
            return false
        }
        do {
            try await client.ensureSubscription()
        } catch {
            handleBootstrapFailure(error, epoch: epoch, step: "ensureSubscription")
            return false
        }
        guard isCurrent(epoch) else { return false }
        session?.zoneReady = true
        return true
    }

    private func handleBootstrapFailure(_ error: any Error, epoch: UInt64, step: String) {
        guard isCurrent(epoch) else { return }
        logCloudError(error, during: step)
        if case PresenceCloudError.notAuthenticated = error { stopSession() }
    }

    func resetPeersAndToken() {
        guard let current = session else { return }
        session?.peers = PeerTable(ownDeviceID: current.deviceID)
        session?.token = nil
    }

    /// Die Zone ist weg (ein anderes Gerät hat den Cloud-Reset gemacht): Token verwerfen, Tabelle
    /// leeren und leer veröffentlichen, Zone und Abo erneut, Schlüssel neu (der Server ist leer, also
    /// `createNew`), eigene Präsenz neu registrieren. Das Abo ist datenbankweit und überlebt die
    /// Zonenlöschung; es wird trotzdem idempotent erneuert.
    func recoverFromMissingZone(epoch: UInt64) async -> Bool {
        guard session?.recovering == false else { return false }
        session?.recovering = true
        resetPeersAndToken()
        session?.zoneReady = false
        session?.keyReady = false
        session?.lastWritten = nil
        publishSnapshot()
        let ready = await bootstrapZone(epoch: epoch)
        var keyResult = KeySyncResult(ready: false, changed: false)
        if ready { keyResult = await ensureKey(epoch: epoch) }
        guard isCurrent(epoch) else { return false }
        session?.recovering = false
        guard ready, keyResult.ready else { return false }
        rewriteOwnPresenceAfterKeyChange()
        return true
    }

    // MARK: - Eine Charge auswerten

    private enum OpenResult {
        case opened(PresencePayload)
        case needsKey
        case dropped
        /// Die Meldung ist schon erloschen — bewusst weder geöffnet noch gezählt.
        case expired
    }

    private func open(_ record: PresenceCloudRecord) -> OpenResult {
        guard let active = session?.localKey else { return .dropped }
        if PresenceKeyPolicy.mustRefetch(sealedKeyID: record.sealed.keyID, localKeyID: active.keyID) {
            return .needsKey
        }
        do {
            return .opened(try PresenceSealing.openPresence(record.sealed, key: active.key))
        } catch PresenceSealingError.keyIDMismatch {
            return .needsKey
        } catch {
            // Manipuliert oder defekt (passende `keyID`, aber nicht öffenbar): verwerfen, nie wiederholen.
            return .dropped
        }
    }

    /// Trägt eine Charge ein. `false`: vorübergehend nicht vollständig verarbeitbar — vom bewussten
    /// Verwerfen veralteter Records ausdrücklich getrennt.
    private func apply(
        _ batch: PresenceChangeBatch, epoch: UInt64, progress: inout FetchProgress
    ) async -> Bool {
        guard let current = session else { return true }
        let ownName = current.deviceID.description
        for name in batch.deletedNames {
            if let uuid = UUID(uuidString: name) { session?.peers.remove(PresenceDeviceID(uuid)) }
        }
        var needKey: [PresenceCloudRecord] = []
        var dropped = 0
        noteForeignRecords(in: batch, ownName: ownName)
        for record in batch.records where record.name != ownName {
            switch ingest(record, progress: &progress) {
            case .needsKey: needKey.append(record)
            case .dropped: dropped += 1
            case .opened, .expired: break
            }
        }
        if !needKey.isEmpty {
            guard case .resolved(let discarded) = await reopenAfterKeyRefetch(needKey, epoch: epoch) else {
                return false
            }
            dropped += discarded
        }
        if dropped > 0 {
            presenceLogger.notice("Präsenz: \(dropped, privacy: .public) Records verworfen")
        }
        return true
    }

    /// Merkt, dass die Zone ein anderes registriertes Gerät kennt (B-860 PR 3b: Grundlage der Frage nach dem lokalen Netz).
    private func noteForeignRecords(in batch: PresenceChangeBatch, ownName: String) {
        if batch.records.contains(where: { $0.name != ownName }) { session?.sawForeignRecord = true }
    }

    /// Ein fremder Record: vormerken zum Aufräumen, wenn alt, sonst öffnen und eintragen.
    private func ingest(_ record: PresenceCloudRecord, progress: inout FetchProgress) -> OpenResult {
        let age = clock().timeIntervalSince(record.serverModified)
        // Aufräumen nur nach einem Vollabruf: Delta-Abrufe liefern alte Records nie.
        if progress.fullFetch, age > timing.staleRecordAge { progress.staleNames.append(record.name) }
        // Erloschene Meldungen werden nicht geöffnet: Sie änderten nichts und kosteten bei einer
        // alten `keyID` ein sinnloses Nachholen des Schlüssels.
        guard age < PresenceProtocol.validity else { return .expired }
        let result = open(record)
        if case .opened(let payload) = result {
            session?.peers.upsert(payload, source: .cloud(serverModified: record.serverModified))
        }
        return result
    }

    enum KeyRefetchOutcome {
        /// Abschließend behandelt; `dropped` Records wurden bewusst verworfen.
        case resolved(dropped: Int)
        /// Der Schlüssel war vorübergehend nicht zu holen oder zu speichern (oder die Sitzung endete):
        /// nichts verwerfen, die Charge bleibt für den nächsten Anlass.
        case deferred
    }

    /// **Höchstens ein** `fetchKey()` je Charge. Stimmt der Serverschlüssel mit einem Record überein,
    /// wird er übernommen und die Charge erneut geöffnet; stammt der Record aus einem alten Schlüssel
    /// (das andere Gerät hat noch nicht nachgezogen), wird er bewusst verworfen — es heilt sich, sobald
    /// jenes Gerät unsere `keyID` liest. Ein Fehler beim Holen oder Speichern ist dagegen **kein**
    /// Verwerfen, sondern `.deferred`.
    private func reopenAfterKeyRefetch(
        _ records: [PresenceCloudRecord], epoch: UInt64
    ) async -> KeyRefetchOutcome {
        let lookup = await lookUpServerKey(epoch: epoch)
        guard isCurrent(epoch) else { return .deferred }
        let serverRecord: PresenceKeyRecord
        switch lookup {
        case .unavailable: return .deferred
        case .absent: return .resolved(dropped: records.count)
        case .record(let record):
            guard record.keyID != session?.localKey?.keyID else { return .resolved(dropped: records.count) }
            serverRecord = record
        }
        guard adopt(serverRecord).ready else { return .deferred }
        rewriteOwnPresenceAfterKeyChange()
        var dropped = 0
        for record in records {
            guard record.sealed.keyID == serverRecord.keyID else {
                dropped += 1
                continue
            }
            if case .opened(let payload) = open(record) {
                session?.peers.upsert(payload, source: .cloud(serverModified: record.serverModified))
            } else {
                dropped += 1
            }
        }
        return .resolved(dropped: dropped)
    }

    // MARK: - Aufräumen und Registrierung

    /// Einmal je Sitzung, nur nach einem Vollabruf, nie der eigene Record; Fehler folgenlos.
    private func cleanUp(_ names: [String], epoch: UInt64) async {
        guard isCurrent(epoch), session?.cleanedUp == false else { return }
        session?.cleanedUp = true
        guard !names.isEmpty, ResetGate.refuse() == nil else { return }
        do {
            try await client.deleteRecords(names: names)
        } catch {
            logCloudError(error, during: "deleteRecords")
        }
    }

    /// Jedes Gerät schreibt einmal eine Präsenz „nichts“, sobald ein Grenze-1-Konto existiert — sonst
    /// taucht ein Gerät, das noch nie gespielt hat, in der Zone nie auf. Einmal je Sitzung.
    private func registerIfNeeded(epoch: UInt64) async {
        // Ein nicht-idle Gerät schreibt ohnehin; die Registrierung wäre ein zweiter, überflüssiger Schreibvorgang.
        guard let current = session, current.epoch == epoch, current.keyReady, currentActivity.isIdle,
              !current.hasWritten, !current.registrationRequested else { return }
        guard await hasSingleConnectionAccount() else { return }
        guard isCurrent(epoch), session?.registrationRequested == false else { return }
        session?.registrationRequested = true
        requestWrite(force: true, registration: true)
    }

    // MARK: - Protokoll

    func logCloudError(_ error: any Error, during step: String) {
        let code: String
        switch error as? PresenceCloudError {
        case .zoneNotFound: code = "zoneNotFound"
        case .changeTokenExpired: code = "tokenExpired"
        case .notAuthenticated: code = "notAuthenticated"
        case .transient: code = "transient"
        case .permanent(let number): code = "permanent-\(number)"
        case nil: code = "other"
        }
        presenceLogger.error("Präsenz \(step, privacy: .public) fehlgeschlagen: \(code, privacy: .public)")
    }
}

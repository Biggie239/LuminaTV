import Foundation
import IPTVModels

/// Der Lebensbeweis für einen synthetisierten Versuch nach dem Wechsel auf `unrestricted` (B-735).
///
/// **Warum er existiert:** Die Pflicht-Neustart-Regel aus ADR 0004 ist berechtigt — eine selbst
/// synthetisierte NAT64-Adresse ist nur im Mobilfunknetz ihrer Entstehung routbar und zeigt nach
/// dem Wechsel stumm ins Leere. Sie brach aber **auf Verdacht** ab, während derselbe Code sonst
/// überall vor einem Abbruch den Byte-Stand erfragt. Belegt am 2026-08-19: 400 MB, später knapp
/// vier Gigabyte, vernichtet, weil WLAN dazukam.
///
/// **Die eine Formulierung:** Beim Klassenwechsel wird eine Fortschritts-Frist geschärft. Bei
/// Ablauf liest der Transport den Byte-Stand und bricht im selben Block nur ab, wenn nichts
/// gewachsen ist. Gewachsene Bytes schärfen mit neuer Basislinie erneut; ein Terminalereignis
/// und jede beendete Netz-Epoche räumen den Griff.
/// **Geteilt mit der Fortschritts-Frist des teuren Pfads** (B-735 PR 2): Kein Feld ist
/// synthese-spezifisch — Basislinie, Frist-Griff, Epoche und Token beschreiben beide Wächter
/// vollständig. Eine feldgleiche zweite Struktur daneben wäre das Duplikat, das in diesem
/// Projekt schon zweimal auseinandergelaufen ist. Die **Logik** teilen sie bewusst nicht: Ihre
/// Ausgänge sind verschieden (Verdrängung mit Roh-Neustart hier, Rückkehr nach `queued` dort).
struct DownloadProgressWatch {
    var handle: DownloadDeadlineHandle
    var baseline: Int64
    var epoch: DownloadHealingGeneration
    /// Bindet den Frist-Callback an genau diesen Griff. Ein abbestellter Callback, der schon vor
    /// der Tür des Aktors steht, darf den Nachfolger nicht aus der Map nehmen.
    var token: UUID
    /// Die App-Lage beim Schärfen (`appActivityRevision`), nur für Fristen, die zur Zurückstellung
    /// führen können (B-920). `nil`: Die Frist fragt die App-Lage nicht.
    var appRevision: UInt64?
}

extension DownloadCoordinator {

    /// Schärft die Überwachung — **nur** für den synthetisierten Versuch unter `unrestricted`.
    ///
    /// `replacing` ist der Lebensbeweis: Die Basislinie hat sich verschoben, die Frist beginnt
    /// neu. Ohne dieses Flag bleibt ein schon stehender Griff stehen; sonst setzte jeder
    /// Scheduler-Durchlauf die Minute zurück und ein stummer Transfer würde nie verdrängt.
    func armSynthesizedPathWatch(
        attemptID: UUID, pool: DownloadSessionPool, replacing: Bool = false
    ) async {
        guard networkClass == .unrestricted else { return }
        let epoch = healingEpoch.generation
        if !replacing, let existing = synthesizedPathWatches[attemptID], existing.epoch == epoch {
            return
        }
        guard let baseline = await transport.receivedByteCount(attemptID: attemptID) else {
            logDownloadSynthesizedPathWatch(
                attemptID: attemptID, pool: pool, networkClass: networkClass,
                outcome: .noTask
            )
            return
        }
        guard networkClass == .unrestricted, activeAttempt?.id == attemptID,
              healingEpoch.generation == epoch else { return }
        synthesizedPathWatches.removeValue(forKey: attemptID)?.handle.cancel()
        let token = UUID()
        let handle = deadlines.schedule(
            after: DownloadPolicy.synthesizedPathWatchTimeout
        ) { [weak self] in
            await self?.synthesizedPathWatchExpired(attemptID: attemptID, token: token)
        }
        synthesizedPathWatches[attemptID] = DownloadProgressWatch(
            handle: handle, baseline: baseline, epoch: epoch, token: token
        )
        logDownloadSynthesizedPathWatch(
            attemptID: attemptID, pool: pool, networkClass: networkClass,
            outcome: replacing ? .bytesGrew : .armed, baseline: baseline
        )
    }

    func disarmSynthesizedPathWatch(attemptID: UUID) {
        synthesizedPathWatches.removeValue(forKey: attemptID)?.handle.cancel()
        guard synthesizedCancelPermit?.attemptID == attemptID else { return }
        synthesizedCancelPermit?.permit.invalidate()
    }

    func disarmAllSynthesizedPathWatches() {
        for watch in synthesizedPathWatches.values { watch.handle.cancel() }
        synthesizedPathWatches.removeAll()
        synthesizedCancelPermit?.permit.invalidate()
        synthesizedCancelPermit = nil
    }

    /// Die Frist ist abgelaufen. Ob daraus eine Verdrängung folgt, entscheidet der Byte-Stand —
    /// im selben Block auf der Delegate-Reihe, nicht an der Uhr.
    private func synthesizedPathWatchExpired(attemptID: UUID, token: UUID) async {
        guard synthesizedPathWatches[attemptID]?.token == token,
              let watch = synthesizedPathWatches.removeValue(forKey: attemptID) else { return }
        guard let active = activeAttempt, active.id == attemptID else {
            logDownloadSynthesizedPathWatch(
                attemptID: attemptID, pool: nil, networkClass: networkClass, outcome: .attemptGone
            )
            return
        }
        guard networkClass == .unrestricted else {
            logDownloadSynthesizedPathWatch(
                attemptID: attemptID, pool: active.pool, networkClass: networkClass,
                outcome: .networkNoLongerUnrestricted
            )
            return
        }
        guard watch.epoch == healingEpoch.generation else {
            logDownloadSynthesizedPathWatch(
                attemptID: attemptID, pool: active.pool, networkClass: networkClass,
                outcome: .epochEnded
            )
            return
        }
        guard let received = await transport.receivedByteCount(attemptID: attemptID) else {
            logDownloadSynthesizedPathWatch(
                attemptID: attemptID, pool: active.pool, networkClass: networkClass,
                outcome: .attemptGone
            )
            return
        }
        if received > watch.baseline {
            await armSynthesizedPathWatch(attemptID: attemptID, pool: active.pool, replacing: true)
            return
        }
        guard let row = await pathWatchRow(attemptID: attemptID, pool: active.pool) else { return }
        await stopSilentSynthesizedTransfer(
            row, attemptID: attemptID, pool: active.pool, baseline: watch.baseline
        )
    }

    private func pathWatchRow(
        attemptID: UUID, pool: DownloadSessionPool
    ) async -> DownloadSnapshot? {
        do {
            // Dieselbe Lesenaht wie der Aktivierungs-Neustart: Im Test fehlbar, produktiv die Registry.
            guard let match = try await activationAttemptLookup(attemptID) else {
                logDownloadSynthesizedPathWatch(
                    attemptID: attemptID, pool: pool, networkClass: networkClass,
                    outcome: .attemptGone
                )
                return nil
            }
            if match.role == .retained {
                guard match.resumeStatus == .preparing || match.resumeStatus == .downloading,
                      !match.awaitsTerminalEvent else {
                    logDownloadSynthesizedPathWatch(
                        attemptID: attemptID, pool: pool, networkClass: networkClass,
                        outcome: .attemptGone
                    )
                    return nil
                }
            }
            return match.snapshot
        } catch {
            // **Ein Lesefehler ist keine Antwort.** Dieselbe Hausregel wie die Erste-Byte-Frist:
            // die Überwachung ist schon entnommen; ohne erneutes Schärfen liefe ein stummer
            // Transfer in die 24-Stunden-Frist.
            await armSynthesizedPathWatch(attemptID: attemptID, pool: pool)
            logDownloadSynthesizedPathWatch(
                attemptID: attemptID, pool: pool, networkClass: networkClass,
                outcome: .rowUnreadable
            )
            return nil
        }
    }

    /// Erst persistieren, dann im selben Transport-Block den Byte-Stand prüfen und nur bei
    /// Stille abbrechen. Zwischen Lesen und Abbrechen liegt kein Wartepunkt.
    private func stopSilentSynthesizedTransfer(
        _ row: DownloadSnapshot, attemptID: UUID, pool: DownloadSessionPool, baseline: Int64
    ) async {
        let outcome = await persistPreemptionIntent(row, attemptID: attemptID, pool: pool)
        switch outcome {
        case .withdrawn, .notRequested:
            logDownloadPreemption(
                attemptID: attemptID, pool: pool,
                networkClass: networkClass ?? .unrestricted, outcome: outcome
            )
            // Die Überwachung ist beim Ablauf schon entnommen. Ohne Abbruch muss sie wieder
            // stehen, sonst läuft ein stiller Transfer in die 24-Stunden-Grenze.
            await armSynthesizedPathWatch(attemptID: attemptID, pool: pool)
            return
        case .withdrawalRejected:
            logDownloadPreemption(
                attemptID: attemptID, pool: pool,
                networkClass: networkClass ?? .unrestricted, outcome: outcome
            )
            return
        case .cancelRequested:
            break
        }
        // Der Schreibvorgang oben hat den Aktor freigegeben. Dieselbe Prüfung wie die
        // Erste-Byte-Frist: Kippt die Netzlage in dieser Lücke, wäre der Abbruch dieselbe
        // Fehlentscheidung wie eine Verdrängung, die niemandem mehr hilft.
        guard networkClass == .unrestricted else {
            await withdrawAndRearmIfQualified(row, attemptID: attemptID, pool: pool)
            return
        }
        // **Der Guard sitzt IM Abbruch, nicht davor.** Byte-Stand und Erlaubnis werden auf der
        // Delegate-Reihe im selben Block gelesen. Die Erlaubnis wird hier ausgestellt und bei
        // jedem Verlassen von `unrestricted` ungültig — auch wenn die Überwachung schon entnommen
        // ist und `disarm` sie deshalb sonst nicht mehr fände.
        let permit = DownloadCancellationPermit()
        synthesizedCancelPermit = (attemptID, permit)
        let runID = activeAttempt?.id == attemptID ? activeAttempt?.runID : nil
        let cancellation = await transport.cancelIfWithoutBytes(
            attemptID: attemptID, beyond: baseline, permit: permit
        )
        if synthesizedCancelPermit?.permit === permit { synthesizedCancelPermit = nil }
        if cancellation == .cancelled || cancellation == .noTask {
            recordCancellationSpoken(attemptID: attemptID, runID: runID)
        }
        await concludeSilentCancellation(
            cancellation, row: row, attemptID: attemptID, pool: pool
        )
    }

    private func concludeSilentCancellation(
        _ cancellation: DownloadCancellationOutcome,
        row: DownloadSnapshot, attemptID: UUID, pool: DownloadSessionPool
    ) async {
        switch cancellation {
        case .cancelled:
            logDownloadPreemption(
                attemptID: attemptID, pool: pool,
                networkClass: networkClass ?? .unrestricted, outcome: .cancelRequested
            )
        case .bytesArrived:
            await withdrawAndRearmIfQualified(
                row, attemptID: attemptID, pool: pool, replacing: true
            )
        case .noLongerWanted:
            await withdrawAndRearmIfQualified(row, attemptID: attemptID, pool: pool)
            logDownloadSynthesizedPathWatch(
                attemptID: attemptID, pool: pool, networkClass: networkClass,
                outcome: .networkNoLongerUnrestricted
            )
        case .noTask:
            logDownloadSynthesizedPathWatch(
                attemptID: attemptID, pool: pool, networkClass: networkClass,
                outcome: .attemptGone
            )
        }
    }

    /// Jede erfolgreiche Rücknahme nach verbrauchter Überwachung schärft neu, wenn die Lage
    /// das noch hergibt. Sonst bleibt nach einem Rundlauf während des Schreibens ein stiller
    /// Transfer ohne Frist stehen.
    private func withdrawAndRearmIfQualified(
        _ row: DownloadSnapshot, attemptID: UUID, pool: DownloadSessionPool,
        replacing: Bool = false
    ) async {
        let withdrawn = await withdrawPreemption(row, attemptID: attemptID, pool: pool)
        logDownloadPreemption(
            attemptID: attemptID, pool: pool,
            networkClass: networkClass ?? .unrestricted,
            outcome: withdrawn ? .withdrawn : .withdrawalRejected
        )
        if withdrawn {
            await armSynthesizedPathWatch(
                attemptID: attemptID, pool: pool, replacing: replacing
            )
        }
    }
}

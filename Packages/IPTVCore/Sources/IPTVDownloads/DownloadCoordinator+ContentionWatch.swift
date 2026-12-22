import Foundation
import IPTVModels
import IPTVSync

/// Die Zugangs-Wache (B-859): Sie erkennt einen Transfer, der **nach seinem ersten Byte**
/// verstummt, und stellt ihn zurück, **bevor** der Anbieter ihn kappt.
///
/// **Warum es sie braucht, obwohl `DownloadContentionCheck` das Kappen erkennt:** Kappt der
/// Anbieter, endet der Auftrag mit -1005 und der Hintergrunddienst wiederholt ihn selbst — der
/// Fortsetzungsblock entsteht nur, wenn WIR den noch laufenden Auftrag mit
/// `cancel(byProducingResumeData:)` beenden oder der Fehler ihn mitliefert. Die Wache holt den
/// Auftrag deshalb nach 20 Sekunden Stillstand selbst ab und sichert so den Teilstand.
///
/// **Gilt auf jeder Netzklasse außer offline.** Auf dem teuren Pfad läuft daneben die
/// Fortschritts-Frist aus B-735 PR 2 mit derselben Minute. Welche zuerst abläuft, ändert nichts:
/// Ohne Netzklassengrenze seit Versuchsbeginn leitet auch sie in dieselbe Zurückstellung
/// (`suspendSilentTransfer`), die Zeile wartet mit Fortsetzungsblock auf „Jetzt fortsetzen".
/// Nur nach einer echten Grenze bleibt ihr bisheriger Heilweg nach `queued`.
///
/// **Schärf-Bedingung:** Seit dem Beginn des Versuchs lag keine Netzklassengrenze. Stillstand nach
/// einem Pfadwechsel hat eine näherliegende Ursache als einen fremd belegten Zugang, und dort
/// gelten die bisherigen Wege (`networkClassChangedMidTransfer`).
extension DownloadCoordinator {

    /// Schärft die Wache mit der Basislinie des ersten Byte-Stands. Synchron und billig: Sie läuft
    /// im heißen Fortschrittspfad, bis der Griff steht.
    func armContentionWatch(attemptID: UUID, baseline: Int64) {
        guard let contentionDeadlines, let active = activeAttempt, active.id == attemptID,
              DownloadPolicy.contentionApplies(to: limitOfAttempt(attemptID)),
              let networkClass,
              let timeout = DownloadPolicy.contentionStallTimeout(on: networkClass),
              networkClassBoundaries <= active.bornAtBoundaries else { return }
        contentionWatches.removeValue(forKey: attemptID)?.handle.cancel()
        let token = UUID()
        let handle = contentionDeadlines.schedule(after: timeout) { [weak self] in
            await self?.contentionWatchExpired(attemptID: attemptID, token: token)
        }
        contentionWatches[attemptID] = DownloadProgressWatch(
            handle: handle, baseline: baseline, epoch: healingEpoch.generation, token: token,
            appRevision: appActivityRevision
        )
    }

    /// Die zuletzt gelesene Grenze hinter dem Versuch. Unbekannt (kein Eintrag) heißt wie überall
    /// Verhalten vor B-859 — keine Wache.
    func limitOfAttempt(_ attemptID: UUID) -> ConnectionLimit {
        guard let sourceID = attemptSources[attemptID] else { return .unknown }
        return limitBySource[sourceID] ?? .unknown
    }

    func disarmContentionWatch(attemptID: UUID) {
        contentionWatches.removeValue(forKey: attemptID)?.handle.cancel()
        guard contentionCancelPermit?.attemptID == attemptID else { return }
        contentionCancelPermit?.permit.invalidate()
    }

    func disarmAllContentionWatches() {
        for watch in contentionWatches.values { watch.handle.cancel() }
        contentionWatches.removeAll()
        contentionCancelPermit?.permit.invalidate()
        contentionCancelPermit = nil
    }

    /// Die Frist ist abgelaufen. Ob der Transfer wirklich still ist, entscheidet der Byte-Stand
    /// beim Transport — im selben Block wie der Abbruch, nicht an der Uhr.
    private func contentionWatchExpired(attemptID: UUID, token: UUID) async {
        guard contentionWatches[attemptID]?.token == token,
              let watch = contentionWatches.removeValue(forKey: attemptID) else { return }
        // B-920: Jeder Ausgang einer gültigen Frist hinterlässt eine Zeile — welcher Weg zu
        // „Zugang anderswo genutzt" führte, war am Gerät sonst nicht zu klären. Ausnahmen mit
        // Absicht: ein veralteter Rückruf (falsches Token) ist keine Entscheidung, und der
        // Fortschritts-Ausgang käme bei jedem gesunden Transfer alle 20 bis 60 Sekunden und
        // flutete das dauerhafte Protokoll.
        var receivedCount: Int64?
        func log(_ outcome: DownloadContentionWatchOutcome) {
            logDownloadContentionWatch(
                attemptID: attemptID, outcome: outcome, networkClass: self.networkClass,
                baseline: watch.baseline, received: receivedCount
            )
        }
        guard let active = activeAttempt, active.id == attemptID, let networkClass else {
            log(.attemptNotActive)
            return
        }
        // Offline ist Stillstand kein Hinweis auf einen fremd belegten Zugang — die Wache urteilt
        // nicht. Der folgende Aufruf legt offline keine neue Frist an (`armContentionWatch`
        // verlangt eine Frist zur Netzklasse); die Zeile sagt deshalb nur „offline".
        guard DownloadPolicy.contentionStallTimeout(on: networkClass) != nil else {
            log(.offline)
            armContentionWatch(attemptID: attemptID, baseline: watch.baseline)
            return
        }
        guard sourceBoundaries() <= active.bornAtBoundaries else {
            log(.boundarySinceStart)
            return
        }
        receivedCount = await transport.receivedByteCount(attemptID: attemptID)
        guard let received = receivedCount else { return log(.noTask) }
        if received > watch.baseline {
            return armContentionWatch(attemptID: attemptID, baseline: received)
        }
        // B-920: Lag die App seit dem Schärfen nicht durchgehend im Vordergrund, ist Stille kein
        // Befund — neues Fenster mit derselben Basislinie, das jetzt unter der aktuellen Lage gilt.
        guard await stallWindowCounts(appRevision: watch.appRevision) else {
            log(.appPhaseChanged)
            armContentionWatch(attemptID: attemptID, baseline: watch.baseline)
            return
        }
        let match: DownloadAttemptMatch?
        do {
            match = try await activationAttemptLookup(attemptID)
        } catch {
            // Ein Lesefehler ist keine Antwort (Hausregel von B-676): weiter wachen.
            log(.lookupFailed)
            armContentionWatch(attemptID: attemptID, baseline: watch.baseline)
            return
        }
        guard let match, match.role == .current, match.snapshot.status == .downloading else {
            log(.noCurrentDownloadingMatch)
            return
        }
        log(.suspensionRequested)
        await suspendSilentTransfer(
            match.snapshot, attemptID: attemptID, pool: active.pool, watch: watch,
            trigger: .contentionWatch
        )
    }

    /// Erst persistieren, dann im selben Transport-Block den Byte-Stand prüfen und nur bei Stille
    /// zurückstellen — dieselbe Reihenfolge wie bei jeder Verdrängung.
    ///
    /// `trigger` dient nur der Diagnose (B-920): Beide Fristen führen hierher, und erst die Zeile
    /// `dl-contention-suspend` zeigt, welche gehandelt hat und wie es ausging.
    ///
    /// `watch` ist die auslösende Frist: Ihre Basislinie entscheidet über Stille, ihre App-Lage
    /// beim Schärfen wird nach dem Schreibvorgang zusammen mit Versuch und Netzgrenze erneut
    /// geprüft (B-920).
    func suspendSilentTransfer(
        _ row: DownloadSnapshot, attemptID: UUID, pool: DownloadSessionPool,
        watch: DownloadProgressWatch, trigger: DownloadSuspensionTrigger
    ) async {
        let baseline = watch.baseline
        func log(_ outcome: DownloadSilentSuspensionOutcome) {
            logDownloadSilentSuspension(
                attemptID: attemptID, trigger: trigger, outcome: outcome,
                networkClass: networkClass, baseline: baseline
            )
        }
        guard let result = await applyTerminalAndSettle(
            .suspensionRequested(attemptID: attemptID, reason: .accessContended), to: row.id
        ), result.accepted else {
            log(.requestNotAccepted)
            return
        }
        // B-920: Die App-Lage zuerst an der Quelle — der letzte Wartepunkt vor der Entscheidung.
        let windowCounts = await stallWindowCounts(appRevision: watch.appRevision)
        // **Ab hier ohne Unterbrechung bis zur Entscheidung.** Der Schreibvorgang hat den Aktor
        // freigegeben; kippte das Netz in dieser Lücke, wäre die Zurückstellung eine Fehlentscheidung.
        guard let active = activeAttempt, active.id == attemptID,
              sourceBoundaries() <= active.bornAtBoundaries else {
            log(.attemptOrNetworkChanged)
            _ = await withdrawPreemption(row, attemptID: attemptID, pool: pool)
            return
        }
        // B-920: Hat sich die App-Lage geändert, ist die Stille kein Befund mehr. Die auslösende
        // Frist war schon entnommen — sie wird mit derselben Basislinie neu geschärft.
        guard windowCounts, stallJudgementAllowed(appRevision: watch.appRevision) else {
            log(.appPhaseChanged)
            if await withdrawPreemption(row, attemptID: attemptID, pool: pool) {
                await rearmStallWatch(trigger, attemptID: attemptID, pool: pool, baseline: baseline)
            }
            return
        }
        let permit = stallCancellationPermit(appRevision: watch.appRevision)
        contentionCancelPermit = (attemptID, permit)
        let outcome = await transport.suspendIfWithoutBytes(
            attemptID: attemptID, beyond: baseline, permit: permit
        )
        if contentionCancelPermit?.permit === permit { contentionCancelPermit = nil }
        if outcome == .cancelled || outcome == .noTask {
            recordCancellationSpoken(attemptID: attemptID, runID: active.runID)
        }
        log(DownloadSilentSuspensionOutcome(outcome))
        await concludeSilentSuspension(
            outcome, row: row, attemptID: attemptID, pool: pool,
            rearm: (trigger, baseline)
        )
    }

    /// Der Ausgang des Transport-Blocks von `suspendSilentTransfer`. `rearm` nennt die auslösende
    /// Frist und ihre Basislinie für ein erneutes Schärfen.
    private func concludeSilentSuspension(
        _ outcome: DownloadCancellationOutcome, row: DownloadSnapshot, attemptID: UUID,
        pool: DownloadSessionPool, rearm: (trigger: DownloadSuspensionTrigger, baseline: Int64)
    ) async {
        let (trigger, baseline) = rearm
        switch outcome {
        case .cancelled:
            // Das terminale Ereignis (`taskSuspended`) führt die Zeile nach `suspended`.
            break
        case .bytesArrived:
            // Der Transfer lebt: Die Absicht wird zurückgenommen, die Wache wacht weiter.
            if await withdrawPreemption(row, attemptID: attemptID, pool: pool) {
                armContentionWatch(attemptID: attemptID, baseline: baseline)
            }
        case .noLongerWanted:
            // Erlaubnis entzogen — etwa durch eine zugestellte Änderung der App-Lage (B-920).
            // Die auslösende Frist wird neu geschärft, nicht nur die Zugangs-Wache.
            if await withdrawPreemption(row, attemptID: attemptID, pool: pool) {
                await rearmStallWatch(trigger, attemptID: attemptID, pool: pool, baseline: baseline)
            }
        case .noTask:
            // Sein terminales Ereignis ist unterwegs und führt die Zeile aus `preempting`.
            break
        }
    }

    /// Schärft die Frist neu, die eine zurückgenommene stille Zurückstellung ausgelöst hatte
    /// (B-920). Beide Schärfwege prüfen selbst, ob Versuch und Netz noch passen.
    private func rearmStallWatch(
        _ trigger: DownloadSuspensionTrigger, attemptID: UUID, pool: DownloadSessionPool,
        baseline: Int64
    ) async {
        switch trigger {
        case .contentionWatch:
            armContentionWatch(attemptID: attemptID, baseline: baseline)
        case .progressStall:
            await armProgressStallWatch(
                attemptID: attemptID, pool: pool, baseline: baseline, replacing: true,
                rearmOutcome: .appPhaseRearmed
            )
        }
    }
}

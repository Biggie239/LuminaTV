import Foundation
import SwiftData
import Synchronization
import IPTVModels

/// **Ein Lauf des Koordinators** für ein Ziel. Er gehört dem Koordinator, nicht den Aufrufern: Die Wünsche
/// (`interests`) kommen und gehen. Nur auf dem Koordinator berührt (daher kein `Sendable`).
final class EPGCoordinatorJob {
    let runID = UUID()
    let target: EPGRefreshTarget
    /// Sobald ein Handstart beteiligt ist, bleibt der Lauf ein Handstart (E-3): Der Rückzug der Aufrufer beendet ihn nicht.
    var isManual: Bool
    /// Trägt ein Systemauftrag diesen Lauf (B-905 PR 9)? Wie `isManual` ein Merkmal des Laufs: Sobald ein getragener Wunsch
    /// beteiligt ist — beim Anlegen, Beitritt (beide Reihenfolgen) oder in der Übergabe —, bleibt der Lauf getragen.
    /// Nur der Koordinator setzt es (`markCarried`).
    fileprivate(set) var isCarried: Bool
    /// Die Hintergrund-Epoche (nicht getragene Art) beim Anlegen: Eine verspätete Hintergrundmeldung trifft nur Läufe, die
    /// davor entstanden (AO9-11).
    let createdAtEpoch: UInt64
    /// Für die Neuprüfung unmittelbar vor dem Start (K-27); von der ersten Automatik, die den Lauf anlegte.
    let network: NetworkState
    let now: Date
    /// Die Reset-Sperre des Wunschs, der den Lauf anlegte — vom Einstieg erfasst, nie aus der Task gelesen, die gerade läuft.
    let quiesce: ActivityQuiesce
    /// Die Epoche der Reset-Sperre beim Anlegen: Stieg sie seither, begann ein Reset — auch ein schon freigegebener.
    let quiesceEpoch: UInt64
    var interests: [UUID: CheckedContinuation<EPGRunResult?, Never>] = [:]
    /// Wünsche, die dem laufenden, noch nicht angemeldeten Lauf nur **vorläufig** beitraten (§24.18 AK-3): Sie bleiben in
    /// `interests`; ihre Anfrage steht hier, bis die Anmeldung gegen die tatsächliche Fassung entschieden ist.
    var pending: [UUID: EPGRunRequest] = [:]
    var task: Task<Void, Never>?
    /// Die Stufe ändert nur der Koordinator: `pump` (waiting → running) und `revoke(_:)` (→ revoked).
    private(set) var stage: EPGJobStage = .waiting
    /// Der Auftrag dieses Laufs, sobald er angemeldet ist (nur externe Quellen): Datenbank-Auftragskennung und
    /// Adressfassung. Der Abgleich braucht sie für den beobachteten Widerruf (E-2 (b)).
    let admittedOrder = EPGAdmittedOrderBox()

    init(request: EPGRunRequest, epoch: UInt64) {
        target = request.target
        isManual = !request.mode.isAutomatic
        isCarried = request.isCarried
        createdAtEpoch = epoch
        if case .automatic(let network) = request.mode { self.network = network } else { self.network = .unmetered }
        now = request.now
        quiesce = request.quiesce
        quiesceEpoch = request.epoch
    }

    func markRunning() {
        if stage == .waiting { stage = .running }
    }

    /// Nur `EPGRefreshCoordinator.revoke(_:)` ruft das: der einzige Ort, an dem eine Stufe `revoked` wird.
    func markRevoked() { stage = .revoked }

    /// Darf dieser Lauf noch starten, schreiben oder sein Ergebnis melden?
    var isStillAllowed: Bool { quiesce.mayStart() && quiesce.epoch == quiesceEpoch }

    /// Gehört der Wunsch zur selben Reset-Sperre und -Epoche wie dieser Lauf? Nur dann darf er sich anschließen (§24.18 AK-4):
    /// Ein Lauf, den ein Reset überholt hat, endet ohne Ergebnis, und ein Wunsch mit anderer Sperre gehört nicht in ihn.
    func isCompatible(with request: EPGRunRequest) -> Bool {
        isStillAllowed && quiesce === request.quiesce && quiesceEpoch == request.epoch
    }
}

/// Der Auftrag eines Laufs, gesetzt unter dem Tor der Quelle und gelesen vom Abgleich — deshalb ein Kasten mit Sperre.
final class EPGAdmittedOrderBox: Sendable {
    struct Order: Equatable, Sendable {
        let attemptID: UUID
        let addressVersionID: UUID?
        /// Der Meldezähler des Ziels (`localNoteCount`) im Augenblick der Anmeldung, **unter dem Tor** gelesen (§25 T4): Jede spätere
        /// Meldung hat den Lauf mit der alten Adresse angetroffen, jede frühere nicht.
        var notesAtAdmission = 0
    }

    private let value = Mutex<Order?>(nil)
    var order: Order? { value.withLock { $0 } }
    func set(_ order: EPGOrder, notes: Int = 0) {
        value.withLock {
            $0 = Order(attemptID: order.attemptID, addressVersionID: order.addressVersionID, notesAtAdmission: notes)
        }
    }
}

/// **Wer eine Anmeldung beobachten will** (B-905 PR 5c, E-2 (b), Anbieter-Lauf): Der Koordinator setzt den Beobachter
/// als Task-Wert um den Abruf des Anbieters. Nur Anmeldungen **in dieser Task** (der Importer des Laufs) melden sich;
/// ein Vollimport in einer anderen Task sieht ihn nie — so kann der Abgleich dessen Auftrag nicht für den des Laufs
/// halten. Der Importer selbst bleibt unverändert.
enum EPGOrderObservation {
    @TaskLocal static var current: (@Sendable (EPGOrder) -> Void)?
}

/// **Wer eine lokale Adressänderung gemeldet haben will** (B-905 PR 7a, §25 T4): Der Nachzug läuft im Abgleich in einer Task, die
/// der Koordinator mit diesem Wert umgibt; die Fassade setzt ihn an ihrem `EPGAddressChange`. Gemeldet wird **unter dem Tor der
/// Quelle, vor der frischen Kennung** — dort kann sich kein Lauf mehr anmelden, bis die Änderung abgeschlossen ist.
enum EPGLocalChangeObservation {
    @TaskLocal static var current: (@Sendable (UUID) async -> Void)?
}

/// **Die Zulassung der Automatik für eine externe Quelle:** wie die Auftragsprüfung, verlangt beim Anmelden zusätzlich
/// eine lokale Adresse — **unter dem Tor und vor dem Schreiben der Versuchszeit.** So entsteht bei der Automatik
/// ohne Adresse (auch wenn sie erst zwischen Planung und Anmeldung verschwand) kein Versuch (K-09, K-10). Der
/// Handstart nimmt diese Zulassung nicht: Er schreibt `addressMissing` über die Prüfung.
struct EPGAutomaticAdmission: EPGOrderGuard {
    let base: any EPGOrderGuard
    let entryID: UUID
    let container: ModelContainer
    let addresses: (any EPGAddressStoring)?
    /// Wurde die Anmeldung wegen der fehlenden Adresse verneint? (Dann ist das Ergebnis `unavailable`, nicht `superseded`.)
    let deniedForAddress: DeniedFlag

    final class DeniedFlag: Sendable {
        private let value = Mutex(false)
        var isSet: Bool { value.withLock { $0 } }
        func set() { value.withLock { $0 = true } }
    }

    func admitAttempt(_ order: EPGOrder) throws -> Bool {
        guard try base.admitAttempt(order) else { return false }
        let context = ModelContext(container)
        switch EPGRefreshCoordinator.addressAvailability(of: entryID, in: context, addresses: addresses) {
        case .local: return true
        case .missing:
            deniedForAddress.set()
            return false
        case .unreadable:
            // Ein Lesefehler ist ein Fehler, keine Absage (E-7); geschrieben wurde noch nichts.
            throw EPGRefreshError.unreadable
        }
    }

    func admitMarker(_ order: EPGOrder) throws -> Bool { try base.admitMarker(order) }
    func admitFailureWord(_ order: EPGOrder) throws -> Bool { try base.admitFailureWord(order) }
}

/// Ein Wunsch, der auf das Ende eines laufenden Laufs **anderer Adressfassung** wartet (A-3): Er wird nach dessen Ende
/// neu eingetragen und trifft dann einen frischen Lauf, der die neue Adresse liest.
struct EPGFollowUp {
    let wish: UUID
    let request: EPGRunRequest
    let continuation: CheckedContinuation<EPGRunResult?, Never>
}

/// Was ein Wunsch an den Koordinator trägt: Ziel, Startart, Planungszeit sowie Reset-Sperre und -Epoche, beide **am Einstieg
/// erfasst** — nie später aus der Task gelesen, die den Wunsch gerade weiterreicht.
struct EPGRunRequest {
    let target: EPGRefreshTarget
    let mode: EPGRefreshMode
    let now: Date
    let quiesce: ActivityQuiesce
    let epoch: UInt64
    /// Die Hintergrund-Epoche **der Art** beim Auslösen (A-2): bei einem getragenen Wunsch der Träger-Zähler
    /// (`admissionEpoch(carried: true)`), sonst der Hintergrund-Zähler.
    let background: UInt64
    /// Trägt ein Systemauftrag diesen Wunsch? Wahr nur über den Parameter von `syncNow` und `syncAllNow`; die Automatik
    /// hat ihn nie (G-13).
    var isCarried = false
}

extension EPGRefreshCoordinator {
    // MARK: - Wunsch eintragen und zurückziehen

    /// Trägt einen Wunsch für `target` ein und wartet auf das Ergebnis: Läuft oder wartet schon ein Lauf für dasselbe
    /// Ziel, schließt sich der Wunsch ihm an (K-14, beide Reihenfolgen), sofern der Lauf es nach seinem tatsächlichen Zustand
    /// zulässt; sonst entsteht ein Lauf in der Warteschlange oder ein Folgeauftrag.
    /// `nil`: abgebrochen oder der Wunsch zurückgezogen, ohne dass ein Ergebnis vorlag.
    func runTarget(_ request: EPGRunRequest) async -> EPGRunResult? {
        let wish = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<EPGRunResult?, Never>) in
                admit(wish: wish, request: request, continuation: continuation)
            }
        } onCancel: {
            Task { await self.withdraw(wish: wish) }
        }
    }

    // MARK: - Zulassung, Eigenzustand, Anschluss

    /// **Die Zulassung eines neuen Wunschs** — die einzige Stelle, an der der Abbruch der **wünschenden** Task gelesen wird
    /// (Plan §24.17 K). Ein schon abgebrochener Wunsch wird gar nicht erst eingetragen; sein Rückzug läuft auf demselben
    /// Aktor und kommt nach diesem Block.
    func admit(wish: UUID, request: EPGRunRequest, continuation: CheckedContinuation<EPGRunResult?, Never>) {
        guard !Task.isCancelled, mayProceed(request) else {
            continuation.resume(returning: nil)
            return
        }
        attach(wish: wish, request: request, continuation: continuation)
    }

    /// **Der Eigenzustand eines Wunschs**, für die Erstzulassung wie für die Übernahme eines vorgemerkten Folgeauftrags:
    /// Der Koordinator ist nicht ersetzt (K2), die Reset-Sperre **des Wunschs** ist frei und ihre Epoche unverändert (auch ein
    /// schon wieder freigegebener Reset zählt), und die Hintergrund-Epoche ist die vom Auslösen (A-2). Liest
    /// weder die Task noch einen Lauf: Wer einen Wunsch weiterreicht, trägt dessen Zustand, nicht den eigenen.
    func mayProceed(_ request: EPGRunRequest) -> Bool {
        !isRetired && request.quiesce.mayStart() && request.quiesce.epoch == request.epoch
            && request.background == admissionEpoch(carried: request.isCarried)
    }

    /// **Der Anschluss:** an einen vorhandenen Lauf nach `placement`, sonst ein neuer Lauf. Liest keinen Umgebungszustand
    /// außer der geltenden Fassung des Ziels.
    func attach(wish: UUID, request: EPGRunRequest, continuation: CheckedContinuation<EPGRunResult?, Never>) {
        let target = request.target
        if let known = jobs[target] {
            let placement = wishPlacement(for: known, request: request)
            wishTargets[wish] = target
            switch placement {
            case .followUp:
                followUps[target, default: []].append(EPGFollowUp(wish: wish, request: request, continuation: continuation))
                return
            case .joinPending:
                known.pending[wish] = request
                known.interests[wish] = continuation
            case .join:
                known.interests[wish] = continuation
                if !request.mode.isAutomatic { known.isManual = true }
                if request.isCarried { markCarried(known) }
            }
            pump()
            return
        }
        // Die erste Reservierung prüft gegen „ersetzt“ unter derselben Sperre wie die Registry (AK-1).
        guard reserveJobSlot() else {
            continuation.resume(returning: nil)
            return
        }
        let job = EPGCoordinatorJob(request: request, epoch: backgroundEpoch)
        jobs[target] = job
        queue.append(job)
        apply(.begin(target, runID: job.runID))
        if job.isCarried { noteCarried(job) }
        job.interests[wish] = continuation
        wishTargets[wish] = target
        pump()
    }

    /// Wohin ein Wunsch bei `job` gehört: erst die Verträglichkeit (Reset-Sperre und -Epoche, AK-4), dann die Tabelle.
    private func wishPlacement(for job: EPGCoordinatorJob, request: EPGRunRequest) -> EPGWishPlacement {
        guard job.isCompatible(with: request) else { return .followUp }
        return Self.placement(
            stage: job.stage, admitted: job.admittedOrder.order, current: currentVersion(of: request.target),
            notes: localNoteCount(for: request.target)
        )
    }

    /// **Meldung vor dem lokalen Schreiben** (§25 T4): zählt je Ziel hoch. Sie gilt für jeden Lauf, dessen Anmeldung **vor** ihr lag
    /// (`notesAtAdmission` kleiner als der Zähler) — den hat sie mit der alten Adresse angetroffen. Ein Lauf, der sich danach
    /// anmeldet, liest die neue Adresse (das Tor ist bis zum Ende des Schreibens belegt) und bleibt anschließbar; ein noch nicht
    /// angemeldeter Lauf wird nie markiert. Ein danach abgewiesenes Schreiben kostet höchstens einen überflüssigen Folgeabruf.
    func noteLocalAddressChange(_ target: EPGRefreshTarget) {
        localNotes.withLock { $0[target, default: 0] += 1 }
    }

    /// Der Auftrag des Laufs ist veröffentlicht (unter dem Tor gesetzt, hier auf dem Aktor gehört): Die vorläufigen Wünsche
    /// werden gegen die tatsächlich angemeldete Fassung entschieden.
    func admissionPublished(target: EPGRefreshTarget, runID: UUID) {
        guard let job = jobs[target], job.runID == runID else { return }
        resolvePending(job, ended: false)
    }

    /// Entscheidet die vorläufigen Wünsche eines Laufs. Mit Anmeldung: je Wunsch nach `placement` gegen die jetzt geltende
    /// Fassung — beitreten oder als Folgeauftrag weiter. Ohne Anmeldung (nur am Ende des Laufs, `ended`): Ein Lauf, den
    /// niemand abbrach, hat nichts für sie getan; sie warten als Folgeaufträge auf einen frischen Lauf. Auf einem
    /// widerrufenen Lauf bleiben sie Wünsche und enden mit ihm (nil), wie jeder andere. Maßgeblich ist immer die
    /// **tatsächliche** Stufe des Laufs, nie eine angenommene; ein gezieltes „Abbrechen“ hat die vorläufigen Wünsche schon vorher
    /// beendet (`endPendingWishes`).
    private func resolvePending(_ job: EPGCoordinatorJob, ended: Bool) {
        guard !job.pending.isEmpty else { return }
        let admitted = job.admittedOrder.order
        guard admitted != nil || (ended && job.stage != .revoked) else {
            if ended { job.pending = [:] }
            return
        }
        let current = admitted == nil ? EPGCurrentVersion.unreadable : currentVersion(of: job.target)
        for (wish, request) in job.pending {
            let placement = admitted == nil
                ? EPGWishPlacement.followUp
                : Self.placement(stage: job.stage, admitted: admitted, current: current, notes: localNoteCount(for: job.target))
            switch placement {
            case .join, .joinPending:
                if !request.mode.isAutomatic { job.isManual = true }
                if request.isCarried { markCarried(job) }
            case .followUp:
                guard let continuation = job.interests.removeValue(forKey: wish) else { continue }
                followUps[job.target, default: []].append(EPGFollowUp(wish: wish, request: request, continuation: continuation))
            }
        }
        job.pending = [:]
    }

    /// **Beendet die vorläufigen Wünsche eines Laufs mit `nil`** — für das gezielte „Abbrechen“ eines Ziels und für alles Abbrechen
    /// (Hintergrund, Reset). Der Widerruf eines einzelnen Laufs durch den Abgleich ruft das **nicht**: Er erhält die Wünsche, die
    /// sich der neuen Fassung zuordnen. Vor dem Widerruf aufgerufen, damit weder der Veröffentlichungsrückruf noch `finish` die
    /// Wünsche in die Übergabe schiebt.
    func endPendingWishes(of job: EPGCoordinatorJob) {
        let wishes = Array(job.pending.keys)
        job.pending = [:]
        for wish in wishes {
            guard let continuation = job.interests.removeValue(forKey: wish) else { continue }
            wishTargets[wish] = nil
            continuation.resume(returning: nil)
        }
    }

    /// **Beendet die vorläufigen Wünsche eines Laufs, aber nicht die getragenen** (AO9-2, Klasse K): Ein vorläufiger getragener
    /// Wunsch an einem nicht getragenen Lauf (`.joinPending`) geht als Folgeauftrag weiter, solange er noch zugelassen ist; die
    /// Übergabe gründet daraus den Nachfolger. Vor dem Widerruf des Laufs aufzurufen.
    func keepCarriedPendingWishes(of job: EPGCoordinatorJob) {
        for (wish, request) in job.pending where request.isCarried && mayProceed(request) {
            guard let continuation = job.interests.removeValue(forKey: wish) else { continue }
            job.pending[wish] = nil
            followUps[job.target, default: []].append(EPGFollowUp(wish: wish, request: request, continuation: continuation))
        }
    }

    /// Der Lauf wird getragen — nie wieder zurück. Meldet ihn dem Träger für die Anzeige.
    func markCarried(_ job: EPGCoordinatorJob) {
        guard !job.isCarried else { return }
        job.isCarried = true
        noteCarried(job)
    }

    func noteCarried(_ job: EPGCoordinatorJob) {
        dependencies.carrier?.runDidChange(EPGCarriedRunEvent(runID: job.runID, count: 0, isFinished: false))
    }

    /// Zieht **einen** Wunsch zurück (ein Fenster verschwindet). Bleibt kein Wunsch übrig: Ein wartender Lauf läuft nie;
    /// ein laufender endet nur, wenn kein Handstart beteiligt ist.
    func withdraw(wish: UUID) {
        // Ein Folgeauftrag (A-3) hat noch keinen Lauf: Sein Rückzug entfernt nur ihn.
        if let target = wishTargets[wish], let index = followUps[target]?.firstIndex(where: { $0.wish == wish }) {
            let followUp = followUps[target]?.remove(at: index)
            if followUps[target]?.isEmpty == true { followUps[target] = nil }
            wishTargets[wish] = nil
            followUp?.continuation.resume(returning: nil)
            return
        }
        guard let target = wishTargets[wish], let job = jobs[target],
              let continuation = job.interests.removeValue(forKey: wish) else { return }
        job.pending[wish] = nil
        wishTargets[wish] = nil
        continuation.resume(returning: nil)
        guard job.interests.isEmpty else { return }
        if job.stage == .waiting {
            dropWaiting(job)
        } else if !job.isManual {
            revoke(job)
        }
    }

    /// Alle Folgeaufträge eines Ziels (oder aller) entfallen ohne Ergebnis: „Abbrechen“, Hintergrund, Reset.
    func dropFollowUps(for target: EPGRefreshTarget? = nil) {
        let targets = target.map { [$0] } ?? Array(followUps.keys)
        for key in targets {
            for followUp in followUps.removeValue(forKey: key) ?? [] {
                wishTargets[followUp.wish] = nil
                followUp.continuation.resume(returning: nil)
            }
        }
    }

    /// „Abbrechen“ eines Laufs: wartend → läuft nie; laufend → Abbruch der Task.
    func cancel(_ job: EPGCoordinatorJob) {
        if job.stage == .waiting {
            dropWaiting(job)
        } else {
            revoke(job)
        }
    }

    /// **Die einzige Stelle, die einen gestarteten Lauf widerruft** (AK-2): Stufe, dann Abbruch der Task. Wiederholbar; ein
    /// widerrufener, noch laufender Lauf bleibt im Koordinator bis zu seinem Ende und wird nie als wartend entfernt. Ein
    /// noch wartender Lauf wird nicht widerrufen, sondern entfernt (`cancel`).
    func revoke(_ job: EPGCoordinatorJob) {
        guard job.stage != .waiting else { return }
        job.markRevoked()
        job.task?.cancel()
    }

    /// Ein wartender Lauf entfällt: nie gestartet, kein Wort, der Statuseintrag verschwindet. Folgeaufträge, die auf ihn
    /// warteten (andere Reset-Sperre oder -Epoche), gehen an einen Nachfolger über.
    private func dropWaiting(_ job: EPGCoordinatorJob) {
        queue.removeAll { $0 === job }
        apply(.cancel(job.target, runID: job.runID))
        deliver(job, result: nil)
        handOver(from: job)
        pump()
    }

    private func deliver(_ job: EPGCoordinatorJob, result: EPGRunResult?) {
        let pending = job.interests
        job.interests = [:]
        for (wish, continuation) in pending {
            wishTargets[wish] = nil
            continuation.resume(returning: result)
        }
    }

    /// Beobachtung für Tests und Diagnose: wie viele Wünsche das Ziel gerade tragen und wer läuft oder wartet.
    func wishCount(for target: EPGRefreshTarget) -> Int { jobs[target]?.interests.count ?? 0 }
    func followUpCount(for target: EPGRefreshTarget) -> Int { followUps[target]?.count ?? 0 }
    func queueSnapshot() -> (running: EPGRefreshTarget?, queued: [EPGRefreshTarget]) {
        (running?.target, queue.map(\.target))
    }

    // MARK: - Der eine Platz

    /// Startet den nächsten wartenden Lauf, wenn der Platz frei ist. Der Platz ist **eine** Stelle (`running`): Jede
    /// Übergabe — Ende, Abbruch, Entfernen eines Wartenden — geht über `finish` oder `dropWaiting`.
    private func pump() {
        guard running == nil, !queue.isEmpty else { return }
        let job = queue.removeFirst()
        running = job
        job.markRunning()
        let runID = job.runID
        job.task = Task(priority: .utility) { await self.execute(runID: runID) }
    }

    private func execute(runID: UUID) async {
        guard let job = running, job.runID == runID else { return }
        var result: EPGRunResult?
        // Erst prüfen, dann den Status schreiben: Ein Lauf, der nie beginnt, zeigt auch kein „läuft“.
        if job.isStillAllowed, !Task.isCancelled {
            apply(.start(job.target, runID: runID))
            do {
                result = try await ActivityQuiesce.$current.withValue(job.quiesce) { try await runChecked(job) }
            } catch is CancellationError {
                result = nil
            } catch is ActivityQuiesced {
                result = nil
            } catch ImportError.sourceRemoved {
                // Der Besitzer ist weg: ein überholter Auftrag (E-7), kein Fehler.
                result = .superseded
            } catch {
                // Unerwartet (die Wege fangen ihre Fehler selbst): als Fehler ohne Wort sichtbar machen, nie still.
                result = .failed(nil)
            }
            // Ein Reset, der währenddessen begann — auch ein schon wieder freigegebener —, verwirft das Ergebnis:
            // Er löscht ohnehin alles (K-21).
            if !job.isStillAllowed { result = nil }
        }
        finish(job, result: result)
    }

    /// Der Abruf eines Laufs; ein Automatik-Lauf wird unmittelbar davor neu geprüft (K-27): Die Lage kann sich seit der
    /// Planung geändert haben.
    private func runChecked(_ job: EPGCoordinatorJob) async throws -> EPGRunResult {
        guard !job.isManual else { return try await perform(job) }
        switch recheck(job) {
        case .none: return .failed(nil)
        case .some(false): return .superseded
        case .some(true): return try await perform(job)
        }
    }

    /// Das Ende eines Laufs: Status, Wünsche beliefern, Folgeaufträge übergeben, Platz freigeben, nächsten starten. Ein Abbruch
    /// (`nil`) entfernt den Eintrag und setzt nie einen Fehler (K-16). Alles bis zur Freigabe des Platzes ist **ein Schritt auf
    /// dem Aktor**, ohne Wartepunkt: Es gibt kein Fenster, in dem das Ziel ohne Lauf dasteht oder ein Zwischenlauf entsteht.
    private func finish(_ job: EPGCoordinatorJob, result: EPGRunResult?) {
        var result = result
        if result != nil, !targetExists(job.target) {
            // Das Ziel ist gelöscht: Welches Ergebnis der Lauf auch hatte, es endet überholt und ohne Statuseintrag.
            result = .superseded
            apply(.removeTarget(job.target))
        } else if let result {
            apply(.finish(job.target, runID: job.runID, result))
        } else {
            apply(.cancel(job.target, runID: job.runID))
        }
        emit(Self.logLine(target: job.target, result: result))
        resolvePending(job, ended: true)
        if job.isCarried, case .updated(let count, _)? = result {
            dependencies.carrier?.runDidChange(EPGCarriedRunEvent(runID: job.runID, count: count, isFinished: true))
        } else if job.isCarried, result != nil {
            dependencies.carrier?.runDidChange(EPGCarriedRunEvent(runID: job.runID, count: 0, isFinished: true))
        }
        deliver(job, result: result)
        handOver(from: job)
        if running === job { running = nil }
        // Lücke 3 (Plan §23.2): „Ersatz sichtbar“ ändert keine Änderungszeile; der Abgleich muss nach jedem gelungenen
        // Umschwenk selbst angefordert werden, damit R2 greift.
        if case .updated = result, job.isStillAllowed { requestReconcileAfterSwap(quiesce: job.quiesce) }
        pump()
    }

    /// **Die Übergabe** (A-3, AK-2): Die Folgeaufträge des Ziels werden **einmal** entnommen. Abgewiesene (eigener Zustand,
    /// `mayProceed`) enden genau einmal mit `nil`; aus den übrigen entsteht lokal ein wartender Nachfolger, der den Eintrag
    /// `jobs[target]` **direkt ersetzt** — das Ziel steht nie ohne Eintrag da. Ein Folgeauftrag mit anderer Reset-Sperre oder
    /// -Epoche passt nicht in denselben Nachfolger und wartet auf dessen Ende. Der Start läuft weiter nur über `queue` und
    /// `pump`: ein Download-Limit.
    private func handOver(from job: EPGCoordinatorJob) {
        let target = job.target
        guard jobs[target] === job else { return }
        var successor: EPGCoordinatorJob?
        var deferred: [EPGFollowUp] = []
        for followUp in followUps.removeValue(forKey: target) ?? [] {
            guard mayProceed(followUp.request) else {
                wishTargets[followUp.wish] = nil
                followUp.continuation.resume(returning: nil)
                continue
            }
            // Der erste Folgeauftrag gründet den Nachfolger — auch wenn ein Reset zwischen `mayProceed` und hier begann: Der
            // Nachfolger endet dann ohne Ergebnis (`execute`), und der Wunsch wird beantwortet statt zu stranden. Nur
            // weitere Folgeaufträge mit anderer Sperre oder Epoche warten auf das Ende des Nachfolgers.
            guard let heir = successor else {
                let created = EPGCoordinatorJob(request: followUp.request, epoch: backgroundEpoch)
                created.interests[followUp.wish] = followUp.continuation
                successor = created
                continue
            }
            guard heir.isCompatible(with: followUp.request) else {
                deferred.append(followUp)
                continue
            }
            heir.interests[followUp.wish] = followUp.continuation
            if !followUp.request.mode.isAutomatic { heir.isManual = true }
            if followUp.request.isCarried { markCarried(heir) }
        }
        if let successor {
            jobs[target] = successor
            queue.append(successor)
            apply(.begin(target, runID: successor.runID))
            if successor.isCarried { noteCarried(successor) }
        } else {
            jobs[target] = nil
        }
        if !deferred.isEmpty { followUps[target] = deferred }
    }

    // MARK: - Der Abruf

    private func perform(_ job: EPGCoordinatorJob) async throws -> EPGRunResult {
        let automatic = !job.isManual
        switch job.target {
        case .provider(let playlist):
            let admitted = job.admittedOrder
            let refresh = dependencies.refreshProvider
            let observer: @Sendable (EPGOrder) -> Void = { admitted.set($0) }
            let outcome = try await EPGOrderObservation.$current.withValue(observer) {
                try await refresh(playlist, !automatic)
            }
            switch outcome {
            case .refreshed(let count): return .updated(count: count, truncated: false)
            case .failed: return .failed(nil)
            case .unavailable: return .unavailable
            case .nothingToWrite: return .nothingToWrite
            case .superseded: return .superseded
            }
        case .external(let entryID):
            return try await performExternal(entryID: entryID, job: job, automatic: automatic)
        }
    }

    private func performExternal(entryID: UUID, job: EPGCoordinatorJob, automatic: Bool) async throws -> EPGRunResult {
        let cache = dependencies.cache
        let denied = EPGAutomaticAdmission.DeniedFlag()
        let orderGuard: any EPGOrderGuard = automatic
            ? EPGAutomaticAdmission(
                base: cache.orderCheck, entryID: entryID, container: container,
                addresses: cache.orderLookup.addresses, deniedForAddress: denied
            )
            : cache.orderCheck
        let download = dependencies.download
        var refresher = EPGSourceRefresher(
            cache: cache, loadAddress: dependencies.loadAddress,
            download: { url, limit in try await download(url, limit, !automatic) },
            orderGuard: orderGuard, clock: dependencies.clock
        )
        let target = job.target
        let runID = job.runID
        let admitted = job.admittedOrder
        refresher.onAdmitted = { [weak self] order in
            // Unter dem Tor, vor jeder späteren Meldung: Der Zählerstand gehört zu genau dieser Anmeldung.
            admitted.set(order, notes: self?.localNoteCount(for: target) ?? 0)
            // Die Veröffentlichung geschah unter dem Tor; die vorläufigen Wünsche entscheidet der Aktor (AK-3).
            Task { await self?.admissionPublished(target: target, runID: runID) }
        }
        let outcome = try await refresher.refreshEPGSource(entryID: entryID) { [weak self] count in
            Task { await self?.reportProgress(target, runID: runID, count: count) }
        }
        switch outcome {
        case .updated(let count, let truncated): return .updated(count: count, truncated: truncated)
        case .failed(let word): return .failed(word)
        case .superseded: return denied.isSet ? .unavailable : .superseded
        }
    }

    /// Die Neuprüfung eines Automatik-Laufs unmittelbar vor seinem Start (K-27): `true` = weiter, `false` = nicht mehr
    /// geplant (überholt), `nil` = Lage nicht lesbar (ein Fehler, E-7).
    func recheck(_ job: EPGCoordinatorJob) -> Bool? {
        let active: UUID? = if case .provider(let playlist) = job.target { playlist } else { nil }
        guard let facts = try? readFacts(activePlaylist: active, tolerant: false) else { return nil }
        // Der Adress-Lesefehler des geprüften Ziels ist ein Fehler; nur die erste Planung überspringt still (K-10).
        if case .external(let entryID) = job.target,
           facts.externals.first(where: { $0.entryID == entryID })?.address == .unreadable { return nil }
        return EPGRefreshPlanner.plan(facts, mode: .automatic(network: job.network), now: job.now).contains(job.target)
    }
}

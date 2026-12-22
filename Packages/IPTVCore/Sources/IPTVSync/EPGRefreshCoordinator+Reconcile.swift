import Foundation
import SwiftData
import IPTVModels

/// **Der Abgleich im Koordinator** (B-905 PR 5c, Plan §23.5): ein Durchlauf zur Zeit, die Aufgabe gehört dem Aktor,
/// Anforderungen während eines Laufs fallen zu genau einem weiteren zusammen (A4).
extension EPGRefreshCoordinator {
    // MARK: - Anforderung

    /// **Fordert einen Abgleich an.** Läuft keiner, startet er; läuft einer, folgt genau ein weiterer, gleich wie
    /// viele Anforderungen dazwischen eintreffen. Kehrt sofort zurück: Der Durchlauf gehört dem Koordinator und
    /// überlebt den Abbruch der aufrufenden Task (das `.task(id:)` der Wurzelansicht wird bei jeder Änderung neu
    /// gestartet). Bei geschlossenem Freigabeschalter geschieht nichts (A1).
    ///
    /// `order` (B-985): die Auftragsnummer des Auslösers, beim Start des Auslösers synchron gezogen. Ein Auftrag mit kleinerer
    /// Nummer als ein schon angenommener kam über den Aktorwechsel zu spät und schreibt seine ältere Playlist-Liste nicht zurück.
    /// Ohne Nummer (Tests, andere Aufrufer) wie bisher.
    public func requestReconcile(playlists: [SourceSnapshot], order: UInt64? = nil) {
        if let order {
            guard order > reconcileOrder else { return }
            reconcileOrder = order
        }
        reconcilePlaylists = playlists
        scheduleReconcile(quiesce: ActivityQuiesce.current)
    }

    /// Nach einem gelungenen Umschwenk (Lücke 3): mit den zuletzt bekannten Playlists, sonst mit einer frischen Lesung.
    func requestReconcileAfterSwap(quiesce: ActivityQuiesce) {
        if reconcilePlaylists == nil { reconcilePlaylists = freshPlaylists() }
        scheduleReconcile(quiesce: quiesce)
    }

    private func scheduleReconcile(quiesce: ActivityQuiesce) {
        guard dependencies.cache.sourcesGateIsOpen, quiesce.mayStart() else { return }
        if reconcileTask != nil {
            if !isRetired { reconcileRerun = true }
            return
        }
        // Zulassung und Eintrag als aktiv in einem Schritt (`reserveReconcile`): Ein Containerwechsel sieht den Abgleich
        // entweder gar nicht (dann ist der Koordinator schon ersetzt und lehnt ab) oder als aktiv.
        guard reserveReconcile() else { return }
        dependencies.afterReconcileReservation?()
        startReconcile(quiesce: quiesce)
    }

    /// Startet die Aufgabe; die Reservierung gilt bereits (`reserveReconcile`) und bleibt bis zum Ende des Laufs.
    private func startReconcile(quiesce: ActivityQuiesce) {
        reconcileRerun = false
        reconcileQuiesce = quiesce
        let playlists = reconcilePlaylists ?? []
        reconcileTask = Task(priority: .utility) { [self] in
            await ActivityQuiesce.$current.withValue(quiesce) { await self.performReconcile(playlists: playlists) }
            self.reconcileDidEnd()
        }
    }

    /// Das Ende eines Durchlaufs: Wurde während des Laufs erneut angefordert, folgt genau ein weiterer — mit der
    /// Reservierung unverändert gehalten, damit die Registry den Koordinator in der Lücke nie für leer hält. Ein
    /// ersetzter Koordinator startet keinen weiteren und gibt die Reservierung frei.
    private func reconcileDidEnd() {
        reconcileTask = nil
        if reconcileRerun, !isRetired, dependencies.cache.sourcesGateIsOpen, let quiesce = reconcileQuiesce, quiesce.mayStart() {
            startReconcile(quiesce: quiesce)
        } else {
            reconcileRerun = false
            releaseReconcileReservation()
        }
    }

    private func performReconcile(playlists: [SourceSnapshot]) async {
        reconcileRunCount += 1
        reconcileRunning += 1
        reconcileMaxOverlap = max(reconcileMaxOverlap, reconcileRunning)
        defer { reconcileRunning -= 1 }
        // Besitz und Reset-Epoche dieses Durchlaufs, auch für die Schreibblöcke, die erst nach einem Warten auf ein Tor
        // laufen (Widerruf): dort erneut geprüft, nicht nur vor dem Schritt.
        let quiesce = ActivityQuiesce.current
        let epoch = quiesce.epoch
        let allowed: @Sendable () -> Bool = { quiesce.mayStart() && quiesce.epoch == epoch && !self.isRetired }
        // Der Nachzug meldet jede lokale Adressänderung vor dem Schreiben an den Anschluss (§25 T4).
        let catchUp = dependencies.catchUp
        let note: @Sendable (UUID) async -> Void = { await self.noteLocalAddressChange(.external(entryID: $0)) }
        var reconciler = EPGReconciler(
            cache: dependencies.cache, container: container,
            catchUp: { playlists in
                try await EPGLocalChangeObservation.$current.withValue(note) { try await catchUp(playlists) }
            }
        )
        reconciler.beforeStep = dependencies.beforeReconcileStep
        if let postEvent = dependencies.postReadOrderEvent { reconciler.postEvent = postEvent }
        let result = await reconciler.run(
            playlists: playlists, cancelUnwanted: { await self.cancelUnwantedRun(allowed: allowed) }, previousState: lastReadState,
            ownerIsCurrent: { !self.isRetired }
        )
        // Die Vergleichsbasis nur aus einem Durchlauf, der Schritt 6 erreicht hat (ein Abbruch setzt keinen Zustand).
        if let state = result.readState { lastReadState = state }
    }

    /// Beobachtung für Tests: Wurde die Aufgabe des Abgleichs abgebrochen?
    var reconcileCancelled: Bool { reconcileTask?.isCancelled ?? false }

    /// Läuft gerade kein Durchlauf und ist keiner vorgemerkt? (Tests warten mit Frist darauf.)
    var isReconcileIdle: Bool { reconcileTask == nil }

    // MARK: - Schritt 5: Abbruch eines nicht mehr gewollten Laufs (E-2 (b))

    /// **Schritt 5:** Ein laufender Lauf, dessen Ziel der Plan nicht mehr will oder dessen Adressfassung sich geändert
    /// hat, wird abgebrochen; bei einem externen Lauf ersetzt der Abgleich dessen Auftragskennung, **nur wenn sie
    /// noch diesem Lauf gehört** (`revokeObservedRun`). Ein Lesefehler heißt „gewollt“: Ein Fehler bricht nichts ab.
    func cancelUnwantedRun(allowed: @escaping @Sendable () -> Bool = { true }) async {
        guard let job = running, job.stage == .running else { return }
        guard let wanted = isStillWanted(job), !wanted else { return }
        await revokeObservedRun(job, allowed: allowed)
    }

    /// Bricht den Lauf ab und entwertet seinen Auftrag. **A8:** Das ist der einzige Ort, an dem der Abgleich eine
    /// Auftragskennung schreibt — nur aus dem Abbruchschritt, nur für den widerrufenen Lauf.
    /// - Parameter cancelling: `false` nur in Tests: Sie bilden damit den Fall nach, dass der Abbruch zu spät
    ///   kommt (zwischen Abbruchprüfung und Toreintritt des Laufs) — dann trägt allein die ersetzte Kennung.
    func revokeObservedRun(
        _ job: EPGCoordinatorJob, cancelling: Bool = true, allowed: @escaping @Sendable () -> Bool = { true }
    ) async {
        if cancelling { cancel(job) }
        await dependencies.beforeRevocation?()
        // Vor der Anmeldung genügt das Verwerfen des Startwunschs: Es gibt noch keine Kennung.
        let storeID: UUID
        switch job.target {
        case .external(let entryID): storeID = entryID
        case .provider(let playlist): storeID = playlist
        }
        guard let order = job.admittedOrder.order else { return }
        do {
            try await dependencies.cache.revokeProgrammeOrder(storeID: storeID, ifAttemptIs: order.attemptID, whileAllowed: allowed)
        } catch {
            logQuietFailure(error, "epg-reconcile-revoke")
        }
    }

    /// Beobachtung für Tests: Der Auftrag des laufenden Laufs, sobald er angemeldet ist.
    func runningAdmittedOrder() -> EPGAdmittedOrderBox.Order? { running?.admittedOrder.order }

    /// Beobachtung für Tests: Die Stufe des Laufs eines Ziels (`nil`: kein Lauf).
    func jobStage(for target: EPGRefreshTarget) -> EPGJobStage? { jobs[target]?.stage }

    /// Test-Zugang zu `revokeObservedRun` für den laufenden Lauf.
    func revokeRunningRun(cancelling: Bool = true) async {
        if let job = running { await revokeObservedRun(job, cancelling: cancelling) }
    }

    /// `true`: weiter; `false`: nicht mehr gewollt; `nil`: nicht lesbar. „Gewollt“ heißt nicht „fällig“ — die Versuchszeit
    /// des laufenden Laufs steht längst —, sondern: Das Ziel gibt es noch als wirksames Ziel (und beim Anbieter
    /// erlaubt die Tabelle den Import), und die Adressfassung ist die des Auftrags.
    private func isStillWanted(_ job: EPGCoordinatorJob) -> Bool? {
        switch job.target {
        case .external(let entryID):
            guard let facts = try? readFacts(activePlaylist: nil, tolerant: false) else { return nil }
            guard facts.externals.contains(where: { $0.entryID == entryID }) else { return false }
            guard let order = job.admittedOrder.order else { return true }
            let context = ModelContext(container)
            guard let current = try? EPGOrder.currentAddressVersion(
                of: entryID, in: context, lookup: dependencies.cache.orderLookup
            ) else { return nil }
            return current == order.addressVersionID
        case .provider(let playlist):
            guard let facts = try? readFacts(activePlaylist: playlist, tolerant: false) else { return nil }
            guard let provider = facts.provider else { return false }
            return provider.importWrite != .nothing
        }
    }

    /// Die Playlists dieses Geräts aus einem frischen Kontext (für den Abgleich nach einem Umschwenk).
    private func freshPlaylists() -> [SourceSnapshot] {
        guard let sources = try? ModelContext(container).fetch(FetchDescriptor<Source>()) else { return [] }
        return sources.map { SourceSnapshot(copying: $0) }
    }
}

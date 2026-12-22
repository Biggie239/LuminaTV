import Foundation
import IPTVModels
import IPTVSync
import IPTVDownloads

extension DownloadService {
    /// Der Einstieg für die System-Vollzugsmeldung.
    ///
    /// Der Handler wird **nicht** hier quittiert, sondern erst über den Marker im Ereignisstrom —
    /// also nachdem alles Aufgelaufene verarbeitet und gespeichert ist.
    ///
    /// **B-897:** Ohne Oberflächen-Gate, aber hinter dem Reset-Tor des Ladehelfers. Zwei
    /// Quittungswege: regulär über den Schlussmarker im Ereignisstrom, oder sofort, wenn der
    /// Erstaufbau verweigert wird oder scheitert (`abandonInitialStart`). Begründung an der
    /// aufrufenden Stelle (`AppOrientationDelegate.handleEventsForBackgroundURLSession`).
    func handleBackgroundEvents(identifier: String, handler: @escaping @Sendable () -> Void) -> Bool {
        let pool: DownloadSessionPool
        switch identifier {
        case URLSessionDownloadTransport.SessionIdentifiers.wifiOnly:
            pool = .wifiOnly
        case URLSessionDownloadTransport.SessionIdentifiers.allowsCellular:
            pool = .allowsCellular
        default:
            // Fremde Kennung: nicht unsere Sitzung, der Aufrufer quittiert selbst.
            return false
        }
        let transport = state.withLock { state -> URLSessionDownloadTransport? in
            if let transport = state.transport { return transport }
            state.pendingCompletions[pool] = handler
            return nil
        }
        transport?.storeBackgroundCompletion(pool: pool, handler: handler)
        ensureStarted()
        refreshPresenceAfterBackgroundWake()
        return true
    }

    /// Der Zugang der UI (PR 5). Bis dahin gibt es keinen Aufrufer — die Infrastruktur läuft
    /// „schlafend": Startabgleich und Kehraus über einer leeren Registry sind No-ops.
    var coordinator: DownloadCoordinator? {
        state.withLock { $0.coordinator }
    }

    // MARK: - Wiedergabe-Lease (PR 4)

    /// **Die einzige Art, an eine lokale Datei-URL zu kommen.**
    ///
    /// Keine View baut je einen Pfad: Sie kennt nur die Kennung der Zeile, und der Coordinator
    /// entscheidet, ob die Datei wirklich da und die Zeile wirklich fertig ist. Solange der Lease
    /// gehalten wird, lehnt er ein Löschen ab — eine Datei unter dem laufenden Player wegzuziehen
    /// wäre für die Wiedergabe von einem defekten Film nicht zu unterscheiden.
    ///
    /// **„Ich bin noch nicht bereit" ist keine Antwort auf „gibt es die Datei?"**
    ///
    /// Auf einem Kaltstart kann ein Titel geöffnet werden, bevor der Aufbau durch ist. Hier
    /// sofort `.unavailable` zu melden hieße, der Nutzerin „nicht mehr verfügbar" für eine Datei
    /// zu zeigen, die vollständig auf dem Gerät liegt — und der Player hätte bei einem
    /// Downloads-Einstieg keine Quelle, auf die er ausweichen könnte.
    ///
    /// Deshalb wird der Aufbau angestoßen und abgewartet. Erst wenn er endgültig scheitert, ist
    /// `.unavailable` die Wahrheit.
    func acquirePlaybackLease(id: UUID) async -> DownloadLeaseOutcome {
        guard let coordinator = await coordinatorWhenReady() else { return .unavailable }
        return await coordinator.acquirePlaybackLease(id: id)
    }

    func releasePlaybackLease(id: UUID) async {
        // Freigeben kann nur, wer erworben hat — dann steht der Coordinator längst.
        await coordinator?.releasePlaybackLease(id: id)
    }

    // MARK: - Wiedergabe-Sperre der Quelle (B-859 PR 2)

    /// Eigene Downloads dieser Quelle pausieren, solange der Player sie über das Netz spielt.
    /// Wie der Lease wartet der Erwerb auf den Aufbau: Eine Sperre, die vor dem Coordinator
    /// verpufft, ließe den Download neben dem Film anlaufen.
    func beginPlaybackHold(sourceID: UUID, permit: PlaybackStartPermit) async -> Bool {
        // Ohne Coordinator gibt es keinen Download, der neben dem Film laufen könnte.
        guard let coordinator = await coordinatorWhenReady() else { return true }
        return await coordinator.beginPlaybackHold(sourceID: sourceID, permit: permit)
    }

    func playbackStartAssessment(sourceID: UUID) async -> PlaybackStartAssessment {
        guard let coordinator = await coordinatorWhenReady() else { return .unrestricted }
        return await coordinator.playbackStartAssessment(sourceID: sourceID)
    }

    func endPlaybackHold(sourceID: UUID) async {
        await coordinator?.endPlaybackHold(sourceID: sourceID)
    }

    /// Das Konto der Quelle bei Verbindungsgrenze 1 — aus dem Cache des Koordinators, den der
    /// Wiedergabestart eben aufgefrischt hat (B-860 PR 2c). **Kein zweiter Resolver:** Ein eigener
    /// hätte ein eigenes Anfragebudget und fragte den Anbieter zusätzlich. `nil` ohne Koordinator oder
    /// ohne Grenze 1; dann meldet die Wiedergabe nichts.
    func playbackAccount(forSource sourceID: UUID) async -> String? {
        guard let coordinator = await coordinatorWhenReady() else { return nil }
        return await coordinator.connectionLimit(forSource: sourceID).singleAccount
    }

    // MARK: - Nutzer-Absichten (PR 5)

    /// Reihen einen Download ein — oder befördern einen bestehenden auf Mobilfunk-Freigabe.
    ///
    /// Die Beförderung ist Absicht der Registry: Ein erneutes Einreihen mit `allowsCellular: true`
    /// hebt das Flag an einer vorhandenen Zeile, nimmt es aber nie zurück. Eine einmal erteilte
    /// Erlaubnis verschwindet damit nicht durch einen zweiten Tap ohne sie.
    @discardableResult
    func enqueue(_ request: DownloadRequest, lockBox: ContentLockSnapshotBox) async -> DownloadSnapshot? {
        guard let coordinator = await coordinatorWhenReady() else { return nil }
        // B-860: Vor jedem Einreihen die fremde Präsenz frisch lesen — ohne zu warten.
        refreshPresenceBeforeStart()
        noteDownloadStartForLocalNetwork(sourceID: request.sourceID)
        return (try? await coordinator.requestDownload(request, lockBox: lockBox)) ?? nil
    }

    func cancelDownload(id: UUID) async -> DownloadActionOutcome {
        guard let coordinator = await coordinatorWhenReady() else { return .notApplicable }
        return await coordinator.cancel(id: id)
    }

    func retryDownload(
        id: UUID, allowsCellular: Bool = false, traceID: UUID? = nil, lockBox: ContentLockSnapshotBox
    ) async -> DownloadActionOutcome {
        guard let coordinator = await coordinatorWhenReady() else { return .notApplicable }
        return await coordinator.retry(
            id: id, allowsCellular: allowsCellular, traceID: traceID, lockBox: lockBox
        )
    }

    func beginRetryTrace(for snapshot: DownloadSnapshot) async -> UUID {
        await retryDiagnostics.begin(
            rowID: snapshot.id,
            status: snapshot.status,
            failureReason: snapshot.failureReason
        )
    }

    func recordRetryTrace(id: UUID, kind: DownloadRetryTraceEventKind) async {
        await retryDiagnostics.record(traceID: id, kind: kind)
    }

    func removeDownload(id: UUID) async -> DownloadActionOutcome {
        guard let coordinator = await coordinatorWhenReady() else { return .notApplicable }
        let outcome = await coordinator.remove(id: id)
        // B-677 Teil B: Das Vorschaubild geht mit — aber NUR, wenn das Entfernen wirklich
        // angenommen wurde. Eine abgelehnte Löschung (laufende Wiedergabe) lässt die Zeile
        // bestehen, und eine Zeile ohne ihr Bild wäre schlechter als vorher. Was hier misslingt,
        // holt der Kehraus.
        if outcome == .done {
            await artworkStore.remove(rowID: id)
        }
        return outcome
    }

    func removeIdleDownload(id: UUID) async -> DownloadActionOutcome {
        guard let coordinator = await coordinatorWhenReady() else { return .notApplicable }
        let outcome = await coordinator.removeIfIdle(id: id)
        if outcome == .done { await artworkStore.remove(rowID: id) }
        return outcome
    }

    /// Hebt die Mobilfunk-Freigabe wartender und aktiver Zeilen an — die Regel liegt im Paket.
    func allowCellularForWaitingDownloads() async {
        await coordinatorWhenReady()?.allowCellularForWaitingDownloads()
    }

    /// Die zuletzt gemeldete Netzlage; `nil` heißt **unbekannt**, nicht „offline".
    func currentNetworkClass() async -> DownloadNetworkClass? {
        await coordinator?.currentNetworkClass
    }

    /// Dieselbe fortlaufende Netzlage, die den Scheduler steuert. Die UI eröffnet keinen zweiten
    /// `NWPathMonitor`; beim Verschwinden beendet ihre `.task` den Stream und damit das Abo.
    func networkClassUpdates() async -> AsyncStream<DownloadNetworkClass> {
        guard let coordinator = await coordinatorWhenReady() else {
            return AsyncStream { $0.finish() }
        }
        return await coordinator.networkClassUpdates()
    }

    /// B-860: Welches andere Gerät belegt welche Quelle — für die Downloads-Liste. Wie
    /// `networkClassUpdates` ein Abo am einzigen Strom des Koordinators; die `.task` der Liste
    /// beendet es.
    func remoteBlockUpdates() async -> AsyncStream<[UUID: String]> {
        guard let coordinator = await coordinatorWhenReady() else {
            return AsyncStream { $0.finish() }
        }
        return await coordinator.remoteBlockUpdates()
    }

    /// Wartet auf die **erste** Pfadmeldung — höchstens die genannte Frist.
    ///
    /// Der Kaltstart-Fall: Die Nutzerin tippt „Herunterladen", bevor `NWPathMonitor` sich das
    /// erste Mal gemeldet hat. Ohne diese Frist entschiede der Dialog auf „unbekannt" und fragte
    /// im Mobilfunk nicht nach — die Rechnung käme später. Mit einer **unbegrenzten** Wartezeit
    /// hinge stattdessen der Tap; deshalb eine kurze Obergrenze und danach die ehrliche
    /// Unwissenheit.
    func awaitInitialNetworkClass(graceMilliseconds: Int) async -> DownloadNetworkClass? {
        if let known = await currentNetworkClass() { return known }
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(graceMilliseconds))
        while ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
            if let known = await currentNetworkClass() { return known }
        }
        return nil
    }

    /// Der fertige Coordinator, sobald es ihn gibt; `nil`, wenn der Aufbau scheitert.
    private func coordinatorWhenReady() async -> DownloadCoordinator? {
        return await withCheckedContinuation { continuation in
            let existing = state.withLock { state -> DownloadCoordinator? in
                if let coordinator = state.coordinator, state.pipeline != nil { return coordinator }
                state.readyWaiters.append(continuation)
                startPipelineIfNeeded(state: &state)
                return nil
            }
            // Außerhalb der Sperre fortsetzen: Ein `resume` unter dem Schloss lüde zu einem
            // Wiedereintritt genau dorthin ein.
            if let existing { continuation.resume(returning: existing) }
        }
    }
}

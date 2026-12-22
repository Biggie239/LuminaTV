import Foundation
import IPTVModels
import IPTVSync

/// Die Absichten der Nutzerin. Alle vier enden in einem Scheduler-Durchlauf, weil jede von ihnen
/// den einen Transfer-Platz freigegeben oder einen neuen Wartenden erzeugt haben kann.
extension DownloadCoordinator {

    /// Legt den Auftrag unter der Jugendschutz-Sperrordnung an oder gibt den bestehenden zurück (B-933).
    ///
    /// Ein fertiger oder laufender Download wird dabei nie überschrieben; eine ausdrückliche
    /// zweite Mobilfunk-Bestätigung befördert einen wartenden Auftrag. Lehnt die Jugendschutz-Sperre,
    /// ein Sperrwechsel oder ein laufender Katalogimport ab, liefert die Methode `nil`.
    @discardableResult
    public func requestDownload(
        _ request: DownloadRequest,
        lockBox: ContentLockSnapshotBox
    ) async throws -> DownloadSnapshot? {
        try ResetGate.allowOrThrow()
        guard let snapshot = try await registry.enqueueGuarded(request, lockBox: lockBox) else {
            return nil
        }
        await schedulePass()
        return snapshot
    }

    /// Bricht ausschließlich einen noch aktiven oder wartenden Auftrag ab.
    ///
    /// Fertige Dateien werden nur über `remove` gelöscht. Das ist nicht bloß eine saubere
    /// Trennung der Absichten: Ein sichtbarer Abbrechen-Knopf kann beim Tap noch aktuell sein,
    /// während die Zeile vor der Actor-Verarbeitung bereits fertig wird. Diesen veralteten Tap
    /// als Löschen umzudeuten würde die Bestätigung für fertige Downloads umgehen.
    public func cancel(id: UUID) async -> DownloadActionOutcome {
        guard await withdrawAttempt(id: id) else { return .notApplicable }
        await schedulePass()
        return .done
    }

    /// Hebt die Mobilfunk-Freigabe aller wartenden oder noch aktiven Zeilen an.
    ///
    /// Für den Einstellungs-Schalter „Mobilfunk dauerhaft erlauben" (Nutzerentscheid
    /// 2026-08-05): Wer ihn umlegt, während ein Download auf WLAN wartet, erwartet, dass es
    /// losgeht — nicht, dass er jede Zeile einzeln erneut antippen muss.
    ///
    /// Eine aktive WLAN-Sitzung braucht das Zeilen-Flag ebenfalls: Wechselt der Pfad anschließend
    /// auf Mobilfunk oder steht dort bereits still, kann die Preemption sie nur mit dieser
    /// Freigabe auf der Mobilfunk-Sitzung neu starten. `preempting` zählt mit, damit eine gerade
    /// laufende Verdrängung danach nicht wieder als WLAN-only in der Queue landet.
    ///
    /// Abschluss-, Fehler-, Nutzerabbruch- und Löschzustände werden nicht wiederbelebt. Die
    /// Freigabe wird außerdem nur **angehoben**: `enqueue` nimmt sie nie zurück, ein späteres
    /// Ausschalten des Schalters entzieht also keinem Auftrag nachträglich die Erlaubnis.
    public func allowCellularForWaitingDownloads() async {
        // Still: kein neuer Auftrag, kein bestehender Ausgang, den die UI lesen müsste.
        guard ActivityQuiesce.current.mayStart() else { return }
        guard let rows = try? await registry.all() else { return }
        for row in rows where !row.allowsCellular {
            switch row.status {
            case .queued, .preparing, .downloading, .preempting, .suspended:
                break
            case .interrupted, .cancelling, .removing, .finishing,
                 .completed, .failed, .cancelled:
                continue
            }
            try? await registry.enableCellularIfPresent(id: row.id)
        }
        await schedulePass()
    }

    /// Wiederanlauf samt optionaler Mobilfunk-Beförderung als ein atomarer Auftrag unter der
    /// Jugendschutz-Sperrordnung (B-933).
    public func retry(
        id: UUID,
        allowsCellular: Bool = false,
        traceID: UUID? = nil,
        lockBox: ContentLockSnapshotBox
    ) async -> DownloadActionOutcome {
        if let traceID {
            await retryDiagnostics?.activate(traceID: traceID, rowID: id)
        }
        // Still: `.notApplicable` ist der bestehende „geht nicht"-Ausgang.
        guard ActivityQuiesce.current.mayStart() else { return .notApplicable }
        guard let result = try? await registry.retryGuarded(
            id: id, allowsCellular: allowsCellular, lockBox: lockBox
        ) else { return .notApplicable }
        if result.accepted {
            invalidateFailureMarkerIfUserIntent(.userRequestedRetry, on: id)
        }
        await retryDiagnostics?.recordApplied(.userRequestedRetry, result: result, rowID: id)
        await settleAndDropStallFromEndedEpoch(result, to: id)
        guard result.accepted else { return .notApplicable }
        await schedulePass()
        return .done
    }

    /// Entfernt die Zeile samt ihrer Dateien.
    ///
    /// Die Registry entscheidet in einem atomaren Aufruf, ob eine laufende Zeile zuerst abgebrochen
    /// werden muss oder eine ruhende Zeile direkt entfernt werden kann.
    public func remove(id: UUID) async -> DownloadActionOutcome {
        // Die Datei läuft gerade im Player. Sie unter ihm wegzulöschen wäre kein Fehlerfall, den
        // die Wiedergabe sauber melden könnte — sie sähe eine abreißende Datei.
        guard !hasPlaybackLease(id: id), !hasPendingPlaybackLease(id: id) else {
            return .rejectedPlaybackActive
        }
        // **Höchstens ein Löschaufruf je Zeile ist unterwegs** (B-642). Zwei Aufrufe zur selben Zeile schlossen einander bisher nicht aus, und der
        // geteilte Merker gehörte dadurch niemandem: Wessen `defer` auch immer zuerst lief, es
        // räumte ihn weg, während der andere Aufruf noch in seinem `await` stand. Danach stand die
        // Zeile für den Rest der Löschung ungeschützt da — eine Wiedergabe-Freigabe wurde erteilt,
        // und der noch laufende Aufruf löschte die Datei unter dem Player weg.
        //
        // Ein Eigentümer-Vermerk allein reichte nicht, weil beide Reihenfolgen vorkommen. Der
        // Zutritt selbst muss die Frage entscheiden: Wer den Merker vorfindet, läuft gar nicht
        // erst mit. Die Antwort bleibt dieselbe wie zuvor — die Registry hätte den zweiten Aufruf
        // ohnehin abgewiesen —, sie kommt jetzt nur vor dem `await` statt danach.
        guard removingIDs.insert(id).inserted else { return .notApplicable }
        // Vor dem ersten Wartepunkt: Der Löschweg geht nicht durch `apply`, der Hook an der
        // Schreibtür sieht diese Absicht deshalb nicht. Unbedingt, nicht erst bei Erfolg —
        // dieselbe konservative Richtung wie an der Schreibtür.
        invalidateFailureMarker(for: id)
        defer {
            if !pendingRemovals.contains(id) {
                removingIDs.remove(id)
            }
        }
        guard let request = try? await removalRequest(id) else {
            return .notApplicable
        }
        switch request {
        case let .removalIntentStored(result):
            return await finishRemovalIntent(result, id: id)
        case let .rowRemoved(result):
            await settle(result)
            await schedulePass()
            return .done
        case .rejected:
            return .notApplicable
        }
    }

    private func finishRemovalIntent(
        _ result: DownloadApplyResult, id: UUID
    ) async -> DownloadActionOutcome {
        // Anders als ein Abbruch ist das Entfernen nach seiner Bestätigung dauerhaft. Der
        // Prozessmerker steht VOR dem ersten Abbruch-Await; eine sofortige Terminalmeldung darf
        // den Vollzug deshalb bereits anstoßen.
        pendingRemovals.insert(id)
        await settleAndDropStallFromEndedEpoch(result, to: id)
        guard let attemptID = result.snapshot?.currentAttemptID else {
            // Eine fertige Zeile kann nur noch die Terminalbarriere ihres Ersatzes tragen.
            if await finishPendingRemoval(id: id) { await schedulePass() }
            return .done
        }
        // Handoff in beide Richtungen: War die Terminalmeldung schneller als der Prozessmerker,
        // steht die Zeile jetzt bereits ohne Versuch da. War sie langsamer, findet sie unten den
        // Merker. Damit kann kein Zeitpunkt zwischen beiden Zuständigkeiten liegen.
        if await finishPendingRemoval(id: id) {
            await schedulePass()
            return .done
        }
        // Eine laufende Pipeline vollzieht selbst, sobald sie ihren Versuch verlässt. Nur wenn
        // niemand mehr melden wird, gibt der bewiesene Fehlbestand diese Kennung hier frei.
        guard let fromStatus = result.fromStatus else { return .done }
        switch DownloadTransition.settlementAuthority(for: fromStatus) {
        case .terminalConsumed, .none:
            guard let ended = await applyTerminalAndSettle(
                .reconciledTaskMissing(attemptID: attemptID), to: id
            ), ended.accepted else { return .done }
            if await finishPendingRemoval(id: id) { await schedulePass() }
        case .liveTask, .pipeline:
            break
        }
        return .done
    }

    /// Zieht den laufenden Versuch zurück — **gespeichert, bevor der Auftrag abgebrochen wird.**
    ///
    /// Die Kennung stammt aus demselben `apply`-Aufruf und nicht aus einem zweiten Lesen: Läge
    /// dazwischen ein weiterer Aktor-Wechsel, könnte die Zeile inzwischen einen anderen Versuch
    /// tragen, und der Abbruch träfe den falschen Auftrag.
    private func withdrawAttempt(id: UUID) async -> Bool {
        guard let result = await applyAndSettle(.userRequestedCancel, to: id),
              result.accepted else { return false }
        return true
    }
}

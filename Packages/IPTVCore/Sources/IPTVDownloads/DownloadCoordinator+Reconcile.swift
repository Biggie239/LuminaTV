import Foundation
import IPTVModels
import IPTVSync

/// Der Startabgleich: Registry, Platte und Systemaufträge zur Deckung bringen.
///
/// Er läuft **vor** dem ersten konsumierten Ereignis. Damit kann kein Marker eine Quittung
/// auslösen, bevor der Abgleich durch ist.
///
/// **Was er nicht kann:** Er arbeitet mit einer Momentaufnahme und sieht deshalb nicht, ob zu
/// einem verschwundenen Auftrag noch eine Abschlussmeldung unterwegs ist. Er darf daraus kein
/// Scheitern folgern — er überführt solche Zeilen nach `interrupted` und überlässt das Urteil der
/// nachgereichten Meldung. Die Ordnung an der Systemgrenze (Meldungen vor der Bestandsaufnahme)
/// ist die zweite Hälfte davon und liegt im Adapter, nicht hier.
extension DownloadCoordinator {

    private enum RetainedReconcileResult {
        case continueCurrent(DownloadSnapshot)
        case rowResolved
        case failed
    }

    private struct RetainedAttemptProbe {
        let attemptID: UUID
        let stagedFileExists: Bool
    }

    /// `true` nur, wenn Registry, Auftragsliste und Ablage vollständig abgeglichen wurden.
    /// Ohne dieses Ergebnis darf der Scheduler keinen zweiten Systemauftrag starten.
    func reconcile() async -> Bool {
        let alive = await transport.aliveAttemptIDs()
        guard let rows = try? await registry.all() else {
            logDownloadReconcileAborted(at: .rowRead)
            return false
        }
        for row in rows {
            guard await reconcileRow(row, alive: alive) else {
                logDownloadReconcileAborted(at: .row)
                return false
            }
        }
        // **Frisch gelesen, nicht fortgeschrieben:** Die Übergänge oben haben Versuchskennungen
        // gezogen und Pfade gesetzt. Zombie-Erkennung und Kehraus arbeiten deshalb auf dem
        // Ergebnis, nie auf dem Ausgangsstand.
        guard let settled = try? await registry.all() else {
            logDownloadReconcileAborted(at: .settledRead)
            return false
        }
        await cancelZombies(alive: alive, rows: settled)
        sweep(settled)
        let adoption = adoptActiveAttempt(alive: alive, rows: settled)
        // B-859: Ein übernommener Auftrag braucht die Grenze seines Kontos, damit die Wache nach
        // einem Neustart wieder schärft.
        if let adoption,
           let sourceID = settled.first(where: { $0.currentAttemptID == adoption.attemptID })?.sourceID {
            attemptSources[adoption.attemptID] = sourceID
            await connectionLimit(forSource: sourceID)
        }
        // B-860: Erst jetzt kennt der Koordinator Quelle und Grenze des übernommenen Transfers —
        // und hat `adoptActiveAttempt` einen früheren Versuch verworfen, endet die Meldung hier.
        publishOwnTransferClaim()
        // B-860: Eine Fremdbelegung, die vor der Adoption eintraf, fand keinen aktiven Versuch zum
        // Anhalten. Jetzt steht er — über denselben Pfad wie jede Zurückstellung nachholen.
        if let adoption,
           let sourceID = attemptSources[adoption.attemptID],
           let account = limitBySource[sourceID]?.singleAccount,
           blockReason(forSource: sourceID, ownStart: ownTransferClaim?.startedAt) != nil {
            _ = await pauseTransfers(of: account)
        }
        // Alle Zahlen liegen bereits vor — die Zeile kostet keinen zusätzlichen Durchlauf und
        // keinen zweiten Lesevorgang.
        logDownloadReconcile(
            rows: settled.count,
            aliveWifiOnly: alive[.wifiOnly]?.count ?? 0,
            aliveAllowsCellular: alive[.allowsCellular]?.count ?? 0,
            adoption: adoption,
            networkClass: networkClass
        )
        return true
    }

    private func reconcileRow(
        _ row: DownloadSnapshot,
        alive: [DownloadSessionPool: Set<UUID>]
    ) async -> Bool {
        let prepared: DownloadSnapshot
        switch await reconcileCurrentCandidateBeforeFallbacks(row, alive: alive) {
        case .failed:
            return false
        case .rowResolved:
            return true
        case let .continueCurrent(updated):
            prepared = updated
        }

        let current: DownloadSnapshot
        switch await reconcileRetainedAttempts(prepared, alive: alive) {
        case .failed:
            return false
        case .rowResolved:
            return true
        case let .continueCurrent(updated):
            current = updated
        }

        if current.status == .removing {
            return await reconcileRemoval(current, alive: alive)
        }
        return await reconcile(current, alive: alive)
    }

    /// Wurde vor dem Absturz bereits ein Kandidat gewählt, wird genau der zuerst validiert.
    /// Seine Fallbacks bleiben bis zu `.stored` geschützt; sie vorher nach UUID-Reihenfolge
    /// vorzuziehen würde die gespeicherte Entscheidung wieder umdrehen.
    private func reconcileCurrentCandidateBeforeFallbacks(
        _ row: DownloadSnapshot,
        alive: [DownloadSessionPool: Set<UUID>]
    ) async -> RetainedReconcileResult {
        guard row.status == .finishing else { return .continueCurrent(row) }
        guard await reconcile(row, alive: alive) else { return .failed }
        do {
            guard let refreshed = try await registry.download(id: row.id) else {
                return .rowResolved
            }
            // Auch ein erfolgreicher Kandidat kann noch eine Terminalbarriere für seinen
            // verdrängten Ersatz tragen. Sie muss im selben Abgleich gegen die Auftragsliste.
            return .continueCurrent(refreshed)
        } catch {
            return .failed
        }
    }

    /// Hält alte Abschlussmeldungen auch über mehrere Kaltstarts adressierbar.
    ///
    /// Eine vorhandene Datei gewinnt sofort. Ein wieder aufgetauchter Altauftrag wird beendet,
    /// sein Alias bleibt aber bis zur terminalen Meldung stehen — der Abbruch kann noch von einer
    /// vollständigen Datei überholt werden. Fehlen beide Beweise, wird nichts behauptet.
    private func reconcileRetainedAttempts(
        _ row: DownloadSnapshot,
        alive: [DownloadSessionPool: Set<UUID>]
    ) async -> RetainedReconcileResult {
        var current = row
        var inspected: Set<UUID> = []
        while let probe = nextRetainedAttempt(in: current, excluding: inspected) {
            let attemptID = probe.attemptID
            inspected.insert(attemptID)
            if probe.stagedFileExists {
                // **Abgewiesen ist nicht gescheitert**: Nur ein `nil` belegt einen
                // erschöpften Schreibpfad. Eine Abweisung ist eine Aussage der Tabelle — etwa die
                // bewusste Zurückstellung, solange der aktuelle Kandidat noch nicht gewonnen hat.
                // Beides gleich zu behandeln hieße, den gesamten Abgleich an einer regulären
                // Antwort abzubrechen; der Scheduler würde danach nie bereit.
                guard let result = await applyAndSettle(
                    .fileStaged(attemptID: attemptID, containerExtension: nil), to: current.id
                ) else { return .failed }
                guard result.accepted, let updated = result.snapshot else {
                    // Der Alias steht bereits in `inspected` und bleibt geschützt.
                    continue
                }
                if updated.status == .finishing, updated.currentAttemptID == attemptID {
                    guard await finishStorage(result) else { return .failed }
                    do {
                        guard let refreshed = try await registry.download(id: current.id) else {
                            return .rowResolved
                        }
                        // Der Kandidat ist entschieden. Alle übrigen Aliase werden noch in
                        // diesem Startlauf gegen Datei und Systemauftrag geprüft.
                        current = refreshed
                        inspected.formIntersection(current.retainedAttemptIDs)
                    } catch {
                        return .failed
                    }
                    continue
                }
                current = updated
                inspected.formIntersection(current.retainedAttemptIDs)
                continue
            }
            if isAlive(attemptID, in: alive) {
                // Markierte Ersatzversuche werden schon beim Kandidatenfehler atomar aktuell.
                // Was hier noch Alias ist, ist wirklich überholt und wird beendet.
                await transport.cancel(attemptID: attemptID)
                continue
            }
            guard let updated = await reconcileMissingRetainedAttempt(
                attemptID, current: current
            ) else { return .failed }
            current = updated
            inspected.formIntersection(current.retainedAttemptIDs)
        }
        return .continueCurrent(current)
    }

    private func reconcileMissingRetainedAttempt(
        _ attemptID: UUID,
        current: DownloadSnapshot
    ) async -> DownloadSnapshot? {
        do {
            guard let match = try await registry.attemptMatch(attemptID: attemptID),
                  match.awaitsTerminalEvent else { return current }
            // Der Auftrag fehlt und der Download selbst ist bereits entschieden. Anders als ein
            // gewöhnlicher Alias wartet diese Barriere auf keinen Dateibeweis mehr.
            guard let result = await applyAndSettle(
                .reconciledTaskMissing(attemptID: attemptID), to: current.id
            ) else { return nil }
            // Auch hier gilt: nur der erschöpfte Schreibpfad bricht ab. Eine Abweisung lässt die
            // Barriere stehen — sie fällt dann beim nächsten Beweis oder beim nächsten Kaltstart.
            guard result.accepted, let updated = result.snapshot else { return current }
            return updated
        } catch {
            return nil
        }
    }

    /// Fertige Dateien gehen lebenden Altaufträgen vor: Erst werden alle vorhandenen Kandidaten
    /// validiert, bevor gewöhnliche lebende Aliase abgebrochen werden. Innerhalb beider Gruppen
    /// bleibt die Ordnung deterministisch.
    private func nextRetainedAttempt(
        in row: DownloadSnapshot,
        excluding inspected: Set<UUID>
    ) -> RetainedAttemptProbe? {
        let remaining = row.retainedAttemptIDs.subtracting(inspected)
        let probes = remaining.map { attemptID in
            RetainedAttemptProbe(
                attemptID: attemptID,
                stagedFileExists: fileStore.stagedFileExists(attemptID: attemptID)
            )
        }
        let staged = probes.filter(\.stagedFileExists)
        return (staged.isEmpty ? probes : staged).min {
            $0.attemptID.uuidString < $1.attemptID.uuidString
        }
    }

    private func reconcileRemoval(
        _ row: DownloadSnapshot, alive: [DownloadSessionPool: Set<UUID>]
    ) async -> Bool {
        // Die Löschabsicht ist selbst die dauerhafte Prozessmarke. Nach einem Kaltstart wird der
        // flüchtige Merker daraus wieder aufgebaut, bevor irgendein gepuffertes Terminalereignis
        // verarbeitet werden darf.
        pendingRemovals.insert(row.id)
        removingIDs.insert(row.id)
        var current = row
        if let attemptID = current.currentAttemptID {
            if isAlive(attemptID, in: alive) {
                await transport.cancel(attemptID: attemptID)
                return true
            }
            guard let result = await applyAndSettle(
                .reconciledTaskMissing(attemptID: attemptID), to: current.id
            ), result.accepted, let updated = result.snapshot else { return false }
            current = updated
            if current.currentAttemptID != attemptID {
                return await reconcileRemoval(current, alive: alive)
            }
        }
        // Jeder noch gehaltene Ersatz kann trotz angefordertem Abbruch physisch leben. Seine
        // Terminalbarriere bleibt Eigentümer, bis Abgleich oder Ereignis sein Ende beweisen.
        guard current.retainedAttemptIDs.isEmpty else { return true }
        guard let result = try? await registry.remove(id: current.id),
              result.accepted else { return false }
        await settle(result)
        pendingRemovals.remove(current.id)
        removingIDs.remove(current.id)
        return true
    }

    /// Der Ausgang des Park-Nachholens im Abgleich.
    private enum UnsavedParkOutcome {
        /// Der Abgleich dieser Zeile ist erledigt (`true`) oder gescheitert (`false`).
        case finished(Bool)
        /// Kein Merker oder er passt nicht mehr: weiter mit dem Plan der Basis, auf diesem **aktuellen** Stand.
        case continueWith(DownloadSnapshot)
    }

    /// **Löst den Park-Merker ein** (B-907 PR 3b): `preparing`, gemerkte Kennung, kein lebender
    /// Auftrag, keine fertige Datei — dann führt `parkedForOwnPlayback` die Zeile mit der alten Kennung nach
    /// `suspended(.ownPlayback)`; der Block bleibt. Angenommen: erledigt. Nicht gespeichert: Der Merker
    /// bleibt, der Abgleich scheitert wie bei jedem Schreibfehler, nichts wird verworfen. Abgewiesen (die
    /// Zeile ist weitergezogen) oder passt der Stand nicht mehr: Der Merker endet, und der Basisplan läuft
    /// auf dem **frisch gelesenen** Stand, nie auf dem alten `preparing`-Snapshot.
    private func reconcileUnsavedPark(
        _ row: DownloadSnapshot, alive: [DownloadSessionPool: Set<UUID>]
    ) async -> UnsavedParkOutcome {
        guard let attemptID = row.currentAttemptID, unsavedParks.contains(attemptID) else {
            return .continueWith(row)
        }
        let isParkable = row.status == .preparing && !isAlive(attemptID, in: alive)
            && !fileStore.stagedFileExists(attemptID: attemptID)
        guard isParkable else {
            unsavedParks.remove(attemptID)
            return .continueWith(row)
        }
        guard let result = await applyAndSettle(.parkedForOwnPlayback(attemptID: attemptID), to: row.id) else {
            return .finished(false)
        }
        unsavedParks.remove(attemptID)
        if result.accepted { return .finished(true) }
        guard let fresh = try? await registry.download(id: row.id) else { return .finished(false) }
        return .continueWith(fresh)
    }

    private func reconcile(_ queried: DownloadSnapshot, alive: [DownloadSessionPool: Set<UUID>]) async -> Bool {
        let row: DownloadSnapshot
        switch await reconcileUnsavedPark(queried, alive: alive) {
        case let .finished(done): return done
        case let .continueWith(current): row = current
        }
        let step = DownloadReconcilePlan.step(for: row, probe: probe(for: row, alive: alive))
        var current = row
        var applied: DownloadApplyResult?
        if let event = step.event {
            guard let result = await applyAndSettle(event, to: row.id),
                  result.accepted, let updated = result.snapshot else { return false }
            current = updated
            applied = result
        }
        if step.cancelsTask, let attemptID = current.currentAttemptID {
            await transport.cancel(attemptID: attemptID)
        }
        guard step.runsFinishPipeline else { return true }
        if let applied { return await finishStorage(applied) }
        return await finishStorage(current)
    }

    /// Die Sonden: ausschließlich Ablage und Auftragsliste. Pfad und Versuch kommen **nur** aus
    /// dem Snapshot — der Abgleich rät nie einen Namen.
    private func probe(
        for row: DownloadSnapshot, alive: [DownloadSessionPool: Set<UUID>]
    ) -> DownloadReconcileProbe {
        DownloadReconcileProbe(
            stagedFileExists: row.currentAttemptID
                .map { fileStore.stagedFileExists(attemptID: $0) } ?? false,
            taskIsAlive: row.currentAttemptID.map { isAlive($0, in: alive) } ?? false,
            storedByteCount: row.relativeFilePath
                .map { fileStore.storedByteCount(relativeFilePath: $0) } ?? 0
        )
    }

    /// Jeder lebende Auftrag, den **keine** Zeile mehr trägt, wird abgebrochen — und **keine
    /// Zeile dabei geschrieben.**
    ///
    /// Ein Registry-Schreibvorgang wäre hier grundfalsch: Diese Aufträge gehören per Definition
    /// zu keiner Zeile, also gibt es nichts, dessen Zustand sich dadurch änderte. Er könnte nur
    /// eine fremde Zeile treffen.
    private func cancelZombies(
        alive: [DownloadSessionPool: Set<UUID>], rows: [DownloadSnapshot]
    ) async {
        let owned = Set(rows.compactMap(\.currentAttemptID))
            .union(rows.flatMap(\.retainedAttemptIDs))
        for attemptID in Set(alive.values.joined()).subtracting(owned) {
            await transport.cancel(attemptID: attemptID)
        }
    }

    /// Der Kehraus als **Vereinigung**, nicht als Rechnung.
    ///
    /// Beide Schonlisten kommen unverändert aus den Snapshot-Feldern; was einer Zeile zusteht,
    /// entscheiden die Artefakt-Regel ihres Zustands und ihre dauerhaft gehaltenen Altversuche.
    /// Und er läuft ausschließlich mit Zeilen aus einem **erfolgreichen** Lesen: Eine leere
    /// Schonliste aus einem Lesefehler würde jeden fertigen Film löschen. Dass die Liste nur aus
    /// dem Rückgabewert desselben `try` entstehen kann, ist der strukturelle Schutz davor.
    ///
    /// Eine parallel eintreffende frische Zwischenablage-Datei ist unkritisch: Ihr Versuch steht
    /// als `currentAttemptID` an ihrer Zeile und damit in der Schonliste. Das trägt **nur**,
    /// solange kein Übergang die Kennung vorher freigibt — genau daran hing der zweite Löschweg:
    /// Ein `downloading`, das der Abgleich für gescheitert erklärte, verlor seine Kennung
    /// und damit den Schutz für eine Datei, die eine Zeile später eintraf. `interrupted` behält
    /// sie, also greift die Schonliste auch in diesem Rennen.
    ///
    /// Seit B-641 gilt derselbe Schutz auch für `preparing` und `preempting`: Sie kehren zwar nach
    /// `queued` zurück, behalten dort aber ihre Kennung. Beim automatischen Ersatz wandert sie in
    /// die Alias-Menge, die der Kehraus ebenfalls verschont. Damit bleibt auch eine nach dem
    /// Scheduler eintreffende Datei eindeutig zugeordnet.
    private func sweep(_ rows: [DownloadSnapshot]) {
        try? fileStore.sweep(
            keepingStagedAttempts: Set(rows.flatMap(\.keptStagedAttemptIDs)),
            storedFileNames: Set(rows.compactMap(\.keptStoredFileName))
        )
    }

    /// Übernimmt den vorgefundenen laufenden Transfer samt **seiner Sitzung** ins Gedächtnis.
    ///
    /// Ohne die Sitzung könnte die Verdrängung nach einem Relaunch nicht entscheiden: Die
    /// Freigabe an der Zeile sagt nichts darüber, auf welcher Sitzung der Auftrag tatsächlich
    /// liegt. Deshalb kommt sie aus der Auftragsliste und nicht aus dem Zeilen-Flag.
    ///
    /// Der Rückgabewert trägt genau diese beiden Seiten für die Protokollzeile — Pool aus der
    /// Auftragsliste, Freigabe aus der Zeile. Ihre Abweichung ist der Befund, den `dl-reconcile`
    /// sichtbar machen soll; ohne beide Werte wäre sie es nicht.
    private func adoptActiveAttempt(
        alive: [DownloadSessionPool: Set<UUID>], rows: [DownloadSnapshot]
    ) -> DownloadAdoption? {
        let bisherigerVersuch = activeAttempt
        activeAttempt = nil
        // **Aufräumen ja, Erzeugen nein**. Die Zählung entsteht bei
        // der ersten Fortschrittsmeldung und braucht hier keinen Anstoß mehr. Was der Abgleich
        // aber weiterhin tun muss: Abschnitte abschließen, deren Auftrag nicht mehr lebt — endet
        // ein Lauf am erschöpften Schreibpfad, verwirft der Neuaufbau des Ereignisstroms auch
        // terminale Meldungen, und der zugehörige Eintrag bekäme sonst nie seinen Abschluss.
        flushProgressCountersOfDeadAttempts(alive: alive)
        guard let row = rows.first(where: { $0.status == .downloading }),
              let attemptID = row.currentAttemptID,
              let pool = alive.first(where: { $0.value.contains(attemptID) })?.key else { return nil }
        // B-684: Ein übernommener Auftrag stammt aus einem früheren Prozesslauf. Ob die App damals
        // aktiv war, ist nach dem Kaltstart nicht mehr feststellbar — angenommen wird deshalb die
        // sichere Richtung „im Hintergrund entstanden". Der Preis ist klein und bekannt: Ein
        // Auftrag, der noch bei null Bytes steht, wird einmal neu angestossen; verloren geht dabei
        // nichts, weil es nichts zu verlieren gibt.
        // Die Epoche der Adoption, nicht die des früheren Prozesslaufs: Welche damals galt, ist
        // nach dem Kaltstart nicht mehr feststellbar. Der Preis ist klein und liegt in dieselbe
        // Richtung wie `begunWhileInactive` — ein Netzwechsel VOR dem Neustart löst kein Requeue aus.
        //
        // **Der Anfangsstand statt des aktuellen**: Ein adoptierter Auftrag
        // ist älter als alles, was dieser Koordinator je beobachtet hat. Der Pfadmonitor läuft
        // schon, während der Abgleich suspendiert — ein echter Wechsel kann also verarbeitet sein,
        // bevor es diesen Versuch hier überhaupt gibt. Den dann aktuellen Stand zu nehmen löschte
        // genau diesen belegten Wechsel.
        //
        // **Sie ist bis zur ersten Pfadmeldung nur vorläufig**. Der Abgleich
        // läuft, bevor der Koordinator irgendetwas über das Netz weiß; die erste Meldung rotiert
        // die Epoche für B-676, und ohne Gegenmaßnahme sähe dieser Auftrag danach aus, als hätte
        // unter ihm das Netz gewechselt — sein erster gewöhnlicher Transportfehler startete ihn
        // samt Fortschritt von null. Die Basislinie in `networkClassChanged` stempelt ihn deshalb
        // dort auf die dann geltende Epoche.
        // Derselbe Systemauftrag auf demselben Koordinator behält seinen Geburtsstand. Ein
        // zweiter `run()` — der Rückweg nach einem erschöpften Schreibpfad — darf ihn nicht auf
        // den Prozessanfang zurücksetzen, sonst zählt jeder frühere Wechsel als Wechsel unter
        // diesem Versuch.
        let geburt = if let bisher = bisherigerVersuch, bisher.id == attemptID {
            bisher.bornAtBoundaries
        } else {
            startupBoundaries
        }
        let runID = if let bisher = bisherigerVersuch, bisher.id == attemptID {
            bisher.runID
        } else {
            UUID()
        }
        activeAttempt = ActiveAttempt(
            id: attemptID, pool: pool, begunWhileInactive: true,
            bornAtBoundaries: geburt, runID: runID
        )
        return DownloadAdoption(
            id: row.id, attemptID: attemptID, pool: pool, allowsCellular: row.allowsCellular
        )
    }

    private func isAlive(_ attemptID: UUID, in alive: [DownloadSessionPool: Set<UUID>]) -> Bool {
        alive.contains { $0.value.contains(attemptID) }
    }
}

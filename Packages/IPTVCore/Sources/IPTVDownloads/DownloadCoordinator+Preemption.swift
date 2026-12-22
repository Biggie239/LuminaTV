import Foundation
import IPTVModels

/// Die Verdrängung: Wann ein laufender Transfer dem wartenden Platz macht.
///
/// **Der Guard steht an der Mutation, nicht am Auslöser.** Zwischen der Entscheidung und ihrer
/// unumkehrbaren Wirkung — dem Abbruch — darf keine Unterbrechung liegen; der Schreibvorgang
/// dazwischen gibt den Aktor frei, und eine in dieser Lücke eintreffende Netzmeldung kann die
/// ganze Entscheidung gegenstandslos machen. Genau daran hingen zwei Korrekturen.
extension DownloadCoordinator {

    /// Was der Verdrängungsschritt für den Durchlauf bedeutet.
    ///
    /// **`registryUnreadable` ist der Grund, warum das kein `Bool` mehr ist** (B-681): Ein gescheitertes Lesen sah vorher aus wie „keine Verdrängung
    /// nötig". Der Durchlauf ging danach zum Anlauf, fand den Platz vom laufenden WLAN-Transfer
    /// belegt, meldete „nichts zu tun" — und **schärfte keinen Wiederanlauf**. Ein
    /// mobilfunkfähiger Download hing damit hinter einem pausierten WLAN-Transfer fest, bis ein
    /// fremdes Ereignis kam. Solange unveränderte Pfadmeldungen noch Durchläufe auslösten, fiel
    /// das nicht auf.
    enum PreemptionStep {
        /// Die Absicht wurde zurückgenommen — der Durchlauf beginnt von vorn (früher `true`).
        case withdrawn
        /// Nichts zu verdrängen oder Abbruch angefordert — weiter zum Anlauf (früher `false`).
        case proceed
        /// Der Bestand war nicht lesbar. Keine Aussage über die Verdrängung, und der Durchlauf
        /// braucht einen späteren Anlauf.
        case registryUnreadable
    }

    /// Verdrängt den laufenden Auftrag, wenn seine **Sitzung** unter der aktuellen Lage nicht
    /// übertragen darf und die Verdrängung jemandem hilft.
    ///
    /// Reihenfolge wie beim Nutzerabbruch: **erst persistieren, dann abbrechen.** Wird das
    /// Ereignis abgewiesen, wird nichts abgebrochen — der Auftrag gehört dann längst nicht mehr
    /// zu dieser Zeile.
    ///
    /// Der Bestand wird **hier** gelesen statt weiter unten, damit ein gescheitertes Lesen als
    /// eigener Ausgang sichtbar wird statt als „nichts zu tun".
    func preemptIfNeeded(on networkClass: DownloadNetworkClass) async -> PreemptionStep {
        guard activeAttempt != nil else { return .proceed }
        guard let rows = try? await registry.all() else { return .registryUnreadable }
        switch await preemptionOutcome(on: networkClass, rows: rows) {
        case .withdrawn: return .withdrawn
        case .cancelRequested, .withdrawalRejected, .notRequested: return .proceed
        }
    }

    private func preemptionOutcome(
        on networkClass: DownloadNetworkClass, rows: [DownloadSnapshot]
    ) async -> DownloadPreemptionOutcome {
        guard let active = activeAttempt else { return .notRequested }
        // Der Read oben kann den Aktor freigeben. Eine inzwischen neue Netzmeldung macht diesen
        // Durchlauf überholt; nur die aktuelle Beobachtung darf eine Verdrängung anfordern.
        guard self.networkClass == networkClass else { return .notRequested }
        guard let row = rows.first(where: { $0.currentAttemptID == active.id }),
              row.status == .downloading else { return .notRequested }
        // Dieselbe Rechnung, die nach dem Schreibvorgang noch einmal gegen den dann aktuellen
        // Stand läuft — eine Regel, eine Formulierung.
        if await armSynthesizedWatchInsteadOfCancelling(
            usesSynthesizedAddress: row.cellularSynthesized, attemptID: active.id,
            pool: active.pool, on: networkClass
        ) {
            return .notRequested
        }
        guard stillHelpsSomeone(row, pool: active.pool, rows: rows, on: networkClass) else {
            return .notRequested
        }
        return await requestPreemption(row, attemptID: active.id, pool: active.pool)
    }

    /// Lebensbeweis statt sofortigem Abbruch (B-735). **Eine** Tür für Scheduler und Start-Pipeline:
    /// die synthetisierte Adresse darf ins Unbeschränkte weiterlaufen, bis die Fortschritts-Frist
    /// Stille nachgewiesen hat.
    ///
    /// `true` heißt: Die Überwachung ist scharf, es darf nicht verdrängt werden.
    func armSynthesizedWatchInsteadOfCancelling(
        usesSynthesizedAddress: Bool, attemptID: UUID, pool: DownloadSessionPool,
        on networkClass: DownloadNetworkClass
    ) async -> Bool {
        guard DownloadPolicy.shouldRestartRaw(
            usesSynthesizedAddress: usesSynthesizedAddress, on: networkClass
        ) else { return false }
        await armSynthesizedPathWatch(attemptID: attemptID, pool: pool)
        return true
    }

    /// Persistiert zuerst den angeforderten Abbruch. Die Versuchskennung bleibt erhalten, bis
    /// der Transport entweder den Abschluss oder den beendeten Abbruch meldet.
    ///
    /// **Dieser Schreibvorgang muss wiederholt werden, andere nicht** — und der Unterschied ist
    /// nicht die Wichtigkeit, sondern die Frage, ob es je einen zweiten Anlauf gibt: Ein
    /// Fortschritt wird vom nächsten Fortschritt nachgeholt, eine Nutzer-Absicht vom nächsten
    /// Tippen. Die Verdrängung ist die einzige Schreibung, die **niemand** wiederholt: Sie
    /// entsteht nur innerhalb eines Durchlaufs, und scheitert sie still, behält der nicht mehr
    /// übertragungsfähige Auftrag den einzigen Platz. Der wartende, im Mobilfunk erlaubte
    /// Download stünde dann bis zu einem fremden Anlass — Netzwechsel, Neustart — fest.
    ///
    /// **Die Notwendigkeit wird nach dem Schreiben erneut geprüft, und zwar hier statt beim
    /// Auslöser.** Der Schreibvorgang gibt den Aktor frei; eine in dieser Lücke eintreffende
    /// Netzmeldung kann die Verdrängung gegenstandslos machen. Der Abbruch ist die einzige
    /// unumkehrbare Wirkung dieser Funktion — zwischen seiner Begründung und ihm selbst darf
    /// deshalb keine Unterbrechung liegen. Ein überholter Durchlauf nimmt seine Absicht zurück,
    /// statt einen gesunden Transfer samt Teilfortschritt zu töten.
    ///
    /// Ein Hin und Her innerhalb des Fensters (erlaubt → verboten → erlaubt) ist unkritisch:
    /// Entschieden wird allein die Lage am Ende, und unter ihr ist das Ergebnis richtig.
    ///
    /// **Geprüft wird die ganze Regel, nicht nur ihre halbe Bedingung.** „Kann dieser Auftrag
    /// gerade nicht übertragen" allein rechtfertigt keinen Abbruch — es muss auch jemandem
    /// helfen. Fällt das Netz während des Schreibvorgangs ganz aus, kann niemand mehr
    /// übertragen: Der Abbruch verwürfe dann den Fortschritt eines Transfers, den ohnehin
    /// niemand beerben kann. Deshalb wird der Wartenden-Teil der Regel hier **neu gelesen**;
    /// die Unterbrechung dafür liegt vor der Entscheidung, nicht zwischen ihr und dem Abbruch.
    ///
    /// Bleibt der Schreibvorgang auch nach den Wiederholungen erfolglos, hält
    /// `markTerminalEventUnprocessed` den Scheduler an, statt ihn auf einem Zustand weiterrechnen
    /// zu lassen, der nie gespeichert wurde; der nächste Start gleicht neu ab.
    /// **Der Ausgang ist typisiert, weil er in zwei von drei Fällen NICHT „verdrängt" heißt**:
    /// Wird die Absicht abgewiesen oder wieder zurückgenommen, läuft der
    /// Auftrag weiter. Ein Aufrufer, der das Ergebnis verwirft und trotzdem eine Verdrängung
    /// meldet, protokolliert einen gestoppten Transfer, den es nicht gibt. `preemptIfNeeded`
    /// bildet den Ausgang auf seinen `PreemptionStep` ab: Nur `.withdrawn` lässt den Durchlauf neu
    /// rechnen, alles andere führt weiter zum Anlauf.
    @discardableResult
    func requestPreemption(
        _ row: DownloadSnapshot, attemptID: UUID, pool: DownloadSessionPool
    ) async -> DownloadPreemptionOutcome {
        switch await persistPreemptionIntent(row, attemptID: attemptID, pool: pool) {
        case .notRequested: return .notRequested
        case .withdrawn: return .withdrawn
        case .withdrawalRejected: return .withdrawalRejected
        case .cancelRequested:
            let runID = activeAttempt?.id == attemptID ? activeAttempt?.runID : nil
            await transport.cancel(attemptID: attemptID)
            recordCancellationSpoken(attemptID: attemptID, runID: runID)
            // **Angefordert, nicht vollzogen**: `cancel` bricht ab, was es
            // findet. Wird der Transfer fertig, bevor die Anfrage die Auftragsliste durchgeht, war sie
            // ein No-op — und meldet das per Vertrag auch nicht zurück. Ob der Abbruch griff, sagt
            // erst das terminale Ereignis.
            return .cancelRequested
        }
    }

    /// Speichert die Verdrängungsabsicht und prüft sie unmittelbar danach erneut — **ohne** den
    /// Transport anzufassen.
    ///
    /// Der Lebensbeweis (B-735) braucht genau diese Tür, bricht aber nur ab, wenn der Byte-Stand
    /// im selben Block unverändert ist. Ein unbedingtes `cancel` hier würde den Beweis überspringen.
    /// `.cancelRequested` heißt an dieser Naht: Die Absicht steht, der Aufrufer darf abbrechen.
    func persistPreemptionIntent(
        _ row: DownloadSnapshot, attemptID: UUID, pool: DownloadSessionPool
    ) async -> DownloadPreemptionOutcome {
        guard let result = await applyTerminalAndSettle(
            .preemptionRequested(attemptID: attemptID), to: row.id
        ), result.accepted else { return .notRequested }
        let rows = try? await registry.all()
        // Ab hier ohne jede Unterbrechung bis zur Entscheidung.
        guard let rows, let networkClass, stillHelpsSomeone(
            row, pool: pool, rows: rows, on: networkClass
        ) else {
            // Auch das gescheiterte Lesen endet hier: Ohne Grundlage wird nicht abgebrochen. Ein
            // verschenkter Durchlauf kostet Wartezeit, ein falscher Abbruch den Fortschritt.
            return await withdrawPreemption(row, attemptID: attemptID, pool: pool)
                ? .withdrawn : .withdrawalRejected
        }
        return .cancelRequested
    }

    /// Die vollständige Verdrängungsregel gegen den **jetzigen** Stand.
    ///
    /// Die verdrängte Zeile zählt dabei nicht als Wartende: Sie steht noch auf `preempting`, und
    /// `shouldPreempt` fragt nach jemand anderem, dem der frei werdende Platz nützt.
    ///
    /// **Ein Versuch mit synthetisierter Adresse ist die eine Ausnahme davon** (B-676, ADR 0004,
    /// B-735): Er muss weichen, auch wenn niemand wartet — denn der Wartende ist er selbst. Seine
    /// Adresse stammt aus dem NAT64-Präfix des verlassenen Netzes und zeigt ins Leere, und zwar
    /// **stumm**, sobald der Lebensbeweis Stille gezeigt hat. Ohne diese Zeile liefe er bis zur
    /// 24-Stunden-Frist weiter, ohne je ein Byte zu liefern. Der sofortige Verdacht ist durch den
    /// Watch ersetzt; diese Stelle bleibt die Tür, durch die der bewiesene Abbruch geht.
    ///
    /// Sie steht hier und nicht beim Auslöser, damit die Rückprüfung unmittelbar vor dem Abbruch
    /// dieselbe Regel liest wie die Entscheidung davor: eine Regel, eine Formulierung.
    private func stillHelpsSomeone(
        _ row: DownloadSnapshot, pool: DownloadSessionPool,
        rows: [DownloadSnapshot], on networkClass: DownloadNetworkClass
    ) -> Bool {
        if DownloadPolicy.shouldRestartRaw(
            usesSynthesizedAddress: row.cellularSynthesized, on: networkClass
        ) {
            return true
        }
        let waitingRunnableExists = rows.contains {
            $0.status == .queued && $0.sourceID != nil
                && DownloadPolicy.isRunnable(
                    allowsCellular: $0.allowsCellular, cellularStalled: $0.cellularStalled,
                    on: networkClass
                )
        }
        return DownloadPolicy.shouldPreempt(
            activePool: pool,
            activeAllowsCellular: row.allowsCellular,
            waitingRunnableExists: waitingRunnableExists,
            on: networkClass
        )
    }

    /// Nimmt eine gegenstandslos gewordene Verdrängungsabsicht zurück, ohne den Auftrag zu
    /// berühren — er lief die ganze Zeit weiter.
    ///
    /// Die beiden Gedächtniswerte müssen mit: Ohne `activeAttempt` sähe die nächste Verdrängung
    /// keinen laufenden Transfer mehr, und ein stehengebliebener Fortschrittswert würde die erste
    /// Meldung des wiederbelebten Transfers verschlucken.
    ///
    /// **Auch die Erste-Byte-Frist nimmt diesen Weg** (B-676): Sie speichert dieselbe Absicht und
    /// kann sie aus demselben Grund verlieren. Eine zweite Formulierung derselben Rücknahme wäre
    /// genau die Sorte Duplikat, die hier schon einmal auseinandergelaufen ist.
    func withdrawPreemption(
        _ row: DownloadSnapshot, attemptID: UUID, pool: DownloadSessionPool,
        consumeActivationRestart: Bool = false
    ) async -> Bool {
        await withdrawPreemptionOutcome(
            row, attemptID: attemptID, pool: pool,
            consumeActivationRestart: consumeActivationRestart
        ) == .accepted
    }

    /// Wie `withdrawPreemption`, aber mit dem **dreiwertigen** Ausgang (B-907 PR 3b): Wer nach der
    /// Rücknahme wissen muss, ob sie gespeichert wurde, kann `nicht gespeichert` und `abgelehnt`
    /// nicht in einem `false` zusammenwerfen. Dieselben Schreibvorgänge, dieselbe Nachbedingung.
    func withdrawPreemptionOutcome(
        _ row: DownloadSnapshot, attemptID: UUID, pool: DownloadSessionPool,
        consumeActivationRestart: Bool = false
    ) async -> PreemptionWithdrawal {
        guard let result = await applyTerminalAndSettle(
            .preemptionWithdrawn(attemptID: attemptID), to: row.id
        ) else { return .unsaved }
        guard result.accepted else { return .rejected }
        recordPreemptionWithdrawal(
            attemptID: attemptID, pool: pool,
            consumeActivationRestart: consumeActivationRestart
        )
        return .accepted
    }

    /// Gemeinsame Nachbedingung jeder dauerhaft angenommenen Rücknahme. Der Aktivierungsweg
    /// schreibt über eine eigene Retry-Naht, darf aber bei denselben beiden Gedächtniswerten nicht
    /// von der normalen Verdrängung abweichen.
    func recordPreemptionWithdrawal(
        attemptID: UUID, pool: DownloadSessionPool, consumeActivationRestart: Bool = false
    ) {
        // **Die Marke bleibt hier stehen, solange niemand Bytes nachgewiesen hat**:
        // Eine gewöhnliche Verdrängungs-Rücknahme hat keine gesehen
        // und darf die Nachhol-Absicht nicht verbrauchen. Der Aktivierungsweg und die
        // Erste-Byte-Frist nach `.bytesArrived` haben den Beleg — dort wird sie mitgegeben.
        reaffirmActiveAttempt(id: attemptID, pool: pool)
        if consumeActivationRestart {
            activeAttempt?.activationRestart = .notNeeded
        }
        lastPersistedProgress = nil
    }
}

/// Wie eine Rücknahme der Verdrängungsabsicht ausgegangen ist (B-907 PR 3b).
enum PreemptionWithdrawal: Equatable {
    /// Die Rücknahme ist gespeichert und verbucht.
    case accepted
    /// Das Schreiben war gültig, die Zeile ist aber schon weitergezogen — die Tür hat abgewiesen.
    case rejected
    /// Das Schreiben ist gescheitert; die Absicht steht weiter in der Zeile.
    case unsaved
}

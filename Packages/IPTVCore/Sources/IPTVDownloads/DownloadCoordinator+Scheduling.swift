import Foundation
import IPTVModels

/// Die Warteschlange als **idempotente Ableitung** aus persistiertem Zustand plus Netzlage.
///
/// Sie führt keinen eigenen Merker mit: Jeder Anlass rechnet neu, und ein verpasster Anlass wird
/// vom nächsten geheilt. Genau deshalb darf sie an vielen Stellen angestoßen werden, ohne dass
/// die Anstöße untereinander abgestimmt sein müssten.
extension DownloadCoordinator {

    /// Ein Durchlauf: Verdrängung prüfen, dann beanspruchen und starten.
    ///
    /// Angestoßen wird er am Ende jeder Ereignisbehandlung, die den Platz freigegeben haben kann,
    /// nach jeder Nutzer-Absicht, nach jeder Netzklassen-Meldung und am Ende des Startabgleichs.
    ///
    /// Die Schleife ist kein Nachbrenner, sondern die Behandlung eines Starts, der **gar nicht
    /// erst zustande kam**: Scheitert die Adressauflösung, ist der Platz sofort wieder frei, und
    /// ohne den zweiten Anlauf bliebe die übrige Warteschlange bis zum nächsten fremden Anlass
    /// liegen. Sie endet zwangsläufig, weil jeder Durchlauf genau eine Zeile dauerhaft aus
    /// `queued` herausnimmt.
    func schedulePass() async {
        // Still: der Durchlauf ist idle; der nächste Anlass sieht dieselbe Sperre.
        guard ActivityQuiesce.current.mayStart() else { return }
        // **Die beiden Gründe, aus denen ein Durchlauf gar nicht erst anläuft** (B-679 ②). Beide
        // sind gutartig und beide sahen bisher aus wie ein Stillstand: Vor dem Startabgleich darf
        // nichts beansprucht werden, und ohne Pfadmeldung wird die Netzlage nicht geraten.
        guard schedulerIsReady else {
            logDownloadQueueIdle(reason: .notReady, shape: nil, networkClass: networkClass)
            return
        }
        guard networkClass != nil else {
            logDownloadQueueIdle(reason: .netUnknown, shape: nil, networkClass: nil)
            return
        }
        // **Der Stand des Wiederanlaufs zu Beginn dieses Durchlaufs**.
        //
        // `schedulePass` läuft nicht allein: Der Koordinator gibt seinen Aktor an jedem `await`
        // frei, also können sich zwei Durchläufe verschränken. Ein Ergebnis, das vor der Abgabe
        // gelesen wurde, sagt danach nichts mehr über die Gegenwart aus. Die Epoche macht genau
        // diesen Unterschied sichtbar; ein bloßes „steht ein Wecker aus?" könnte einen fremden
        // neuen nicht von dem eigenen alten unterscheiden.
        let retryEpoch = queueRetryEpoch
        while let networkClass {
            // B-681: Ein gescheitertes Lesen im Verdrängungsschritt ist
            // dieselbe Sorte Ausstieg wie ein werfender Claim — die Zeile wartet weiter, und
            // niemand käme von allein zurück.
            let step = await preemptIfNeeded(on: networkClass)
            if step == .registryUnreadable { armQueueRetry(); return }
            let withdrew = step == .withdrawn
            // `preemptIfNeeded` liest die Registry asynchron. Eine neuere Netzmeldung darf
            // danach keinen überholten Pass mehr zum Claim vorschieben.
            //
            // **Eine zurückgenommene Verdrängung zwingt ebenso zum neuen Durchlauf.** Die Zeile
            // lädt danach wieder, der Platz ist also weiterhin belegt — `claimAndStart` würde
            // hier nur feststellen, dass nichts geht, und den Durchlauf beenden. Verlangt die
            // inzwischen aktuelle Netzlage die Verdrängung erneut, bliebe sie bis zu einem
            // fremden Anlass aus, und der wartende Download stünde still.
            guard self.networkClass == networkClass, !withdrew else { continue }
            switch await claimAndStart(on: networkClass) {
            case .continueScanning: continue
            // Ein sauber beendeter Durchlauf macht einen wartenden Wiederanlauf gegenstandslos:
            // Entweder läuft etwas — dann holt sein Endereignis den nächsten Durchlauf — oder es
            // gibt nichts Startbares. Beides braucht keinen Wecker.
            // Aber nur den Wecker, der schon zu Beginn dieses Durchlaufs stand — ein inzwischen
            // von einem anderen Durchlauf geschärfter überlebt.
            case .done: cancelQueueRetry(observedAt: retryEpoch); return
            // **Hier wird bewusst NICHT auf Aktualität geprüft** (abgelehnt,
            // mit Begründung). Ein überholter Durchlauf kann hier einen Wecker stellen,
            // den ein inzwischen erfolgreicher Nachbar überflüssig gemacht hat. Der Preis dafür
            // ist genau eine Auswahl-Abfrage 30 Sekunden später, die dann nichts findet.
            //
            // Eine Frischeprüfung an dieser Stelle könnte dagegen einen Wecker unterdrücken, der
            // gebraucht wird — und dann steht die Zeile bei stabiler Netzlage endlos. Das ist die
            // Sorte Fehler, um die es wiederholt ging. Die Abwägung ist
            // dieselbe wie am Abbestellen: im Zweifel lieber ein Wecker zu viel.
            case .transientFailure: armQueueRetry(); return
            }
        }
    }

    private func claimAndStart(on networkClass: DownloadNetworkClass) async -> ClaimOutcome {
        let outcome: DownloadClaimOutcome
        do {
            outcome = try await registry.claimNextRunnable(
                networkClass: networkClass, heldSources: await playbackHeldSourceIDs()
            )
        } catch {
            // **Keine Aussage darüber, WAS scheiterte**: Die Auswahl wirft beim Lesen
            // ebenso wie beim Schreiben, und diese Stelle sieht nur, dass sie geworfen hat. Ein
            // behauptetes Lesescheitern widerspräche der `dl-writeFailed`-Zeile, die ein
            // gescheiterter Schreibvorgang im selben Moment hinterlässt.
            logDownloadQueueIdle(reason: .claimThrew, shape: nil, networkClass: networkClass)
            return .transientFailure
        }
        let row: DownloadSnapshot
        switch outcome {
        case let .claimed(claimed):
            row = claimed
            await retryDiagnostics?.recordClaimed(claimed)
        case let .idle(reason, shape):
            logDownloadQueueIdle(reason: reason, shape: shape, networkClass: networkClass)
            return .done
        }
        // Beansprucht ohne Versuch ist ein Widerspruch, kein Wartezustand.
        guard let attemptID = row.currentAttemptID else { return .done }
        guard await requeueIfStartIsNoLongerValid(
            row, attemptID: attemptID, scheduledNetworkClass: networkClass, taskWasBegun: false
        ) else { return .continueScanning }
        return await start(row, attemptID: attemptID, scheduledNetworkClass: networkClass)
    }

    /// Vermerkt den bereits laufenden Auftrag an der Zeile. `true` heißt wie überall hier: Der
    /// Platz ist wieder frei, ein weiterer Anlauf lohnt.
    ///
    /// Nicht mehr `private`, seit die Start-Pipeline in einer eigenen Datei liegt (B-681):
    /// Swift bindet `private` an die DATEI, nicht an den Typ. Die Sichtbarkeit endet
    /// weiterhin am Modul.
    func recordStart(
        _ row: DownloadSnapshot, attemptID: UUID, scheduledNetworkClass: DownloadNetworkClass
    ) async -> Bool {
        lastPersistedProgress = nil
        let pool = DownloadSessionPool.pool(allowsCellular: row.allowsCellular)
        // Erst `resume`, dann der Vermerk — gewollt: Stirbt der Prozess dazwischen, findet der
        // Startabgleich einen lebenden Auftrag zu einer `preparing`-Zeile vor und adoptiert ihn.
        // Umgekehrt gäbe es einen Vermerk ohne Auftrag, und der Transfer liefe nie an.
        let result = await applyTerminalAndSettle(
            .taskStarted(attemptID: attemptID, expectedByteCount: nil),
            to: row.id
        )
        guard result?.accepted == true else {
            if let result {
                logDownloadStartAbort(
                    attemptID: attemptID,
                    abort: .recordRejected(rejection: result.rejection, from: result.fromStatus)
                )
            } else {
                logDownloadStartUnrecorded(
                    attemptID: attemptID, pool: pool, networkClass: scheduledNetworkClass
                )
            }
            // Der Schreibpfad ist ausgeschöpft: Der Auftrag läuft weiter und wird beim nächsten
            // Startabgleich als lebender `preparing`-Versuch adoptiert. Ein Abbruch würde ihn
            // ohne dauerhaft gespeicherten Terminalübergang festklemmen.
            // Nur das lokale Ergebnis belegt diesen Fall. Das actor-weite Stoppsignal kann
            // während der Suspendierung von einem fremden Ereignis gesetzt worden sein; ein hier
            // abgewiesener Vermerk behält trotzdem seine eigene Aufräumpflicht (B-680).
            if result == nil { return true }
            // **Aus `preempting` wird NICHT abgebrochen**. Dieser
            // Zustand ist an dieser Stelle nur auf einem Weg erreichbar: Die Erste-Byte-Frist ist
            // im Fenster zwischen Auftragserzeugung und Vermerk abgelaufen. Hat sie ihre
            // Zurückstellung inzwischen zurückgenommen — weil doch Bytes kamen —, läuft der Auftrag
            // gesund weiter, und ein Abbruch hier tötete genau den Transfer, den die Rücknahme
            // gerade als lebendig belegt hat; sein `taskCancelled` prallte danach an `downloading`
            // ab und die Zeile hinge bis zum nächsten Abgleich. Ein Nutzerabbruch ergäbe
            // `cancelling`, eine Verdrängung der Pipeline kehrt vor `recordStart` zurück — für
            // `cancelling` und `removing` bleibt der Abbruch deshalb richtig.
            if result?.fromStatus != .preempting {
                // Der Vermerk wurde abgewiesen — die Zeile hat sich unter der Pipeline
                // weiterbewegt. Der soeben erzeugte Auftrag gehört dann sofort weg.
                await cancelUnrecordedStart(attemptID)
            }
            return true
        }
        // Bekräftigung, keine Neuigkeit: Gesetzt wurde der aktive Versuch schon mit dem
        // Systemauftrag. Sie steht hier, weil eine zwischenzeitliche Rücknahme denselben Wert führt
        // und der Vermerk ihn nicht widerlegen darf. **Die Lage bei der Entstehung des Auftrags
        // bleibt dabei erhalten** (B-684): Sie ist eine Eigenschaft des Auftrags, nicht dieses
        // Vermerks — überschriebe die Bekräftigung sie, ginge sie auf dem Normalweg jedes Mal
        // verloren.
        reaffirmActiveAttempt(id: attemptID, pool: pool)
        // Erst hier — der Auftrag läuft, und sein Vermerk ist dauerhaft gespeichert. Eine frühere
        // Zeile würde einen Start behaupten, den die beiden Ausstiege darüber gerade widerlegen.
        logDownloadStart(
            id: row.id, attemptID: attemptID, pool: pool,
            networkClass: scheduledNetworkClass, kind: row.kind
        )
        guard await requeueIfStartIsNoLongerValid(
            row, attemptID: attemptID, scheduledNetworkClass: scheduledNetworkClass, taskWasBegun: true
        ) else {
            return true
        }
        // **Erst hier, nicht schon bei der Auftragserzeugung** (B-684): Der Neustart läuft über die
        // Verdrängungstür, und die braucht eine Zeile, die ihren Versuch kennt. Vor diesem Vermerk
        // fände sie nichts vor und die Zusicherung verfiele stillschweigend. Deckt den Fall ab,
        // dass die App aktiv geworden ist, während der Auftrag erzeugt wurde.
        await restartActiveAttemptIfBegunInactive()
        return false
    }

    /// **Der eine Ausgang für jeden Versuch, den die Start-Pipeline zurücklässt, ohne dass ein
    /// Systemauftrag für ihn existiert.**
    ///
    /// Ein Ende ist nur aus drei Quellen zugesagt: einem lebenden Systemauftrag, dieser laufenden
    /// Pipeline oder dem nächsten Startabgleich. Verlässt die Pipeline ihren Versuch, bevor
    /// `begin` ihn übernommen hat, fällt die zweite Quelle weg und die erste hat nie existiert —
    /// die Zeile wartete dann auf eine Meldung, die niemand versprochen hat, und hielte als
    /// `cancelling` oder `removing` den einzigen Transfer-Platz bis zum App-Neustart.
    ///
    /// **Deshalb entscheidet hier der Zustand, nicht die Aufrufstelle.** Vier Ausstiege führten
    /// zuvor jeder für sich Buch darüber, was zu tun sei, und jeder vergaß einen Fall — immer
    /// wieder. Eine Beschreibung dieses Endes kann nicht auseinanderlaufen, und ein
    /// künftiger fünfter Ausstieg erbt sie, statt sie neu zu erfinden.
    ///
    /// Nicht mehr `private`, seit die Start-Pipeline in einer eigenen Datei liegt (B-681):
    /// Swift bindet `private` an die DATEI, nicht an den Typ. Die Sichtbarkeit endet
    /// weiterhin am Modul.
    func settleAttemptWithoutTask(attemptID: UUID) async {
        guard let match = await terminalAttempt(attemptID: attemptID) else { return }
        if match.role == .retained {
            await settleRetainedAttemptWithoutTask(match, attemptID: attemptID)
            return
        }
        let current = match.snapshot
        switch DownloadTransition.settlementAuthority(for: current.status) {
        case .liveTask, .terminalConsumed, .none:
            // Nicht unsere Zuständigkeit: Entweder meldet sich noch jemand, oder die Zeile ist
            // längst zur Ruhe gekommen.
            return
        case .pipeline:
            await settle(current, attemptID: attemptID)
        }
    }

    private func settle(_ current: DownloadSnapshot, attemptID: UUID) async {
        // `preparing` gehört zurück in die Warteschlange, alles andere ist ein beendeter Abbruch.
        let event: DownloadEvent
        switch current.status {
        case .removing:
            event = .reconciledTaskMissing(attemptID: attemptID)
        case .preparing:
            event = .preempted(attemptID: attemptID)
        case .queued, .downloading, .interrupted, .preempting, .suspended, .cancelling,
             .finishing, .completed, .failed, .cancelled:
            event = .taskCancelled(attemptID: attemptID)
        }
        guard let result = await applyTerminalAndSettle(event, to: current.id),
              result.accepted else { return }
        clearActiveAttempt(attemptID)
        await finishPendingRemoval(id: current.id)
    }

    /// Lässt den beanspruchten Versuch sichtbar scheitern.
    ///
    /// **Auch hier existiert kein Systemauftrag** — er wäre erst durch `begin` entstanden. Traf
    /// währenddessen ein Löschauftrag ein, hält `(.removing, .transferFailed)` den Zustand samt
    /// Versuchskennung bewusst fest: Die Löschabsicht überlebt jede Meldung. Nur wartet sie hier
    /// auf ein Terminalereignis, das niemals kommt. Dieselbe Regel wie beim abgelehnten Start —
    /// wer beweisen kann, dass nichts mehr gemeldet wird, muss selbst vollziehen.
    ///
    /// Nicht mehr `private`, seit die Start-Pipeline in einer eigenen Datei liegt (B-681):
    /// Swift bindet `private` an die DATEI, nicht an den Typ. Die Sichtbarkeit endet
    /// weiterhin am Modul.
    func failClaimed(
        _ row: DownloadSnapshot, attemptID: UUID, reason: DownloadFailureReason
    ) async {
        guard let result = await applyTerminalAndSettle(
            .transferFailed(attemptID: attemptID, reason: reason), to: row.id
        ), result.accepted else { return }
        guard result.snapshot?.status == .removing else { return }
        await finishPendingRemoval(id: row.id)
    }

    private func cancelUnrecordedStart(_ attemptID: UUID) async {
        await transport.cancel(attemptID: attemptID)
        clearActiveAttempt(attemptID)
    }

    /// Gibt einen bereits beanspruchten Versuch wieder frei, sobald seine Netzfreigabe während
    /// einer asynchronen Vorbereitung weggefallen ist. `true` heißt: Der Start darf weitergehen.
    ///
    /// Nicht mehr `private`, seit die Start-Pipeline in einer eigenen Datei liegt (B-681):
    /// Swift bindet `private` an die DATEI, nicht an den Typ. Die Sichtbarkeit endet
    /// weiterhin am Modul.
    func requeueIfStartIsNoLongerValid(
        _ row: DownloadSnapshot, attemptID: UUID, scheduledNetworkClass: DownloadNetworkClass,
        taskWasBegun: Bool
    ) async -> Bool {
        let sourceClass = networkClassQuery?()?.networkClass ?? self.networkClass
        guard self.networkClass == scheduledNetworkClass, let networkClass, let sourceClass,
              DownloadPolicy.isRunnable(
                allowsCellular: row.allowsCellular, cellularStalled: row.cellularStalled,
                on: networkClass
              ),
              DownloadPolicy.isRunnable(
                allowsCellular: row.allowsCellular, cellularStalled: row.cellularStalled,
                on: sourceClass
              ) else {
            if taskWasBegun {
                // **Die Zeile entsteht hier, weil nur hier der Ausgang vorliegt**.
                // Weiter oben protokolliert, müsste sie „verdrängt" behaupten — und in
                // drei von vier Ausgängen läuft der Auftrag weiter.
                let pool = DownloadSessionPool.pool(allowsCellular: row.allowsCellular)
                // Die Pipeline-Zeile kann die Adressform noch nicht tragen: Der Vermerk sitzt
                // unmittelbar vor `begin`. Ohne frischen Stand würde der Lebensbeweis diese Tür
                // verfehlen — und der Auftrag stürbe, obwohl Bytes schon unterwegs sind.
                let synthesized = (try? await registry.download(id: row.id))?.cellularSynthesized
                    ?? row.cellularSynthesized
                if let networkClass,
                   await armSynthesizedWatchInsteadOfCancelling(
                    usesSynthesizedAddress: synthesized, attemptID: attemptID, pool: pool,
                    on: networkClass
                   ) {
                    return true
                }
                let outcome = await requestPreemption(row, attemptID: attemptID, pool: pool)
                logDownloadPreemption(
                    attemptID: attemptID, pool: pool,
                    networkClass: scheduledNetworkClass, outcome: outcome
                )
            } else {
                // **Nicht einfach `.preempted`.** Hat die Nutzerin während der Vorbereitung
                // abgebrochen oder gelöscht, steht die Zeile längst auf `cancelling`/`removing`,
                // und `.preempted` prallt dort ab — die Zeile bliebe belegt zurück, obwohl es
                // keinen Auftrag gibt, der sie je beenden könnte. Der Trichter entscheidet nach
                // dem tatsächlichen Zustand und deckt beide Fälle mit derselben Regel.
                //
                // **Nur dieser Zweig ist ein ausgebliebener Start.** Mit `taskWasBegun` existiert
                // der Systemauftrag bereits — das ist eine Verdrängung und keine Zeile für
                // `dl-noStart`, sonst behauptete das Protokoll einen Start, den es nie gab, als
                // gescheitert.
                logDownloadStartAbort(attemptID: attemptID, abort: .networkChanged)
                await settleAttemptWithoutTask(attemptID: attemptID)
            }
            return false
        }
        return true
    }
}

import Foundation
import IPTVModels

/// Ein offener Nachzügler-Merker: die Epoche seines Auftrags und der Zeitpunkt seiner Entstehung.
///
/// Der Zeitpunkt trägt die **Haltbarkeit der Ursachenbehauptung**. Der Merker
/// sagt „zu diesem Fehler ist eine Wechselmeldung unterwegs"; nach einer halben Minute ist das
/// keine Behauptung mehr, sondern eine Hoffnung. Ohne Frist hing der Verfall daran, dass der
/// Monitor zwischendurch überhaupt etwas meldet — und genau das sichert er nicht zu.
struct DownloadFailureRequeueMarker {
    /// Der Grenzstand der Quelle, als dieser Fehler verbucht wurde. Belegt wird der Merker nur von
    /// einer Grenze, die **danach** aufgezeichnet wurde — eine ältere, erst
    /// später verarbeitete Grenze löste sonst ein Scheitern ein, mit dem sie nichts zu tun hat.
    let atBoundaries: UInt64
    let recordedAt: ContinuousClock.Instant
}

/// Die Uhr des Koordinators. `ContinuousClock` läuft auch während einer Suspendierung weiter — und
/// genau das ist hier richtig: Wurde die App eine Stunde angehalten, ist die Behauptung „zu diesem
/// Fehler gehört ein Netzwechsel" ebenso abgelaufen, als wäre die Stunde im Vordergrund vergangen.
typealias DownloadMonotonicNow = @Sendable () -> ContinuousClock.Instant

/// **Der Vertrag des Nachzügler-Merkers** (B-719) — die geschlossene Liste seiner Eingaben.
///
/// Der Merker gibt es, weil Fehler- und Netzmeldung über zwei ungeordnete Kanäle kommen: Trifft der
/// Fehler zuerst ein, kennt die Einordnung die neue Netzlage noch nicht, verbucht gewöhnlich, und
/// die Zeile steht auf „Fehlgeschlagen" — obwohl sie im neuen Netz sofort wieder laufen könnte.
///
/// Sechsmal wurde je eine Eingabe nachgereicht, ohne dass das Alphabet je aufgezählt
/// worden wäre. Hier steht es vollständig; wer eine siebte Eingabe findet, hat einen echten Fund:
///
/// | Eingabe | Ausgang |
/// | --- | --- |
/// | Netzlage beim Fehler noch unbekannt | Es entsteht kein Merker (`requeueCandidateBoundaries`) |
/// | Der Übergang ließ die Zeile nicht scheitern | Es entsteht kein Merker (`noteFailureRequeue`) |
/// | Der Wechsel ist beim Fehler bereits aufgezeichnet | Sofort als Wechsel eingeordnet, kein Merker |
/// | Die Epoche rotierte während des Schreibens | Direkt belegt statt vermerkt |
/// | Neue Beobachtung **mit** Grenzübertritt | Beleg und Einlösung |
/// | Neue Beobachtung **ohne** Grenzübertritt | Verfall |
/// | Gar keine Beobachtung mehr | Verfall nach `failureRequeueValidity` |
/// | Nutzer-Absicht an der Zeile | Verfall in beiden Sammlungen |
/// | Einlösung am erschöpften Schreibpfad | Beleg kehrt zurück, Wecker löst erneut ein — ohne Sperre |
///
/// Nicht abgedeckt und ausdrücklich benannt: Erreicht der Transportfehler den Koordinator, bevor
/// der Monitor den Wechsel überhaupt **erzeugt** hat, verfällt der Merker an der nächsten
/// gleichklassigen Beobachtung zu früh. Dafür bräuchte es eine Ordnung zwischen zwei
/// Systemkanälen, die iOS nicht anbietet; der Ausgang ist konservativ.
extension DownloadCoordinator {

    /// Wie lange die Behauptung „zu diesem Fehler gehört ein Netzwechsel" gültig bleibt.
    ///
    /// **Eine Abwägung, keine Messung** — dieselbe Begründungsform wie `queueRetryDelay`. Am Gerät
    /// lagen zwischen Pfadwechsel und Fehlermeldung 336 ms; 30 Sekunden sind rund das Hundertfache
    /// und damit großzügig, ohne dass ein längst gescheiterter Download Stunden später unvermittelt
    /// über Mobilfunk neu anläuft.
    ///
    /// Das ist bewusst **kein** geratenes Erkennungsfenster — solche wurden in dieser Arbeit
    /// mehrfach verworfen, weil sie einen Wechsel *vermuten*. Erkannt wird weiterhin exakt über die
    /// Epoche; die Frist begrenzt nur, wie lange eine unbeantwortete Behauptung offen bleibt.
    static let failureRequeueValidity: Duration = .seconds(30)

    /// Die Schreibtür ohne die Epochen-Nachbedingung. Wer zwischen Niederschrift und
    /// Nachbedingung noch etwas vermerken muss — der Rohverbrauch vor der Stall-Prüfung (B-739) —,
    /// geht hier durch. Alle anderen rufen `applyTerminalAndSettle` und erben die Nachbedingung.
    func applyTerminal(_ event: DownloadEvent, to id: UUID) async -> DownloadApplyResult? {
        // Wie `applyAndSettle`: während des Resets nicht in schon geräumte Tabellen
        // schreiben — und den Scheduler nicht als defekt markieren. Die Zeilen fallen
        // gleich; ein `ActivityQuiesced` ist kein Speicherschaden.
        guard ActivityQuiesce.current.mayStart() else { return nil }
        invalidateFailureMarkerIfUserIntent(event, on: id)
        guard let result = await retryingRegistryWrite({ try await self.registry.apply(event, to: id) }) else {
            markTerminalEventUnprocessed()
            return nil
        }
        await retryDiagnostics?.recordApplied(event, result: result, rowID: id)
        return result
    }

    func applyTerminalAndSettle(_ event: DownloadEvent, to id: UUID) async -> DownloadApplyResult? {
        guard let result = await applyTerminal(event, to: id) else { return nil }
        await settleAndDropStallFromEndedEpoch(result, to: id)
        return result
    }

    func terminalAttempt(attemptID: UUID) async -> DownloadAttemptMatch? {
        do {
            return try await registry.attemptMatch(attemptID: attemptID)
        } catch {
            markTerminalEventUnprocessed()
            return nil
        }
    }

    func markTerminalEventUnprocessed() {
        eventPersistenceFailed = true
        schedulerIsReady = false
    }

    func retryingRegistryWrite<T: Sendable>(
        _ operation: @escaping @Sendable () async throws -> T
    ) async -> T? {
        for attempt in 0..<3 {
            if let value = try? await operation() { return value }
            if attempt < 2 { try? await Task.sleep(for: .milliseconds(25)) }
        }
        return nil
    }

    func handleTransferFailed(attemptID: UUID, reason: DownloadFailureReason) async {
        guard let match = await terminalAttempt(attemptID: attemptID) else { return }
        let row = match.snapshot
        // Ein gescheiterter Heilversuch endet im Warten statt im Fehler (B-676 PR B):
        // Im WLAN läuft derselbe Download. Welche Gründe so gelten, entscheidet `DownloadPolicy`.
        // B-719 PR 1: Seit im teuren Netz zuerst geheilt wird, ist der letzte Versuch der direkte —
        // die Adressform allein trüge die Zusage oben nicht mehr (Begründung an der Regel).
        let stalls = DownloadPolicy.stallsInsteadOfFailing(
            reason, usesSynthesizedAddress: match.cellularSynthesized,
            afterSpentHealing: healingEpoch.healingWasSpent(rowID: row.id)
        )
        // **Ein Transfer, den ein Netzwechsel gekappt hat, ist nicht gescheitert** (B-719). Am Gerät
        // gemessen: 336 ms nachdem WLAN zu einem laufenden Mobilfunk-Transfer dazukam, stand die
        // Zeile auf „Fehlgeschlagen" — obwohl derselbe Titel im neuen Netz sofort wieder ladbar war.
        //
        // Erkannt wird das an der **Epoche**, nicht an einem Zeitfenster: Die Netz-Epoche wird bei
        // jedem echten Klassenwechsel erneuert, und der Auftrag trägt die seiner Entstehung. Sind
        // beide verschieden, hat unter ihm das Netz gewechselt — das ist ein Beleg, keine Vermutung.
        //
        // **Höchstens ein Wiedereinreihen je Wechsel**, und zwar strukturell: Der Neustart entsteht
        // in der jetzigen Epoche, ein zweites Scheitern ohne weiteren Wechsel findet also dieselbe
        // Generation vor und endet regulär im Fehler. Es braucht keinen Zähler.
        //
        // **Gefragt wird versuchsbezogen, in EINEM Vergleich**: Hat die Quelle
        // seit dem Beginn genau dieses Versuchs eine Grenze aufgezeichnet? Ob sie schon verarbeitet
        // ist, spielt keine Rolle — beides zählt, und beides gehört zu diesem Versuch.
        //
        // Vorher standen hier zwei Vergleiche nebeneinander, und beide waren koordinatorbezogen:
        // die Geburts-Epoche gegen die aktuelle, und ein Blick, ob die Quelle voraus ist. Eine
        // Grenze, die VOR dem Start aufgezeichnet wurde, erfüllte je nach Zustellzeitpunkt den
        // einen oder den anderen — und ein Versuch, der erst danach begann, verlor seinen
        // Fortschritt für einen Wechsel, den er nie erlebt hat.
        //
        // Die Quelle wird dafür gespäht, bewusst ohne Wartepunkt: Ein vollständiges Auffrischen
        // mitten in der Fehlerbehandlung brächte Scheduler-Durchlauf und Einlösung mit.
        let grenzenJetzt = sourceBoundaries()
        let networkChanged = !stalls
            && DownloadPolicy.isTransportLevel(reason)
            && activeAttempt?.id == attemptID
            && grenzenJetzt > (activeAttempt?.bornAtBoundaries ?? grenzenJetzt)
        let event: DownloadEvent = if stalls {
            .cellularStallConfirmed(attemptID: attemptID)
        } else if networkChanged {
            .networkClassChangedMidTransfer(attemptID: attemptID)
        } else {
            .transferFailed(attemptID: attemptID, reason: reason)
        }
        // **Die Absicht wird VOR dem Übergang erfasst, der Merker aber erst DANACH geschrieben**.
        // Vorher steht die Geburts-Epoche noch am laufenden Versuch;
        // nachher weiß erst der Übergang, ob dieser Fehler die Zeile überhaupt scheitern ließ.
        let born = requeueCandidateBoundaries(event, reason: reason, attemptID: attemptID)
        guard let result = await applyTerminalAndSettle(event, to: row.id),
              result.accepted else { return }
        let einloesenSofort = born.map { noteFailureRequeue(result, born: $0, rowID: row.id) } ?? false
        clearActiveAttempt(attemptID)
        await finishPendingRemoval(id: row.id)
        await schedulePass()
        if einloesenSofort { await redeemClaimedFailureRequeues() }
    }

    /// Die Geburts-Epoche, unter der ein Nachzügler-Merker für diesen Fehler infrage käme.
    ///
    /// **Der Merker gehört zur zweiten Meldung** (Signalordnung): Wurde gewöhnlich verbucht, obwohl
    /// es ein Transportfehler des aktiven Versuchs war, kann die Netzmeldung noch unterwegs sein.
    ///
    /// **Ohne bekannte Netzlage gibt es keinen Merker** (jetzt an der Quelle
    /// statt am Verfall): Vor der ersten Pfadmeldung hat ein Fehler keinen Wechsel als Partner —
    /// die erste Meldung ist eine Basislinie. Das hier gar nicht erst anzulegen ist die schmalere
    /// Stelle als es hinterher wegzuräumen.
    private func requeueCandidateBoundaries(
        _ event: DownloadEvent, reason: DownloadFailureReason, attemptID: UUID
    ) -> UInt64? {
        guard case .transferFailed = event, DownloadPolicy.isTransportLevel(reason),
              networkClass != nil, activeAttempt?.id == attemptID else { return nil }
        return activeAttempt?.bornAtBoundaries
    }

    /// Vermerkt den Nachzügler — oder löst sofort ein, wenn der Wechsel inzwischen da ist.
    ///
    /// **Die Nachbedingung entscheidet, nicht die Absicht**: Vermerkt wird nur,
    /// wenn genau dieser Übergang die Zeile aus einem anderen Zustand nach `failed` geführt hat.
    /// Vorher genügte „ein Transportfehler des aktiven Versuchs", und das trifft auch einen
    /// **abgehängten Altversuch**: Ist ein historischer Versuch zum Speicherkandidaten befördert
    /// worden, während der aktive Auftrag noch ein anderer ist, ließ dessen Scheitern die Zeile
    /// unberührt — der Merker lag trotzdem da und hätte ein späteres, fremdes Scheitern (etwa am
    /// Speichern) wiedereingereiht. Das kostete einen vollständigen Neudownload.
    ///
    /// `fromStatus != .failed` gehört dazu: Eine bereits gescheiterte Zeile mit noch lebendem
    /// Altversuch erfüllt sonst „steht auf `failed`", ohne dass dieser Übergang etwas scheitern ließ.
    ///
    /// **Die Rückgabe schließt das Fenster, das durch das Verschieben entstand:** Der Übergang hat
    /// den Aktor freigegeben. Ist die Epoche inzwischen rotiert, hat der Wechsel den Merker nicht
    /// mehr vorfinden können — dann ist hier der Spätere, der beides weiß, und die Zeile geht
    /// direkt in den Beleg statt in die Warteliste.
    private func noteFailureRequeue(
        _ result: DownloadApplyResult, born: UInt64, rowID: UUID
    ) -> Bool {
        guard result.snapshot?.status == .failed, result.fromStatus != .failed else { return false }
        guard sourceBoundaries() <= born else {
            claimedFailureRequeues.insert(rowID)
            return true
        }
        pendingFailureRequeues[rowID] = DownloadFailureRequeueMarker(
            atBoundaries: born, recordedAt: now()
        )
        return false
    }

    /// **Belegt** die Merker der endenden Epoche — synchron, ohne jeden Wartepunkt (B-719).
    ///
    /// **Wer zuletzt kommt, weiß beides.** Die Einordnung beim Fehler kann die Netzlage noch nicht
    /// kennen; die Pfadmeldung kennt beide. Der Vergleich bleibt exakt über die Epoche — belegt
    /// wird nur ein Scheitern, dessen Auftrag in der soeben beendeten Generation entstand.
    ///
    /// **Beleg und Einlösung sind getrennt**, weil zwischen beiden Wartepunkte
    /// liegen: Der Beleg gehört in denselben ununterbrochenen Abschnitt wie die Epochenrotation,
    /// sonst kann eine zweite Pfadmeldung derselben Klasse ihn vorher wegräumen. Ab hier erreicht
    /// die Einträge nur noch eine ausdrückliche Nutzer-Absicht.
    func claimFailureRequeues(boundaries: UInt64) {
        let jetzt = now()
        // **Abgelaufene Merker werden geräumt, nicht belegt**. Ohne Frist hing
        // der Verfall daran, dass zwischen Fehler und Wechsel überhaupt eine gleichklassige
        // Beobachtung eintrifft — der Monitor sichert das nicht zu. Ein gewöhnlicher Timeout, dem
        // Stunden später ein echter Wechsel folgt, hätte den Download sonst unvermittelt neu
        // gestartet, im Zweifel über Mobilfunk. Geprüft wird beim Lesen statt per Wecker: Ein
        // abgelaufener Merker kann nichts bewirken, ohne hier vorbeizukommen.
        let abgelaufen = pendingFailureRequeues.filter {
            $0.value.recordedAt.duration(to: jetzt) > Self.failureRequeueValidity
        }.keys
        for rowID in abgelaufen { pendingFailureRequeues.removeValue(forKey: rowID) }
        // **Nur eine SPÄTER aufgezeichnete Grenze belegt**: Eine Grenze, die
        // schon vor dem Fehler in der Quelle stand und erst jetzt verarbeitet wird, hat mit ihm
        // nichts zu tun.
        let betroffen = pendingFailureRequeues.filter { $0.value.atBoundaries < boundaries }.keys
        for rowID in betroffen {
            pendingFailureRequeues.removeValue(forKey: rowID)
            claimedFailureRequeues.insert(rowID)
        }
    }

    /// Löst die belegten Merker ein: aus `failed` zurück in die Warteschlange.
    ///
    /// **Die Entnahme steht vor dem Schreiben, je Zeile.** Damit löst ein zweiter Wechsel, der
    /// während eines Wartepunkts hier hereinkommt, keine Zeile ein zweites Mal ein — und eine
    /// Nutzer-Absicht, die die Zeile inzwischen angefasst hat, findet ihren Eintrag noch vor.
    func redeemClaimedFailureRequeues() async {
        var korrigiert = false
        // **Der Beleg bleibt bis nach dem Schreiben in der Sammlung.** Sonst trifft eine
        // Nutzer-Absicht während des Wartepunkts eine leere Menge, und die Korrektur schreibt
        // hinterher auf ein späteres, eigenes `failed`.
        var writeFailed = false
        let batch = claimedFailureRequeues
        for rowID in batch {
            guard claimedFailureRequeues.contains(rowID) else { continue }
            // **Eigener Schreibweg, nicht die Tür für terminale Ereignisse**.
            // Die Korrektur ist keines — sie lässt bei ihrem Fehlschlag kein Systemereignis
            // unverbucht, die Zeile steht dauerhaft und konsistent auf `failed`, nur unkorrigiert.
            guard let result = await retryingRegistryWrite({
                try await self.failureCorrection(rowID)
            }) else {
                if claimedFailureRequeues.contains(rowID) { writeFailed = true }
                continue
            }
            guard claimedFailureRequeues.contains(rowID) else { continue }
            claimedFailureRequeues.remove(rowID)
            await settleAndDropStallFromEndedEpoch(result, to: rowID)
            if result.accepted { korrigiert = true }
        }
        if writeFailed {
            // Ein Beleg ohne nächsten Anlass wartete auf die nächste Rotation, und die kann Stunden
            // entfernt sein. Der vorhandene Wecker für vorübergehende Störungen ist der Rückweg.
            armQueueRetry()
        }
        // Ein Durchlauf für alle: Es gibt ohnehin nur einen Transfer-Platz.
        if korrigiert { await schedulePass() }
    }

    /// Verwirft den Merker, sobald jemand die Zeile selbst anfasst.
    ///
    /// Ohne das könnte die nachlaufende Netzmeldung eine Zeile wiederbeleben, die die Nutzerin
    /// gerade bewusst wiederholt, abgebrochen oder entfernt hat.
    ///
    /// **Aus beiden Sammlungen**, denn ein belegter Merker ist gegen Pfadmeldungen absichtlich
    /// immun: Nur die Nutzer-Absicht schlägt ihn noch. Eine künftige dritte Sammlung gehört
    /// ebenfalls hierher.
    func invalidateFailureMarker(for rowID: UUID) {
        pendingFailureRequeues.removeValue(forKey: rowID)
        claimedFailureRequeues.remove(rowID)
    }

    /// **An der Schreibtür für Abbrechen und Wiederholen** (B-719): Beide Absichten gehen durch
    /// `apply`, der Merker verfällt deshalb hier. Löschen läuft über die eigene Löschnaht
    /// (`remove(id:)`) und nicht durch `apply` — dort steht die zweite Stelle. Eine Liste der
    /// Intents zu pflegen hätte denselben Weg genommen wie die Zellenliste des
    /// Netzwechsel-Ereignisses — vier Runden, vier vergessene Fälle.
    ///
    /// Das Löschereignis steht trotzdem in der Aufzählung, und zwar als Vorsorge: Heute erreicht es
    /// diese Tür nicht, weil die Registry es innerhalb der atomaren Löschanfrage selbst verbucht.
    /// Führte je ein Weg das Löschen doch durch `apply`, verfiele der Merker hier von allein statt
    /// stillschweigend liegenzubleiben. Der Zweig kostet nichts und deckt die Richtung ab, in der
    /// dieser Fehler schon einmal entstanden ist.
    func invalidateFailureMarkerIfUserIntent(_ event: DownloadEvent, on rowID: UUID) {
        switch event {
        case .userRequestedCancel, .userRequestedRemove, .userRequestedRetry:
            invalidateFailureMarker(for: rowID)
        default:
            break
        }
    }

    func handleTaskCancelled(attemptID: UUID) async {
        guard let match = await terminalAttempt(attemptID: attemptID) else { return }
        let row = match.snapshot
        guard let result = await applyTerminalAndSettle(
            .taskCancelled(attemptID: attemptID), to: row.id
        ), result.accepted else { return }
        clearActiveAttempt(attemptID)
        await finishPendingRemoval(id: row.id)
        await schedulePass()
    }

    func handleFileStaged(attemptID: UUID, containerExtension: String?) async {
        // **Ein Lesefehler ist keine Antwort.** Nur ein erfolgreiches „es gibt keine Zeile"
        // rechtfertigt das Löschen; ein vorübergehend gescheitertes Lesen würde sonst eine
        // vollständig übertragene Datei wegwerfen, für die es sehr wohl eine Zeile gibt.
        let match: DownloadAttemptMatch?
        do {
            match = try await registry.attemptMatch(attemptID: attemptID)
        } catch {
            markTerminalEventUnprocessed()
            return
        }
        guard let match else {
            // Keine Zeile trägt diesen Versuch: Die Datei ist herrenlos, und kein Übergang wird
            // sie je wieder erwähnen. Sie jetzt liegen zu lassen hieße, mehrere Gigabyte bis zum
            // nächsten Kaltstart zu behalten.
            removeStagedFile(attemptID)
            return
        }
        let row = match.snapshot
        let result = await applyTerminalAndSettle(
            .fileStaged(attemptID: attemptID, containerExtension: containerExtension), to: row.id
        )
        guard let result, result.accepted, let staged = result.snapshot else {
            return
        }
        if match.role == .retained { clearActiveAttempt(attemptID) }
        if staged.status == .removing {
            clearActiveAttempt(attemptID)
            await finishPendingRemoval(id: row.id)
            await schedulePass()
            return
        }
        guard staged.status == .finishing, staged.currentAttemptID == attemptID else {
            await schedulePass()
            return
        }
        clearActiveAttempt(attemptID)
        _ = await finishStorage(result)
        await schedulePass()
    }
}

extension DownloadCoordinator {
    /// Führt die Löschaufträge eines Übergangs aus.
    ///
    /// **Ein Löschfehler wird bewusst geschluckt:** Er ist per Kehraus-Definition ein
    /// vorübergehendes Delta, kein Leck — der nächste Start räumt nach der Artefakt-Regel auf.
    /// Genau deshalb braucht dieser Entwurf keinen eigenen „Löschen fehlgeschlagen"-Zustand.
    func settle(_ result: DownloadApplyResult) async {
        for attemptID in result.stagedAttemptIDsToRemove {
            removeStagedFile(attemptID)
            // Verliert die Kennung ihre Zwischenablage, verliert sie auch ihren Fortsetzungsblock
            // (B-859): Er enthält die Adresse samt Zugangsdaten und soll nicht länger im Speicher
            // liegen als die Zeile, der er gehört.
            await discardResumeBlock(attemptID: attemptID)
        }
        for path in result.storedFilePathsToRemove {
            try? fileStore.removeStoredFile(relativeFilePath: path)
        }
        // Die Registry hat die Konkurrenten bereits dauerhaft freigegeben. Erst danach dürfen
        // ihre Systemaufträge enden; umgekehrt könnte deren Terminalmeldung die alte Wahrheit
        // noch einmal anwenden.
        for attemptID in result.attemptIDsToCancel {
            await transport.cancel(attemptID: attemptID)
            clearActiveAttempt(attemptID)
        }
    }
}

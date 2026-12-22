import Foundation
import IPTVModels
import IPTVSync

/// **Die Start-Pipeline: von der beanspruchten Zeile zum laufenden Auftrag.**
///
/// Eigene Datei, weil `DownloadCoordinator+Scheduling` mit den Ergebnistypen aus B-681 über die
/// 400-Zeilen-Grenze lief. Der Schnitt trennt zwei Fragen, die ohnehin verschieden sind: Dort
/// steht, WELCHE Zeile drankommt und wie der Durchlauf endet — hier, was mit ihr danach geschieht.
extension DownloadCoordinator {

    /// Quelle holen, Adresse auflösen, Auftrag erzeugen, Start vermerken.
    ///
    /// **Nach dem Claim scheitert alles gebunden:** Die Zeile trägt ab hier einen Versuch, also
    /// ist jedes Scheitern ein `transferFailed` an genau diesen Versuch. Das ungebundene
    /// `sourceUnavailable` gibt es nur als Vorab-Befund im Claim selbst.
    ///
    /// Nicht `private`: Der Durchlauf in `+Scheduling` ruft die Pipeline auf, und Swift
    /// bindet `private` an die Datei. Die Sichtbarkeit endet weiterhin am Modul.
    func start(
        _ row: DownloadSnapshot, attemptID: UUID, scheduledNetworkClass: DownloadNetworkClass
    ) async -> ClaimOutcome {
        // **Vor dem ersten Wartepunkt.** Alles danach — Auflösung, Heilung, Auftragserzeugung —
        // gibt den Aktor frei. Ein dort aufgezeichneter Wechsel gehört zu diesem Versuch; würde
        // die Geburt erst unmittelbar vor `begin` gelesen, trüge der Auftrag die neue Grenze und
        // sein Pfadwechsel-Fehler landete als endgültiges Scheitern.
        let bornAtBoundaries = sourceBoundaries()
        let lookup = await source(for: row)
        guard await requeueIfStartIsNoLongerValid(
            row, attemptID: attemptID, scheduledNetworkClass: scheduledNetworkClass, taskWasBegun: false
        ) else { return .continueScanning }
        let sourceSnapshot: SourceSnapshot
        switch lookup {
        case let .found(snapshot):
            sourceSnapshot = snapshot
        case .missing:
            logDownloadStartAbort(attemptID: attemptID, abort: .sourceMissing)
            await failClaimed(row, attemptID: attemptID, reason: .sourceUnavailable)
            return .continueScanning
        case .unavailable:
            // Der Versuch wird zurückgegeben, die Zeile wartet weiter — und **dieser Durchlauf
            // endet**. Sofort erneut zu beanspruchen hieße, bei einer anhaltenden Lesestörung im
            // Kreis zu laufen; derselbe Weg, den ein gescheitertes Lesen im Claim schon nimmt.
            logDownloadStartAbort(attemptID: attemptID, abort: .sourceUnreadable)
            await settleAttemptWithoutTask(attemptID: attemptID)
            return .transientFailure
        }
        let url: URL
        switch await resolvedAddress(
            row, attemptID: attemptID, source: sourceSnapshot,
            scheduledNetworkClass: scheduledNetworkClass
        ) {
        case let .address(resolved):
            url = resolved
        case .handled:
            return .continueScanning
        case .credentialsUnreadable:
            // **Derselbe Ausgang wie bei `SourceLookup.unavailable`** (B-746): Der Versuch wird
            // zurückgegeben, die Zeile wartet weiter — und **dieser Durchlauf endet**. Sofort
            // erneut zu beanspruchen hieße, bei einer anhaltenden Lesestörung im Kreis zu laufen.
            // Der Wecker aus `armQueueRetry` bringt sie zurück.
            await settleAttemptWithoutTask(attemptID: attemptID)
            return .transientFailure
        }
        return await beginTransfer(
            row, attemptID: attemptID, rawURL: url, bornAtBoundaries: bornAtBoundaries,
            scheduledNetworkClass: scheduledNetworkClass
        )
    }

    /// Die zweite Hälfte des Starts: Heilweg, Systemauftrag, Startvermerk.
    ///
    /// **Eigene Funktion seit B-746 PR 1** — der dritte Ausgang der Adressauflösung hat `start`
    /// über die Längen- und Verzweigungsschwelle gehoben. Der Schnitt liegt an der Stelle, an der
    /// die Frage wechselt: davor „womit soll gestartet werden?", danach „was wird daraus?". Beide
    /// Hälften behalten dieselben Zusagen wie zuvor, insbesondere die Kette der
    /// Gültigkeitsprüfungen um `begin` herum.
    private func beginTransfer(
        _ row: DownloadSnapshot, attemptID: UUID, rawURL: URL, bornAtBoundaries: UInt64,
        scheduledNetworkClass: DownloadNetworkClass
    ) async -> ClaimOutcome {
        let pool = DownloadSessionPool.pool(allowsCellular: row.allowsCellular)
        // **Der Heilweg sitzt hier und nirgends sonst** (B-676 PR B): Er ersetzt die Adresse dieses
        // einen Starts, und nur wenn dieser Zeile in dieser Netz-Epoche ein Heilversuch zusteht.
        // `nil` heißt: Er ist gescheitert, die Zeile wartet bereits sichtbar auf WLAN.
        guard let start = await healedURL(
            for: row, attemptID: attemptID, rawURL: rawURL, pool: pool
        ) else { return .continueScanning }
        guard await requeueIfStartIsNoLongerValid(
            row, attemptID: attemptID, scheduledNetworkClass: scheduledNetworkClass, taskWasBegun: false
        ) else {
            return .continueScanning
        }
        guard await beginAndRegister(
            row, attemptID: attemptID, start: start, pool: pool,
            scheduledNetworkClass: scheduledNetworkClass
        ) else { return .continueScanning }
        if var laufend = activeAttempt, laufend.id == attemptID {
            laufend.bornAtBoundaries = bornAtBoundaries
            activeAttempt = laufend
        }
        guard await requeueIfStartIsNoLongerValid(
            row, attemptID: attemptID, scheduledNetworkClass: scheduledNetworkClass, taskWasBegun: true
        ) else {
            // Der Auftrag ist erzeugt, der Vermerk kommt nicht mehr — die Spur dafür schreibt
            // `requeueIfStartIsNoLongerValid` mit dem tatsächlichen Verdrängungsausgang.
            return .continueScanning
        }
        // **Eigene Wiedergabe hat Vorfahrt** (B-859 PR 2): Fiel die Sperre zwischen Claim und
        // Auftragserzeugung, sah `beginPlaybackHold` noch keinen aktiven Versuch. Ohne Wartepunkt
        // seit der letzten Prüfung; das Ereignis bringt die Zeile von `preparing` nach `suspended`.
        // Mit der eigenen Startzeit geprüft: Ein fremder Download, der später begann als dieser
        // Transfer, ist keine Sperre für ihn (B-860); `isPlaybackHeld` gälte für einen Neustart.
        if let sourceID = row.sourceID,
           let account = limitBySource[sourceID]?.singleAccount,
           blockReason(forSource: sourceID, ownStart: ownTransferClaim?.startedAt) != nil {
            // Über `pauseTransfers(of:)` serialisiert, damit Start-Pipeline und ein wartendes
            // `beginPlaybackHold` nicht gleichzeitig an derselben Zeile in `preempting` schreiben (B-968).
            _ = await pauseTransfers(of: account)
            return .done
        }
        // `recordStart` sagt weiterhin nur „Platz frei ja/nein". Ein laufender Transfer ist kein
        // Scheitern: Sein Endereignis holt den nächsten Durchlauf zurück.
        return await recordStart(
            row, attemptID: attemptID, scheduledNetworkClass: scheduledNetworkClass
        ) ? .continueScanning : .done
    }

    /// Die Adresse für diesen Versuch — oder `nil`, wenn er dabei bereits sichtbar gescheitert ist
    /// beziehungsweise in die Warteschlange zurückging.
    ///
    /// **Beide `nil`-Wege bedeuten dasselbe für den Aufrufer:** Der Transfer-Platz ist wieder frei.
    /// Deshalb genügt hier ein Optional, und der Aufrufer braucht keinen zweiten Unterscheidungsfall.
    /// Was die Adressauflösung für diesen Start ergeben hat.
    ///
    /// **Drei Ausgänge, weil zwei nicht reichen** (B-746). Vorher gab es nur „Adresse" und „nichts"
    /// — und „nichts" bedeutete immer, dass die Zeile bereits versorgt ist. Ein nicht lesbarer
    /// Schlüsselbund braucht aber eine dritte Antwort: Die Zeile ist **nicht** versorgt, sie wartet
    /// weiter, und der Durchlauf muss enden statt weiterzusuchen.
    private enum ResolvedAddress {
        case address(URL)
        /// Die Zeile ist bereits versorgt — gescheitert, zurückgestellt oder wieder eingereiht.
        case handled
        /// Das Lesen der Zugangsdaten ist gescheitert, ohne etwas über sie auszusagen.
        case credentialsUnreadable
    }

    private func resolvedAddress(
        _ row: DownloadSnapshot, attemptID: UUID, source: SourceSnapshot,
        scheduledNetworkClass: DownloadNetworkClass
    ) async -> ResolvedAddress {
        do {
            return .address(try await resolver.resolvePlayURL(
                item: Self.playableItem(for: row), source: source,
                allowsCellular: row.allowsCellular
            ))
        } catch {
            // Wechselt WLAN-only während der Auflösung auf Mobilfunk, schlägt die absichtlich
            // mobilfunkgesperrte Anfrage fehl. Sie bleibt wartend, statt dauerhaft zu scheitern.
            guard await requeueIfStartIsNoLongerValid(
                row, attemptID: attemptID, scheduledNetworkClass: scheduledNetworkClass,
                taskWasBegun: false
            ) else { return .handled }
            // **Ein Lesefehler des Schlüsselbunds ist keine Antwort über die Quelle** (B-746) — und
            // deshalb kein Grund, die Zeile zu beerdigen. Die Prüfung steht VOR der
            // Fehlerübersetzung: `failureReason` kennt nur endgültige Gründe, und jede Zuordnung
            // dort wäre bereits ein Urteil über die Quelle.
            if case let ResolveError.credentialUnavailable(status) = error {
                logDownloadStartAbort(
                    attemptID: attemptID, abort: .credentialsUnreadable(status)
                )
                return .credentialsUnreadable
            }
            let reason = Self.failureReason(for: error)
            logDownloadStartAbort(attemptID: attemptID, abort: .failed(reason))
            await failClaimed(row, attemptID: attemptID, reason: reason)
            return .handled
        }
    }

    /// Erzeugt den Systemauftrag und macht ihn im selben Zug zum aktiven Versuch.
    ///
    /// **Die vier Schritte gehören zusammen und vertragen keine Unterbrechung** (B-676):
    /// Ab `begin` existiert der Auftrag, und die Aussage „es gibt
    /// keinen aktiven Versuch" wäre bis zum Startvermerk schlicht unwahr. Diese Unwahrheit hat vier
    /// Fehler produziert — die Erste-Byte-Frist fand ihren eigenen Versuch nicht wieder, und
    /// eine Netzmeldung in diesem Fenster konnte für ihn keine Frist schärfen. Dieselbe Regel, aus
    /// der `dl-begun` vor jeder Verzweigung steht: Was auf mehreren Wegen fehlt, gehört an die
    /// Stelle, an der es entsteht.
    ///
    /// `false` heißt: Es ist kein Auftrag entstanden, und der Versuch ist bereits abgeräumt.
    private func beginAndRegister(
        _ row: DownloadSnapshot, attemptID: UUID, start: DownloadHealedStart,
        pool: DownloadSessionPool, scheduledNetworkClass: DownloadNetworkClass
    ) async -> Bool {
        // **Die Adressform wird VOR dem Auftrag festgehalten**: Stirbt der
        // Prozess zwischen `begin` und dem Startvermerk, adoptiert der Startabgleich den lebenden
        // Auftrag — und seine Meldung trägt keine Adressform. Läge die Marke erst im Vermerk,
        // liefe der Transfer nach einem Kaltstart im WLAN stumm weiter, statt neu zu starten.
        if start.usesSynthesizedAddress {
            guard await applyTerminalAndSettle(
                .startWillUseSynthesizedAddress(attemptID: attemptID), to: row.id
            )?.accepted == true else {
                // Die Zeile hat sich unter der Pipeline weiterbewegt; ohne festgehaltene Adressform
                // darf der synthetisierte Auftrag gar nicht erst entstehen.
                await settleAttemptWithoutTask(attemptID: attemptID)
                return false
            }
        }
        // **Die letzte Prüfung sitzt hier, ohne Wartepunkt bis zur Wirkung**.
        // Die Prüfung am Kopf der Pipeline vergleicht die NetzKLASSE — gegen einen
        // Wechsel hin und zurück ist sie blind, weil am Ende wieder dieselbe Klasse dasteht. Eine
        // synthetisierte Adresse überlebt einen solchen Wechsel aber nicht, und sie stürbe stumm:
        // Der Auftrag liefe bis zur Erste-Byte-Frist ins Leere, verdrängt würde er von keiner
        // Regel, denn die Neustart-Regel greift nur beim Wechsel ins Unbeschränkte.
        if let bornIn = start.bornIn, healingEpoch.generation != bornIn {
            logDownloadSynthesis(attemptID: attemptID, outcome: .epochChanged)
            // Der Versuch geht über denselben Trichter zurück wie jeder andere Ausstieg ohne
            // Auftrag; die eben vermerkte Adressform löscht der Trichter mit, weil die Zeile dabei
            // einen Zustand ohne Versuchskennung erreicht.
            await settleAttemptWithoutTask(attemptID: attemptID)
            return false
        }
        // **Die Lage wird um die Auftragserzeugung herum ZWEIMAL an der Quelle gelesen**.
        //
        // Warum an der Quelle und nicht am gespiegelten Pegel: Der Pegel wird zugestellt, und eine
        // Zustellung kann eine Fortsetzung dieser Pipeline überholen. Der Koordinator sähe dann
        // „aktiv", während die App längst im Hintergrund ist — der Auftrag entstünde aufschiebbar,
        // trüge aber keine Marke, und die verspätete Meldung könnte sie nicht mehr nachtragen. Ein
        // solcher Download bliebe bis zur 24-Stunden-Frist liegen, also genau der Fall, für den
        // B-684 gebaut ist.
        //
        // Warum zweimal: `begin` gibt den Aktor frei. Eine einzelne Ablesung davor liesse das
        // Fenster offen, in dem der Wechsel genau während der Erzeugung fällt; eine einzelne
        // danach das umgekehrte. Erst beide zusammen belegen die Aussage, auf die es ankommt —
        // **die Quelle hat für die gesamte Erzeugung ununterbrochen dieselbe gemappte Lage
        // gemeldet.** Ein echter Hintergrundwechsel dazwischen zählt die Nummer weiter, auch
        // wenn die Lage am Ende wieder dieselbe ist. Kontrollzentrum und Mitteilungszentrale
        // ändern die gemappte Lage nicht und dürfen die Nummer deshalb nicht bewegen.
        //
        // Die Fehlerrichtung ist damit bewusst konservativ: Im Zweifel wird die Marke gesetzt.
        // Sie kostet schlimmstenfalls einen Neustart eines Auftrags ohne empfangene Bytes — und
        // ein Auftrag, der doch überträgt, wird davon ohnehin nicht angefasst.
        // Die Grenze des Kontos wird VOR der letzten Prüfung aufgefrischt: Danach darf bis `begin`
        // kein Wartepunkt mehr liegen, die Prüfung liest nur den Merker.
        if let sourceID = row.sourceID { await connectionLimit(forSource: sourceID) }
        let lageVorher = await currentAppPhase()
        // **Die Sperre wird unmittelbar vor `begin` geprüft, im selben Aktor-Zug** (B-859 PR 2): Alles
        // davor — Quelle, Adresse, Heilweg, Lagen-Lesung — hat den Aktor freigegeben, und
        // `beginPlaybackHold` sieht in dieser Zeit keinen aktiven Versuch. Ab hier trägt der
        // Versuch eine Marke, auf die `beginPlaybackHold` wartet, bis er als `activeAttempt` steht.
        guard markBeginningUnlessHeld(attemptID: attemptID, sourceID: row.sourceID) else {
            // **Parken statt Löschen bei eigener Wiedergabe** (B-907 PR 3b, B-967 Variante b):
            // Jede Ablehnung wegen eigener Wiedergabe — ob bedingt, eingerastet oder ungebunden —
            // parkt den Versuch samt Kennung und Fortsetzungsblock in `suspended(.ownPlayback)`,
            // statt den Stand zu verwerfen. Reine Fremdbelegung bleibt beim bisherigen Weg.
            if blockReason(forSource: row.sourceID, ownStart: nil) == .ownPlayback {
                // `unsaved` löscht nichts: Der Block bleibt bis zum Wiederabgleich erhalten.
                let parked = await parkAttemptForOwnPlayback(row, attemptID: attemptID)
                if parked != .notParked { return false }
            }
            await discardResumeBlock(attemptID: attemptID)
            await settleAttemptWithoutTask(attemptID: attemptID)
            return false
        }
        if let sourceID = row.sourceID { attemptSources[attemptID] = sourceID }
        // Die aufgelöste Adresse lebt nur als lokale Variable dieses Durchlaufs und wird an genau
        // eine Stelle weitergereicht. Danach existiert sie im Paket nirgends mehr (ADR 0002).
        guard await transport.begin(
            attemptID: attemptID, url: start.url, allowsCellular: row.allowsCellular
        ) else {
            finishBeginning(attemptID: attemptID)
            attemptSources.removeValue(forKey: attemptID)
            logDownloadStartAbort(attemptID: attemptID, abort: .beginRefused)
            await settleAttemptWithoutTask(attemptID: attemptID)
            return false
        }
        let lageNachher = await currentAppPhase()
        let imHintergrundBegonnen = !(lageVorher.isActive && lageNachher == lageVorher)
        activeAttempt = ActiveAttempt(
            id: attemptID, pool: pool, begunWhileInactive: imHintergrundBegonnen,
            bornAtBoundaries: sourceBoundaries()
        )
        publishOwnTransferClaim()
        finishBeginning(attemptID: attemptID)
        logDownloadBegun(attemptID: attemptID, pool: pool, networkClass: scheduledNetworkClass)
        armFirstByteDeadlineForNewTask(attemptID: attemptID, allowsCellular: row.allowsCellular)
        return true
    }
}

import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// **Ein Netzwechsel unter einem laufenden Transfer ist kein Scheitern des Titels** (B-719).
///
/// Am Gerät gemessen (2026-08-15, Telekom-5G): 336 ms nachdem WLAN zu einem laufenden
/// Mobilfunk-Transfer dazukam, stand die Zeile auf „Fehlgeschlagen" — obwohl derselbe Titel im
/// neuen Netz sofort wieder ladbar war. Das System kappt die Verbindung beim Pfadwechsel, und die
/// Meldung darüber war von einem echten Transferfehler nicht zu unterscheiden.
///
/// Unterschieden wird jetzt an der **Netz-Epoche**: Sie wird bei jedem echten Klassenwechsel
/// erneuert, und jeder Auftrag trägt die seiner Entstehung. Ein Zeitfenster wäre geraten gewesen.
struct DownloadNetworkSwitchRequeueTests {

    /// Wechselt das Netz und stirbt der Transfer daran, wartet die Zeile wieder — statt zu scheitern.
    @Test func netzwechselReihtWiederEinStattZuScheitern() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await harness.startCellularDownload(on: .expensive)
        // Der Pfadwechsel: erst danach meldet das System den gekappten Transfer.
        await harness.coordinator.networkClassChanged(.unrestricted)
        harness.transport.emit(
            .transferFailed(attemptID: attempt, reason: .networkUnavailable)
        )

        // Gewartet wird auf das **Ende dieses Versuchs**, nicht auf einen festen Zielzustand: Im
        // neuen Netz ist die Zeile sofort wieder auswählbar, der Scheduler greift also direkt zu.
        // „Steht auf `queued`" wäre ein Rennen gegen den eigenen Erfolg — genau daran ist die erste
        // Fassung dieses Tests gescheitert, weil sie die Zeile schon in `preparing` vorfand.
        await waitUntil("Der gekappte Versuch ist beendet") {
            guard let snapshot = try? await harness.snapshot(row.id) else { return false }
            return snapshot.status != .downloading || snapshot.currentAttemptID != attempt
        }
        let requeued = try #require(try await harness.snapshot(row.id))
        #expect(
            requeued.status != .failed,
            "Ein Netzwechsel darf den Titel nicht als gescheitert zurücklassen."
        )
        #expect(requeued.failureReason == nil, "Ein Netzwechsel ist kein Fehlgrund des Titels.")
        // **Ohne die WLAN-Wartemarke**: Sie gehört zu einem Download, der im Mobilfunk nicht
        // weiterkommt. Hier ist gerade ein anderes Netz dazugekommen — die Marke würde die Zeile
        // ausbremsen, statt sie loslaufen zu lassen.
        #expect(requeued.cellularStalled == false)
    }

    /// **Die wichtigere Richtung:** Ohne Netzwechsel bleibt ein Fehlschlag ein Fehlschlag.
    ///
    /// Sonst würde aus einem echten Defekt — ein Titel, den der Anbieter nicht mehr ausliefert —
    /// eine endlose Wiederholung, und die Nutzerin sähe nie, dass etwas nicht geht.
    @Test func ohneNetzwechselBleibtDerFehlschlagEinFehler() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await harness.startCellularDownload(on: .unrestricted)
        harness.transport.emit(
            .transferFailed(attemptID: attempt, reason: .networkUnavailable)
        )

        await waitUntil("Zeile scheitert sichtbar") {
            (try? await harness.snapshot(row.id))?.status == .failed
        }
        let failed = try #require(try await harness.snapshot(row.id))
        #expect(failed.status == .failed)
        #expect(failed.failureReason == .networkUnavailable)
    }

    /// **Auch aus `preempting` darf der Netzwechsel die Zeile befreien**.
    ///
    /// Wechselt das Netz in eine teure Lage, schreibt der Scheduler im selben Moment eine
    /// Verdrängung. Trifft die Meldung des gekappten Transfers danach ein, steht die Zeile schon
    /// auf `preempting` — und dieses Ereignis ist dann ihr einziges terminales. Ohne die Kante
    /// prallte es ab, die Zeile bliebe angehalten und hielte den einen Transfer-Platz.
    @Test func derNetzwechselBefreitAuchEineBereitsVerdraengteZeile() {
        let attempt = UUID()
        let outcome = DownloadTransition.outcome(
            from: .preempting,
            currentAttemptID: attempt,
            event: .networkClassChangedMidTransfer(attemptID: attempt)
        )
        guard case let .accepted(value) = outcome else {
            Issue.record("Aus `preempting` abgewiesen — die Zeile bliebe angehalten.")
            return
        }
        #expect(value.nextStatus == .queued)
        #expect(value.failureReason == nil)
        // Der Versuch wird freigegeben — sonst hielte die Zeile den Platz weiter.
        #expect(value.attemptAction == .clear)
    }

    /// **Ein Wechsel WÄHREND der Auftragserzeugung darf nicht verlorengehen**.
    ///
    /// `begin` gibt den Aktor frei. Wechselt das Netz in diesem Fenster und kehrt danach zurück,
    /// sah die Zeile hinterher aus, als wäre sie im aktuellen Netz geboren — der Beweis für den
    /// Wechsel war gelöscht, und ein Pfadwechsel-Fehler landete wieder als endgültiges Scheitern
    /// in der Anzeige. Die Epoche wird deshalb VOR der Erzeugung erfasst.
    @Test func einWechselWaehrendDerAuftragserzeugungBleibtErhalten() async throws {
        let harness = try DownloadHarness()
        let gate = TestSignal()
        // Das Tor VOR der Auftragserzeugung: Steht die Pipeline hier, ist die Epoche bereits
        // erfasst — genau das Fenster, um das es geht.
        await harness.transport.setBeginCreationGate(gate)
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await harness.enqueue(allowsCellular: true)
        await harness.coordinator.networkClassChanged(.expensive)
        let scheduling = Task { await harness.coordinator.schedulePass() }
        await waitUntil("Die Pipeline steht vor der Auftragserzeugung") {
            await harness.transport.isWaitingBeforeTaskCreation
        }

        // Im offenen Fenster wechselt das Netz — und kehrt zurück, bevor die Gültigkeitsprüfung
        // läuft. Ohne die Klammer bliebe von diesem Wechsel nichts übrig.
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.coordinator.networkClassChanged(.expensive)
        await gate.open()
        await scheduling.value

        var attemptID: UUID?
        await waitUntil("Download startet") {
            guard let snapshot = try? await harness.snapshot(row.id),
                  snapshot.status == .downloading else { return false }
            attemptID = snapshot.currentAttemptID
            return true
        }
        let attempt = try #require(attemptID)
        harness.transport.emit(
            .transferFailed(attemptID: attempt, reason: .networkUnavailable)
        )

        await waitUntil("Der gekappte Versuch ist beendet") {
            guard let snapshot = try? await harness.snapshot(row.id) else { return false }
            return snapshot.status != .downloading || snapshot.currentAttemptID != attempt
        }
        let after = try #require(try await harness.snapshot(row.id))
        #expect(
            after.status != .failed,
            "Der Wechsel im Erzeugungsfenster wurde verschluckt — die Zeile scheitert endgültig."
        )
    }

    /// Ein Grund, der im neuen Netz derselbe bliebe, wird auch nach einem Wechsel nicht wiederholt.
    ///
    /// Ein defektes Format ist kein Transportproblem — es erneut zu laden hieße, dieselbe Antwort
    /// noch einmal einzuholen.
    @Test func einNichtTransportFehlerWiederholtSichAuchNachWechselNicht() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await harness.startCellularDownload(on: .expensive)
        await harness.coordinator.networkClassChanged(.unrestricted)
        harness.transport.emit(
            .transferFailed(attemptID: attempt, reason: .unsupportedFormat)
        )

        await waitUntil("Zeile scheitert sichtbar") {
            (try? await harness.snapshot(row.id))?.status == .failed
        }
        #expect(try await harness.snapshot(row.id)?.failureReason == .unsupportedFormat)
    }

    /// **Die bewusst hingenommene Grenze: höchstens ein Zweitversuch** (ADR 0004, B-719).
    ///
    /// Wann Bytes wirklich empfangen wurden, ist nicht beobachtbar — eine vor dem Wechsel
    /// gepufferte Fortschrittsmeldung kann danach verarbeitet werden. Die Geburts-Epoche wird
    /// deshalb NICHT bei Fortschritt nachgezogen; ein Auftrag, der den Wechsel überlebt und später
    /// aus anderem Grund abbricht, wird einmal neu versucht. Der Preis ist gering, weil ohnehin von
    /// null geladen wird — und er ist gedeckelt: Der Neustart entsteht in der aktuellen Epoche, ein
    /// zweites Scheitern ohne weiteren Wechsel endet regulär im Fehler. Genau das prüft dieser Test.
    @Test func nachEinemUeberlebtenWechselWirdHoechstensEinmalNeuVersucht() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await harness.startCellularDownload(on: .expensive)
        await harness.coordinator.networkClassChanged(.unrestricted)
        harness.transport.emit(.transferFailed(attemptID: attempt, reason: .timedOut))

        // Erster Ausgang: wiedereingereiht, weil die Epoche abweicht.
        await waitUntil("Der erste Versuch ist beendet") {
            guard let snapshot = try? await harness.snapshot(row.id) else { return false }
            return snapshot.status != .downloading || snapshot.currentAttemptID != attempt
        }
        #expect(try await harness.snapshot(row.id)?.status != .failed)

        // Der Neustart entsteht in der jetzigen Epoche. Scheitert er ohne weiteren Wechsel, ist es
        // ein gewöhnlicher Fehler — sonst entstünde die Schleife, die der Deckel verhindert.
        var zweiter: UUID?
        await waitUntil("Der zweite Versuch läuft") {
            guard let snapshot = try? await harness.snapshot(row.id),
                  snapshot.status == .downloading, snapshot.currentAttemptID != attempt
            else { return false }
            zweiter = snapshot.currentAttemptID
            return true
        }
        let zweiterVersuch = try #require(zweiter)
        harness.transport.emit(.transferFailed(attemptID: zweiterVersuch, reason: .timedOut))
        await waitUntil("Zeile scheitert sichtbar") {
            (try? await harness.snapshot(row.id))?.status == .failed
        }
        #expect(try await harness.snapshot(row.id)?.failureReason == .timedOut)
    }

    /// **Kommt der Fehler VOR der Netzmeldung, holt die Netzmeldung die Entscheidung nach**
    /// (Signalordnung).
    ///
    /// Die beiden Meldungen laufen über unabhängige Kanäle; ihre Reihenfolge ist nicht zugesichert.
    /// Trifft der Fehler zuerst ein, kennt die Einordnung die neue Netzlage noch nicht und verbucht
    /// gewöhnlich — die Zeile stünde auf `failed`, obwohl sie eine Sekunde später wieder laufen
    /// könnte. Der Merker lässt die zweite Meldung korrigieren: Wer zuletzt kommt, weiß beides.
    @Test func dieNetzmeldungHoltDasWiedereinreihenNach() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await harness.startCellularDownload(on: .expensive)
        // Umgekehrte Reihenfolge: erst der gekappte Transfer, dann die Pfadmeldung.
        harness.transport.emit(.transferFailed(attemptID: attempt, reason: .networkUnavailable))
        await waitUntil("Zunächst als Fehler verbucht") {
            (try? await harness.snapshot(row.id))?.status == .failed
        }

        await harness.coordinator.networkClassChanged(.unrestricted)

        await waitUntil("Die Netzmeldung korrigiert das Scheitern") {
            (try? await harness.snapshot(row.id))?.status != .failed
        }
        let korrigiert = try #require(try await harness.snapshot(row.id))
        #expect(korrigiert.status != .failed)
        #expect(korrigiert.failureReason == nil)
    }

    /// **Zwei Opfer desselben Wechsels, und beide müssen zurück**.
    ///
    /// Scheitert eine Zeile vor der Pfadmeldung, gibt ihr Ausgang den Platz frei und stößt den
    /// nächsten Start an — der in derselben Epoche ebenso scheitern kann. Ein einzelner Merker
    /// hielte nur den zweiten Fall; die erste Zeile bliebe fälschlich gescheitert zurück.
    @Test func beideVorDerPfadmeldungGescheitertenZeilenKehrenZurueck() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (ersteZeile, ersterVersuch) = try await harness.startCellularDownload(on: .expensive)
        harness.transport.emit(
            .transferFailed(attemptID: ersterVersuch, reason: .networkUnavailable)
        )
        await waitUntil("Die erste Zeile scheitert") {
            (try? await harness.snapshot(ersteZeile.id))?.status == .failed
        }

        // Der freie Platz lässt die zweite Zeile starten — noch in derselben Netz-Epoche.
        let zweiteZeile = try await harness.enqueue(streamID: "movie-2", allowsCellular: true)
        await harness.coordinator.schedulePass()
        var zweiterVersuch: UUID?
        await waitUntil("Die zweite Zeile läuft") {
            guard let snapshot = try? await harness.snapshot(zweiteZeile.id),
                  snapshot.status == .downloading else { return false }
            zweiterVersuch = snapshot.currentAttemptID
            return true
        }
        harness.transport.emit(
            .transferFailed(attemptID: try #require(zweiterVersuch), reason: .networkUnavailable)
        )
        await waitUntil("Die zweite Zeile scheitert") {
            (try? await harness.snapshot(zweiteZeile.id))?.status == .failed
        }

        // Erst jetzt die verspätete Pfadmeldung — sie muss BEIDE zurückholen.
        await harness.coordinator.networkClassChanged(.unrestricted)
        await waitUntil("Beide Zeilen sind zurück") {
            let a = (try? await harness.snapshot(ersteZeile.id))?.status
            let b = (try? await harness.snapshot(zweiteZeile.id))?.status
            return a != .failed && b != .failed
        }
        #expect(try await harness.snapshot(ersteZeile.id)?.status != .failed)
        #expect(try await harness.snapshot(zweiteZeile.id)?.status != .failed)
    }

    /// **Ein gewöhnlicher Fehler darf nicht auf den nächsten Netzwechsel warten**.
    ///
    /// Der Merker behauptet „zu diesem Fehler ist eine Wechselmeldung unterwegs". Bliebe er ohne
    /// Verfall stehen, fände ihn der nächste Wechsel — auch Stunden später — mit derselben Epoche
    /// vor und ließe eine längst gescheiterte Zeile unvermittelt wieder anlaufen. Eine Pfadmeldung
    /// ohne Klassenwechsel widerlegt ihn.
    @Test func einGewoehnlicherFehlerUeberlebtDieNaechstePfadmeldungNicht() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await harness.startCellularDownload(on: .unrestricted)
        harness.transport.emit(.transferFailed(attemptID: attempt, reason: .timedOut))
        await waitUntil("Zeile scheitert sichtbar") {
            (try? await harness.snapshot(row.id))?.status == .failed
        }
        // **Erst wenn der Merker steht, ist der Fehler fertig verarbeitet** (B-887). Die Zeile steht
        // schon auf `failed`, sobald die Registry geschrieben hat; den Merker legt der Koordinator
        // erst danach an, hinter einem Wartepunkt. Melden die Pfadmeldungen unten in dieser Lücke,
        // findet die gleichklassige nichts zu widerlegen, und der Wechsel löst die Zeile als
        // „während des Schreibens rotiert" ein. Belegt mit niedrig priorisiertem Koordinator:
        // 90 von 300 Läufen trafen die Lücke. Der Test meint die Reihenfolge danach.
        await waitUntil("Der Merker steht") {
            await harness.coordinator.pendingFailureRequeues[row.id] != nil
        }

        // Dieselbe Klasse noch einmal gemeldet: kein Wechsel, also kein Partner für den Fehler.
        await harness.coordinator.networkClassChanged(.unrestricted)
        // Erst danach ein echter Wechsel — er darf die alte Zeile nicht mehr wiederbeleben.
        await harness.coordinator.networkClassChanged(.expensive)

        try? await Task.sleep(for: .milliseconds(200))
        #expect(
            try await harness.snapshot(row.id)?.status == .failed,
            "Ein späterer, unbeteiligter Netzwechsel darf keine gescheiterte Zeile neu starten."
        )
    }

    /// Die Korrektur greift **nur** aus `failed` — jeder andere Zustand hat die Meldung bereits
    /// richtig eingeordnet oder trägt eine ausdrückliche Nutzerabsicht.
    ///
    /// Zusammen mit dem Verfall des Merkers an der Schreibtür ist das die Doppelsicherung gegen die
    /// gefährlichste Nebenwirkung: eine Zeile wiederzubeleben, die die Nutzerin gerade abgebrochen
    /// oder entfernt hat.
    @Test func dieKorrekturBelebtNurEineGescheiterteZeile() {
        for status in DownloadStatus.allCases where status != .failed {
            let outcome = DownloadTransition.outcome(
                from: status, currentAttemptID: nil, event: .failureSupersededByNetworkChange
            )
            guard case .rejected = outcome else {
                Issue.record("\(status): Die Korrektur darf hier nichts bewirken.")
                continue
            }
        }
    }

    /// **Die Klasse statt des Einzelfalls** (B-719).
    ///
    /// `networkClassChangedMidTransfer` ersetzt `transferFailed` auf demselben Zustellweg. Es muss
    /// deshalb in **exakt denselben** Zuständen ankommen — jede vergessene Zelle weist das einzige
    /// terminale Ereignis ab, `handleTransferFailed` kehrt vor `clearActiveAttempt` zurück, und ein
    /// toter Auftrag hält den einen Transfer-Platz. Genau so wurden nacheinander `preempting`,
    /// `preparing` und `cancelling` gefunden.
    ///
    /// Die Prüfung läuft über `DownloadStatus.allCases` und **belegt** die Gleichheit, statt sie
    /// aufzuzählen — sie deckt damit auch die Zustände ab, die noch niemand gemeldet hat.
    @Test func derNetzwechselKenntGenauDieselbenZustaendeWieDerFehlschlag() {
        let attempt = UUID()
        // `suspended` ist die einzige bewusste Abweichung (B-859): Eine wartende Zeile führt keinen
        // Auftrag, unter dem das Netz wechseln könnte — der Wechsel prallt dort ab, während der
        // späte Fehlschlag sie beendet. Die Abweisung hat ihren eigenen Test.
        for status in DownloadStatus.allCases where status != .suspended {
            let failure = DownloadTransition.outcome(
                from: status, currentAttemptID: attempt,
                event: .transferFailed(attemptID: attempt, reason: .transferFailed)
            )
            let switched = DownloadTransition.outcome(
                from: status, currentAttemptID: attempt,
                event: .networkClassChangedMidTransfer(attemptID: attempt)
            )
            switch (failure, switched) {
            case let (.accepted, .accepted(value)):
                #expect(
                    value.nextStatus != .failed,
                    "\(status): Ein Netzwechsel darf den Titel nie endgültig scheitern lassen."
                )
                #expect(
                    value.attemptAction == .clear,
                    "\(status): Der Versuch muss frei werden, sonst bleibt der Platz belegt."
                )
            case (.rejected, .rejected):
                continue
            default:
                Issue.record(
                    "\(status): Fehlschlag und Netzwechsel-Ersatz weichen im Annahmebereich ab."
                )
            }
        }
    }
}

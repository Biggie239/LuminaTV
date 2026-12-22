import Foundation
import IPTVModels

/// Die Übergangstabelle als reine Rechnung — ohne Speicher, ohne Dateisystem, ohne Nebenwirkung.
///
/// Vollständig im Plan zu B-624 beschrieben.
public enum DownloadTransition {

    /// **Welche Dateien in diesem Zustand auf der Platte liegen dürfen, ohne dass jemand lügt.**
    ///
    /// Die einzige Wahrheit über Dateizugehörigkeit: Sowohl der Kehraus beim Start als auch die
    /// Löschaufträge der Übergänge leiten sich allein hieraus ab. Aufräumen ist damit ein
    /// Ergebnis, keine Erinnerungsleistung der Aufrufstelle.
    ///
    /// Eine Menge statt eines einzelnen Werts, weil `finishing` genau das ist, wonach ein
    /// laufendes Verschieben aussieht: Die Zwischenablage-Datei existiert noch, die Enddatei
    /// vielleicht schon. Beide zuzulassen ist keine Aufweichung — es ist die einzige Beschreibung,
    /// unter der ein Absturz mitten im Verschieben nicht einen fertigen Film wegwirft.
    ///
    /// Dass auch `preparing` und `downloading` die Zwischenablage führen dürfen, schließt dasselbe
    /// Fenster eine Stufe früher: Der Adapter übernimmt die Systemdatei synchron, und stirbt der
    /// Prozess vor dem Vermerk, ist diese Datei der Beweis, dass der Transfer fertig wurde.
    ///
    /// `interrupted` führt sie aus demselben Grund weiter, obwohl kein Auftrag mehr läuft: Die
    /// Meldung über eine bereits übernommene Datei kann den Startabgleich überholen. `queued`
    /// darf sie ebenfalls führen, solange dort noch die Kennung eines automatisch fortsetzbaren
    /// Startfensters steht. `suspended` führt sie, weil die Kennung dort den Fortsetzungsblock
    /// trägt und ein Kaltstart noch eine fertig gewordene Datei vorfinden kann (B-859). Ohne diese beiden ruhenden Ausnahmen löschte der Kehraus den Beweis
    /// noch im selben Startlauf.
    public static func legalArtifacts(in status: DownloadStatus) -> Set<DownloadArtifact> {
        switch status {
        case .failed, .cancelled: []
        case .queued, .preparing, .downloading, .interrupted, .preempting, .suspended, .cancelling,
             .removing:
            [.staged]
        case .finishing: [.staged, .stored]
        case .completed: [.stored]
        }
    }

    /// Darf dieser Zustand eine Versuchskennung führen?
    ///
    /// **Abgeleitet, nicht gepflegt:** Genau die Zustände, in denen die aktuelle Kennung noch ein
    /// Ziel für eine Meldung sein kann. `queued` gehört nach einem Startabgleich vorübergehend dazu.
    /// Prägt der Scheduler einen Ersatz, wird die alte Kennung atomar als Altversuch archiviert;
    /// ihre weitere Lebensdauer steht deshalb nicht unter einer flüchtigen Ereignisstrom-Grenze.
    public static func carriesAttempt(_ status: DownloadStatus) -> Bool {
        switch status {
        case .completed, .failed, .cancelled: false
        case .queued, .preparing, .downloading, .interrupted, .preempting, .suspended, .cancelling,
             .removing, .finishing:
            true
        }
    }

    /// Der einzige Ort, an dem entschieden wird, ob eine Zustandsänderung stattfindet.
    ///
    /// Prüft in dieser Reihenfolge: Gehört das Ereignis zum aktuellen Versuch? Ist der Übergang
    /// in diesem Zustand vorgesehen? Erst danach entsteht ein Ergebnis.
    public static func outcome(
        from status: DownloadStatus,
        currentAttemptID: UUID?,
        event: DownloadEvent
    ) -> DownloadTransitionResult {
        if let eventAttemptID = event.attemptID, eventAttemptID != currentAttemptID {
            return .rejected(.staleAttempt)
        }
        guard let target = target(from: status, event: event) else {
            return .rejected(.notApplicable)
        }
        return .accepted(outcome(
            from: status, currentAttemptID: currentAttemptID, target: target
        ))
    }

    /// Das Ziel eines Übergangs.
    private struct Target {
        let status: DownloadStatus
        let failureReason: DownloadFailureReason?
        let attemptAction: DownloadAttemptAction

        init(_ status: DownloadStatus, _ failureReason: DownloadFailureReason? = nil,
             _ attemptAction: DownloadAttemptAction) {
            self.status = status
            self.failureReason = failureReason
            self.attemptAction = attemptAction
        }
    }

    // Die Tabelle ist absichtlich EINE Verzweigung: Sie ist die Spezifikation, und jede
    // Aufteilung würde sie wieder über mehrere Stellen verteilen — genau das war der Fehler des
    // Vorgängerentwurfs. `nil` heißt: In diesem Zustand ist dieses Ereignis nicht vorgesehen.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func target(from status: DownloadStatus, event: DownloadEvent) -> Target? {
        switch (status, event) {
        // Warteschlange → Vorbereitung
        case let (.queued, .claimed(attemptID)):
            return Target(.preparing, nil, .archiveAndMint(attemptID))
        case (.queued, .sourceUnavailable):
            // Eine beim Startabgleich gehaltene Kennung darf auch dann nicht verschwinden, wenn
            // die Quelle inzwischen fehlt: Ihre fertige Datei braucht die Quelle nicht mehr.
            return Target(.failed, .sourceUnavailable, .archiveAndClear)
        case (.queued, .fileStaged(_, _)):
            // Der Abschluss eines Versuchs, dessen Auftrag beim Startabgleich schon fehlte. Die
            // Zeile hält seine Kennung nur für genau dieses nachgereichte Beweisstück.
            return Target(.finishing, nil, .keep)
        case (.queued, .taskCancelled(_)),
             (.queued, .transferFailed(_, _)):
            // Kein Abschlussbeweis: Die beiden Startfenster sollen automatisch weiterlaufen.
            // Die alte Kennung ist damit verbraucht; der Scheduler darf anschließend neu prägen.
            return Target(.queued, nil, .clear)
        case (.queued, .cellularStallConfirmed(_)):
            // Dasselbe terminale Ende, zusätzlich mit der vom Ereignis gesetzten WLAN-Marke.
            return Target(.queued, nil, .clear)
        case (.queued, .reconciledTaskAlive(_)):
            // Ein zweiter Start kann den zuvor fehlenden Auftrag doch noch vorfinden. Ihn zu
            // adoptieren verhindert zwei parallele Übertragungen desselben Titels.
            return Target(.downloading, nil, .keep)
        case (.queued, .cellularStallSuperseded),
             (.preempting, .cellularStallSuperseded):
            // **Selbstübergang, er nimmt nur die Marke zurück** (B-686, ADR 0004): Die
            // Zurückstellung stammt aus einer Netz-Epoche, die beim Schreiben schon vorbei war.
            // Muster wie `startWillUseSynthesizedAddress` — kein Zustandswechsel, nur eine
            // Tatsache an der Zeile.
            //
            // **Beide Zustände, weil die Korrektur mit dem terminalen Ereignis wettläuft:** Kommt
            // sie vor `taskCancelled`, steht die Zeile noch in `preempting`; kommt sie danach,
            // bereits in `queued`. Ihr Ergebnis ist in beiden Fällen dasselbe, und genau deshalb
            // braucht sie keine Reihenfolge-Zusage.
            //
            // **`.keep` und nicht `.clear`:** In `preempting` lebt der Versuch noch, sein Abbruch
            // ist unterwegs; ihm hier die Kennung zu nehmen zerstörte das Ziel seines terminalen
            // Ereignisses. In `queued` kann seit B-641 noch die Kennung eines Startabgleichs
            // stehen, und auch sie darf eine Epochenkorrektur nicht verwerfen.
            //
            // Jeder andere Zustand weist das Ereignis ab, und das ist die Sicherung: Sobald die
            // Zeile das Warten verlässt, löscht die Nachbedingung die Marke selbst — eine später
            // eintreffende Korrektur könnte dann nur noch eine frisch verdiente Marke treffen.
            return Target(status, nil, .keep)

        // Vorbereitung
        case (.preparing, .taskStarted(_, _)):
            return Target(.downloading, nil, .keep)
        case let (.preparing, .transferFailed(_, reason)):
            return Target(.failed, reason, .clear)
        case (.preparing, .reconciledTaskAlive(_)):
            // Adoption: Der Prozess starb zwischen `resume` und dem Vermerk.
            return Target(.downloading, nil, .keep)
        case (.preparing, .fileStaged(_, _)):
            // Der Transfer war schon fertig, bevor sein Start vermerkt werden konnte. Die
            // übernommene Datei ist der Beweis dafür; sie zu verwerfen hieße, eine vollständige
            // Übertragung wegen eines fehlenden Vermerks zu wiederholen.
            return Target(.finishing, nil, .keep)
        case (.preparing, .reconciledTaskMissing(_)):
            return Target(.queued, nil, .keep)
        case (.preparing, .startWillUseSynthesizedAddress(_)):
            // Selbstübergang: Er ändert keinen Zustand, sondern hält eine Tatsache über den
            // kommenden Systemauftrag fest — dauerhaft, weil ein Kaltstart sie sonst verlöre.
            return Target(.preparing, nil, .keep)
        case (.preparing, .cellularStallConfirmed(_)):
            // Der Heilversuch ist gescheitert, **bevor** ein Systemauftrag entstand (B-676 PR B):
            // an der Vorauflösung, an der Adressform oder an der Synthese. Es gibt nichts
            // abzubrechen — die Zeile geht direkt ins sichtbare Warten zurück und gibt ihren
            // Versuch frei. Kein Scheitern: Im WLAN läuft sie von selbst weiter.
            return Target(.queued, nil, .clear)
        case (.preparing, .preemptionRequested(_)):
            return Target(.preempting, nil, .keep)
        case (.preparing, .firstByteDeadlineExpired(_, _)):
            // **Das Geschwister der Zeile darüber, und aus demselben Grund** (B-676):
            // Die Frist wird mit dem Systemauftrag scharf, der Startvermerk kommt
            // erst danach. Wird die App in diesem Fenster suspendiert, läuft sie beim Fortsetzen
            // sofort ab und findet die Zeile noch in `preparing` vor. Ohne diese Zeile prallte sie
            // ab, die Einmal-Frist wäre verbraucht, und ein Null-Byte-Transfer hinge bis zur
            // 24-Stunden-Grenze — genau der Zustand, den sie verhindern soll.
            return Target(.preempting, nil, .keep)

        // Übertragung
        case (.downloading, .progressed(_, _, _)):
            return Target(.downloading, nil, .keep)
        case (.downloading, .taskStarted(_, _)):
            // **Idempotent, und nur scheinbar überflüssig** (B-676):
            // Läuft die Erste-Byte-Frist im Fenster zwischen Auftragserzeugung und Vermerk ab und
            // nimmt ihre Zurückstellung anschließend zurück — weil doch Bytes kamen —, steht die
            // Zeile bereits auf `downloading`, wenn der Vermerk endlich eintrifft. Ihn abzuweisen
            // hieße, den Vermerk als „die Zeile ist weitergezogen" zu lesen und den gesunden
            // Auftrag abzubrechen. Die Versuchsprüfung der Tür trägt das: Nur diese eine Pipeline
            // schreibt `taskStarted`, und sie schreibt es für genau ihren Versuch.
            return Target(.downloading, nil, .keep)
        case (.downloading, .fileStaged(_, _)):
            return Target(.finishing, nil, .keep)
        case let (.downloading, .transferFailed(_, reason)):
            return Target(.failed, reason, .clear)
        // Die nachgereichte Korrektur aus der Signalordnung (B-719): Der Fehlgrund fällt, die
        // Zeile wartet wieder. Nur aus `failed` — jeder andere Zustand hat die Meldung entweder
        // schon richtig eingeordnet oder ist eine ausdrückliche Nutzerabsicht.
        case (.failed, .failureSupersededByNetworkChange):
            return Target(.queued, nil, .clear)
        case (.preparing, .preempted(_)),
             (.downloading, .preempted(_)):
            return Target(.queued, nil, .clear)
        // **Der Netzwechsel erbt den Annahmebereich des Fehlschlags** (B-719).
        //
        // Er ERSETZT `transferFailed` auf demselben Zustellweg (`handleTransferFailed` leitet um),
        // muss also in exakt denselben Zuständen ankommen. Eine eigene Zellenliste lief dem lange
        // hinterher — `preempting`, `preparing`, `cancelling` fehlten nacheinander,
        // und jede Lücke wies das einzige terminale Ereignis ab: Die Zeile behielt ihren
        // Versuch und hielt den einen Transfer-Platz, bis jemand die App neu startete.
        //
        // Deshalb wird hier delegiert statt aufgezählt. Der Unterschied ist genau einer: Wo der
        // Fehlschlag den Titel endgültig beendet, wartet der Netzwechsel wieder — im neuen Netz ist
        // derselbe Titel sofort ladbar. Alles andere erbt er unverändert, auch die Abweisung in
        // Zuständen, die der Fehlschlag nicht kennt.
        //
        // Der Grund im delegierten Ereignis ist ein Platzhalter: Er wird ausschließlich für
        // `.failed`-Ziele gelesen, und genau die schreibt diese Regel um.
        case (.suspended, .networkClassChangedMidTransfer(_)):
            // **Vor der Delegation, die sonst greifen würde:** Unter einer wartenden Zeile wechselt
            // kein Netz, denn sie führt keinen Auftrag. Die Delegation machte daraus über
            // `(.suspended, .transferFailed)` eine Rückkehr in die Warteschlange — ein stiller
            // Neustart, der die Zeile ohne „Jetzt fortsetzen" wieder laufen ließe.
            return nil
        case let (status, .networkClassChangedMidTransfer(attemptID)):
            guard let base = target(
                from: status,
                event: .transferFailed(attemptID: attemptID, reason: .transferFailed)
            ) else { return nil }
            return base.status == .failed ? Target(.queued, nil, .clear) : base
        case (.downloading, .preemptionRequested(_)):
            return Target(.preempting, nil, .keep)
        case (.downloading, .firstByteDeadlineExpired(_, _)):
            // **Nur aus `downloading`.** Die Überwachung wird mit dem Startvermerk scharf und mit
            // der ersten Fortschrittsmeldung gelöscht; läuft sie trotzdem in einem anderen Zustand
            // ab — etwa weil im selben Moment abgebrochen oder gelöscht wurde —, prallt sie hier
            // ab, statt einen fremden Übergang zu erzwingen.
            return Target(.preempting, nil, .keep)
        case (.downloading, .cellularStallConfirmed(_)):
            // Der synthetisierte Versuch ist auf der Leitung gescheitert (B-676 PR B). Er endet
            // nicht als Fehler, sondern im sichtbaren Warten: Im WLAN läuft derselbe Download.
            // Welche Gründe so behandelt werden, entscheidet `DownloadPolicy` — hier steht nur,
            // dass der Weg existiert.
            return Target(.queued, nil, .clear)
        case (.downloading, .reconciledTaskMissing(_)):
            // **`.keep`, und das ist der ganze Punkt.** Der Auftrag fehlt in der Momentaufnahme —
            // das belegt aber nicht, dass er abriss: Ein fertiger Transfer verlässt die Liste,
            // bevor seine Abschlussmeldung zugestellt ist. Die Kennung freizugeben hieße, das Ziel
            // dieser Meldung zu zerstören und die fertige Datei anschließend als herrenlos zu
            // löschen. Der Zustand behauptet deshalb nur die Unterbrechung, nicht das Scheitern.
            return Target(.interrupted, .transferInterrupted, .keep)

        // Unterbrochen: Der Beweis steht noch aus, die Kennung wird gehalten.
        case (.interrupted, .fileStaged(_, _)):
            // Die Selbstheilung. Die übernommene Datei ist der nachgereichte Beweis, dass der
            // Transfer fertig wurde — dieselbe tragende Regel wie überall sonst, nur zeitversetzt.
            return Target(.finishing, nil, .keep)
        case let (.interrupted, .transferFailed(_, reason)):
            // Der nachgereichte Beweis fällt auch andersherum aus: Dann ist das Scheitern belegt.
            return Target(.failed, reason, .clear)
        case (.interrupted, .cellularStallConfirmed(_)):
            // **Der nachgereichte Beweis, nur anders beurteilt** (B-676 PR B): Nach
            // einem Kaltstart hält `interrupted` die Kennung, weil der Beweis aussteht. Trifft er
            // als Scheitern eines synthetisierten Versuchs ein, ist die Zurückstellung die
            // richtige Antwort statt eines Fehlers — die Beweislage ändert das nicht, nur das
            // Urteil. Ohne diese Zeile prallte die Meldung ab und die Zeile bliebe für immer
            // unterbrochen.
            return Target(.queued, nil, .clear)
        case (.interrupted, .taskCancelled(_)):
            return Target(.failed, .transferInterrupted, .clear)

        // Ein Abschluss schlägt den angeforderten Abbruch. Ohne Abschluss gibt erst das
        // Terminalereignis die Versuchskennung und die Zwischenablage frei.
        case (.preempting, .fileStaged(_, _)):
            return Target(.finishing, nil, .keep)
        case (.preempting, .preemptionWithdrawn(_)):
            // Zurück in den Transfer, den nie jemand abgebrochen hat. Sicher ist das allein durch
            // die Reihenfolge „erst persistieren, dann abbrechen": Die Rücknahme geschieht
            // ANSTELLE des Abbruchs, es kann also kein `taskCancelled` von uns unterwegs sein.
            // Jede Meldung, die den Auftrag inzwischen beendet hat, hat die Zeile längst aus
            // `preempting` herausgeführt — die Rücknahme prallt dann an der Tür ab.
            return Target(.downloading, nil, .keep)
        case (.preempting, .taskCancelled(_)):
            return Target(.queued, nil, .clear)
        case (.preempting, .reconciledTaskMissing(_)):
            return Target(.queued, nil, .keep)
        case (.preempting, .transferFailed(_, _)):
            return Target(.queued, nil, .clear)
        case (.preempting, .cellularStallConfirmed(_)):
            // **Der Zwilling der Zeile darüber** (B-676 PR B): Scheitert ein
            // synthetisierter Auftrag, nachdem die Frist `preempting` persistiert hat, aber bevor
            // der bedingte Abbruch ihn findet, ist dieses Ereignis sein einziges terminales. Ohne
            // die Zeile prallte es ab — und die Zeile bliebe für immer angehalten und hielte dabei
            // den einen Transfer-Platz.
            return Target(.queued, nil, .clear)
        case (.cancelling, .fileStaged(_, _)):
            return Target(.finishing, nil, .keep)
        case (.cancelling, .taskCancelled(_)),
             (.cancelling, .reconciledTaskMissing(_)):
            return Target(.cancelled, nil, .clear)
        case (.cancelling, .transferFailed(_, _)),
             (.cancelling, .cellularStallConfirmed(_)):
            // **Der Nutzerabbruch schlägt die Zurückstellung.** Wer abbricht, will nicht warten —
            // und die Zeile hier auf „Wartet auf WLAN" zu setzen, wäre die Umdeutung einer
            // ausdrücklichen Absicht. Die Zeile muss aber ANKOMMEN: Ohne sie wäre das umgeleitete
            // Terminalereignis abgewiesen und die Zeile bliebe in „Wird angehalten" stehen.
            return Target(.cancelled, nil, .clear)

        // **Zugang anderswo genutzt** (B-859).
        //
        // Die Zeile wartet in `suspended` auf die Nutzerin: kein automatischer Neuversuch, denn
        // jeder Anlauf gegen einen fremd belegten Zugang kappt den anderen Nutzer — und uns wieder.
        case (.downloading, .suspensionRequested(_, _)),
             (.preparing, .suspensionRequested(_, _)):
            // Wie die Verdrängung: Der Abbruch ist erst angefordert, die Kennung bleibt bis zum
            // terminalen Ereignis. Der Grund wandert als Nutzlast an die Zeile.
            return Target(.preempting, nil, .keep)
        case (.preparing, .parkedForOwnPlayback(_)):
            // Auftragsloser Start, der wartet statt zu laufen (B-907 PR 3b): Kennung und Block bleiben.
            return Target(.suspended, nil, .keep)
        case (.preempting, .taskSuspended(_, _)),
             (.downloading, .taskSuspended(_, _)):
            // `keep`: Die Kennung trägt den Fortsetzungsblock. Ob die Bytes bleiben, hängt an
            // `resumable` und steht in der Nutzlast.
            return Target(.suspended, nil, .keep)
        case (.cancelling, .taskSuspended(_, _)):
            return Target(.cancelled, nil, .clear)
        case (.removing, .taskSuspended(_, _)):
            return Target(.removing, nil, .clear)
        case (.queued, .taskSuspended(_, _)):
            return Target(.queued, nil, .clear)
        case (.suspended, .transferContended(_, _)):
            // Eine wartende Zeile führt keinen Auftrag mehr, den ein Anbieter kappen könnte. Die
            // Delegation unten übersetzte sie über `(.suspended, .transferFailed)` in einen zweiten
            // Wartezustand, der einer freigegebenen Zeile ihre Freigabe wieder nähme.
            return nil
        case (.preempting, .transferContended(_, _)):
            // **Vor der Delegation, und das ist der Punkt:** Ein Transfer, den der Anbieter kappt,
            // nachdem wir die Zurückstellung gespeichert haben, endet ebenfalls wartend — die
            // Delegation unten ließe ihn nach `queued` laufen und verlöre die Kennung.
            return Target(.suspended, nil, .keep)
        case let (status, .transferContended(attemptID, _)):
            // Erbt den Annahmebereich des Fehlschlags (dieselbe Lehre wie beim Netzwechsel oben):
            // keine eigene Zellenliste. Wo der Fehlschlag die Zeile beenden würde, wartet sie
            // stattdessen; alles andere — Abbruch, Löschen, Abweisung — erbt er unverändert.
            guard let base = target(
                from: status,
                event: .transferFailed(attemptID: attemptID, reason: .transferFailed)
            ) else { return nil }
            return base.status == .failed ? Target(.suspended, nil, .keep) : base
        case (.downloading, .resumeRejected(_)),
             (.preparing, .resumeRejected(_)):
            // Der Fortsetzungsblock war unbrauchbar und es kam kein neues Byte. Zurück in die
            // Warteschlange; der nächste Claim prägt eine neue Kennung und startet frisch.
            return Target(.queued, nil, .clear)
        case (.suspended, .resumeClaimed(_)):
            // **Keine neue Kennung:** Der Fortsetzungsblock ist an sie gebunden.
            return Target(.preparing, nil, .keep)
        case (.suspended, .userRequestedRetry):
            // Die Freigabe („Jetzt fortsetzen"): Der Grund fällt an der Zeile, der Zustand bleibt.
            // Die Registry nimmt diese Absicht vor der Tabelle an (`applyRetry`), die Zelle hält
            // die Tabelle trotzdem vollständig.
            return Target(.suspended, nil, .keep)
        case (.suspended, .userRequestedCancel):
            return Target(.cancelled, nil, .clear)
        case (.suspended, .userRequestedRemove):
            return Target(.removing, nil, .keep)
        case (.suspended, .fileStaged(_, _)):
            // Ein Kaltstart findet die fertige Datei eines Auftrags, der inzwischen doch durchlief.
            return Target(.finishing, nil, .keep)
        case let (.suspended, .transferFailed(_, reason)):
            return Target(.failed, reason, .clear)
        case (.suspended, .sourceUnavailable):
            return Target(.failed, .sourceUnavailable, .clear)
        case (.suspended, .reconciledTaskAlive(_)):
            // Ein Auftrag mit dieser Kennung lebt doch (Adoption, wie in `queued`).
            return Target(.downloading, nil, .keep)

        // Ein Neustart darf einen bestätigten Löschauftrag nicht in einen Abbruch verwandeln.
        // Das Terminalereignis gibt nur seine eigene
        // Kennung frei. Die Zeile bleibt bis zum letzten gehaltenen Ersatz als Löschbarriere
        // bestehen; erst danach darf der Coordinator sie entfernen.
        case (.removing, .fileStaged(_, _)),
             (.removing, .taskCancelled(_)),
             (.removing, .transferFailed(_, _)),
             (.removing, .cellularStallConfirmed(_)),
             (.removing, .reconciledTaskMissing(_)),
             (.removing, .stored(_, _)),
             (.removing, .storeFailed(_, _)):
            return Target(.removing, nil, .clear)

        // Endablage
        case (.finishing, .stored(_, _)):
            return Target(.completed, nil, .clear)
        case let (.finishing, .storeFailed(_, reason)):
            return Target(.failed, reason, .clear)
        case (.finishing, .reconciledStagedFilePresent(_)):
            // Idempotent erneut anstoßen; der Zustand bleibt.
            return Target(.finishing, nil, .keep)
        case (.finishing, .reconciledStagedFileMissing(_)):
            return Target(.failed, .transferInterrupted, .clear)

        // Fertig
        case (.completed, .reconciledStoredFileMissing):
            return Target(.failed, .fileMissing, .clear)

        // Nutzer-Absichten
        case (.queued, .userRequestedCancel),
             (.interrupted, .userRequestedCancel):
            return Target(.cancelled, nil, .clear)
        // **`finishing` fehlt hier bewusst** (B-699): Die Übertragung ist zu diesem
        // Zeitpunkt vollständig, es läuft nur noch das Verschieben in die Endablage. Derselbe Satz,
        // der weiter oben `(cancelling, fileStaged)` begründet — ein Abschluss schlägt den
        // angeforderten Abbruch —, gilt hier erst recht: Der Abbruch käme nach dem Abschluss.
        //
        // Ihn anzunehmen war zudem nicht nur wertlos, sondern schädlich. Trug die Zeile eine
        // Rückfallkette aus einem zweiten fertigen Versuch, verlor der Abbruch deren Kante, ohne
        // den gehaltenen Versuch aufzulösen: Die Zeile zeigte „Abgebrochen", behielt aber eine
        // vollständige Datei, und der nächste Startabgleich vollendete den Download doch — genau
        // die Überraschung, die ein Abbruch ausschließen soll.
        //
        // Der Preis ist bekannt und klein: Während der kurzen Abschlussphase prallt der Knopf ab.
        // Danach steht die Zeile auf `completed` und lässt sich regulär entfernen.
        case (.preparing, .userRequestedCancel),
             (.downloading, .userRequestedCancel),
             (.preempting, .userRequestedCancel):
            return Target(.cancelling, nil, .keep)
        case (.queued, .userRequestedRemove),
             (.preparing, .userRequestedRemove),
             (.downloading, .userRequestedRemove),
             (.interrupted, .userRequestedRemove),
             (.preempting, .userRequestedRemove),
             (.cancelling, .userRequestedRemove),
             (.finishing, .userRequestedRemove),
             (.completed, .userRequestedRemove),
             (.failed, .userRequestedRemove),
             (.cancelled, .userRequestedRemove):
            // Terminale Zeilen nehmen diesen Weg nur mit Alias; sonst löscht die Registry direkt.
            return Target(.removing, nil, .keep)
        case (.failed, .userRequestedRetry), (.cancelled, .userRequestedRetry),
             (.interrupted, .userRequestedRetry):
            // Die Nutzerin verzichtet damit ausdrücklich auf den ausstehenden Beweis; die
            // Zwischenablage geht als Mengendifferenz derselben Regel mit weg.
            return Target(.queued, nil, .clear)

        default:
            return nil
        }
    }
    private static func outcome(
        from status: DownloadStatus, currentAttemptID: UUID?, target: Target
    ) -> DownloadTransitionOutcome {
        return DownloadTransitionOutcome(
            nextStatus: target.status,
            attemptAction: target.attemptAction,
            failureReason: target.failureReason
        )
    }
}

import Foundation
import IPTVModels

/// Der Fortschrittspfad — **der einzige heiße Pfad dieses Aktors.**
///
/// Eigener Dateischnitt nach dem Muster der übrigen `DownloadCoordinator`-Erweiterungen; er hält
/// `DownloadCoordinator.swift` unter der Typgrenze und stellt zugleich alles zusammen, was an
/// dieser einen Empfindlichkeit hängt: die Koaleszenz, die entscheidet, ob überhaupt geschrieben
/// wird, und die Zählung aus B-679 ④, die messen soll, wie oft das geschieht.
///
/// **Die Reihenfolge in `handleProgress` ist die ganze Vorsicht:** zählen, dann koaleszieren, dann
/// erst lesen und schreiben. Alles vor der Koaleszenz muss so billig sein, dass es die Messung
/// nicht selbst verfälscht — es ist genau der Pfad, dessen Kosten B-678 erklären soll.
extension DownloadTransportEvent {
    /// Die Versuchskennung, **wenn dieses Ereignis das letzte seines Versuchs ist.**
    ///
    /// **Absichtlich ohne `default`:** Ein neu hinzukommendes Transportereignis zwingt der
    /// Compiler hier zu einer Einordnung — terminal oder nicht. Ohne diesen Zwang bliebe eine
    /// künftige Endmeldung stillschweigend ohne Schlussbilanz, und genau diese Sorte Lücke hat
    /// diese Serie schon mehrfach gekostet.
    var terminalAttemptID: UUID? {
        switch self {
        case let .fileStaged(attemptID, _),
             let .transferFailed(attemptID, _),
             let .taskCancelled(attemptID),
             let .taskSuspended(attemptID, _),
             let .transferContended(attemptID, _, _),
             let .resumeRejected(attemptID):
            return attemptID
        // Fortschritt ist der Gegenentwurf zu terminal, und der Sitzungsmarker gehört zu keinem
        // einzelnen Versuch.
        case .progressed, .backgroundEventsFinished:
            return nil
        }
    }
}

extension DownloadCoordinator {

    func handleProgress(
        attemptID: UUID, byteCount: Int64, expectedByteCount: Int64?
    ) async {
        // **Das Einzige, was im heißen Pfad vor der Koaleszenz passiert** (B-679 ④): ein
        // Zähler-Inkrement, kein Aktorwechsel, kein Schreibvorgang, kein Protokoll. Eine Zeile je
        // Meldung würde das Stottern aus B-678 mitverursachen statt es zu messen.
        countProgressReport(attemptID: attemptID, byteCount: byteCount)
        // Die Zugangs-Wache (B-859) schärft mit der ersten Meldung; ein Wörterbuchzugriff pro
        // Meldung, der Rest läuft nur einmal je Versuch.
        if contentionWatches[attemptID] == nil {
            armContentionWatch(attemptID: attemptID, baseline: byteCount)
        }
        // **Die Frist erlischt mit der ersten Meldung, nicht mit dem ersten SCHREIBVORGANG**
        // (B-676): Die Koaleszenz darunter verwirft 93 % der Meldungen, und der Beweis „es kommen
        // Bytes an" hängt nicht daran, ob sich ein Schreibvorgang lohnt. Die Entwarnung steht
        // deshalb vor der Koaleszenz — sie kostet einen Wörterbuchzugriff auf einem Wörterbuch,
        // das im Normalbetrieb höchstens einen Eintrag hat.
        //
        // **Schärf-Anlass S1 der Fortschritts-Frist** (B-735 PR 2): Ein Erste-Byte-Griff existiert
        // ausschließlich für `pool == .allowsCellular` und `networkClass == .expensive` — exakt
        // der Zuschnitt, den die Fortschritts-Frist selbst verlangt. `disarmFirstByteDeadline`
        // meldet über ihren Rückgabewert, ob es hier wirklich einen Griff gab; ohne diesen Beleg
        // müsste diese Stelle Pool und Netzklasse selbst nachschlagen. **Die Kosten, die dieser
        // Datei-Kopf mit sechs Funden anmahnt:** pro Meldung höchstens ein Bool-Vergleich
        // auf einem ohnehin ausgeführten `removeValue` plus ein Feldvergleich auf `activeAttempt`
        // — kein Transport-Hop, kein Registry-Zugriff, kein zusätzliches Schedule/Cancel-Paar.
        // Die eigentliche Schärfung läuft genau einmal je Versuch, weil der Frist-Griff nur
        // einmal existiert.
        if disarmFirstByteDeadline(attemptID: attemptID) {
            if let active = activeAttempt, active.id == attemptID {
                await armProgressStallWatch(
                    attemptID: attemptID, pool: active.pool, baseline: byteCount
                )
            }
            // **Derselbe Beleg, zweiter Verwender** (B-739): Dass es hier einen Frist-Griff gab,
            // heißt `pool == .allowsCellular` und `networkClass == .expensive` — also ist gerade
            // bewiesen, dass diese Quelle über den teuren Pfad liefert. Genau daran hängt die
            // Freigabe wartender Nachbarzeilen; Begründung und Grenzen in
            // `DownloadCoordinator+StallRelease`.
            //
            // **Bewusst nicht an `activeAttempt` gebunden.** Der Beweis ist eine Aussage über
            // Netz und Quelle, nicht über den einen belegten Platz: Auch ein gehaltener
            // Altversuch, der noch Bytes liefert, belegt dieselbe Verbindung.
            await noteBytesProvenOnExpensivePath(attemptID: attemptID)
        }
        // **Die Anzeige wird VOR der Schreib-Koaleszenz bedient** (B-678) — sie ist der Grund,
        // warum die Schwelle darunter so grob sein darf. Kein Aktor-Wechsel, kein Registry-Zugriff:
        // Der Empfänger ordnet den Stand selbst über die Versuchskennung zu.
        publishProgress(attemptID: attemptID, byteCount: byteCount)
        guard shouldPersistProgress(attemptID: attemptID, byteCount: byteCount) else { return }
        guard let match = try? await registry.attemptMatch(attemptID: attemptID) else { return }
        if match.role == .retained {
            if match.snapshot.status == .finishing, match.resumeStatus != nil {
                // Der Kandidat wird gerade geprüft, der markierte Ersatz läuft solange weiter.
                // Sein Fortschritt wird erst nach der atomaren Rückkehr wieder geschrieben. Auch
                // ein vorher koalesziertes Delta ist sicher: Die Wiederherstellung hängt allein
                // am Kandidatenfehler, nie an dieser Meldung.
                return
            }
            // Ein wirklich überholter Auftrag darf keinen Fortschritt in die neue Übertragung
            // schreiben. Sein Alias bleibt bis zum terminalen Ausgang adressierbar.
            await transport.cancel(attemptID: attemptID)
            return
        }
        let row = match.snapshot
        let result = await applyAndSettle(
            .progressed(
                attemptID: attemptID, byteCount: byteCount, expectedByteCount: expectedByteCount
            ),
            to: row.id
        )
        guard result?.accepted == true else { return }
        lastPersistedProgress = (attemptID, byteCount)
        recordPersistedProgress(attemptID: attemptID, byteCount: byteCount)
    }

    /// **Die Zählung entsteht hier — und nur hier.**
    ///
    /// Sechs Fehler sind daran gescheitert, den Beginn der Zählung von außen
    /// zu setzen: beim Start, nach `begin`, im Startabgleich, je Zeilenzustand. Jede Platzierung
    /// ließ einen Nachbarfall offen, weil ein Auftrag auf mehr Wegen lebendig wird, als man
    /// aufzählen kann. **Die erste Meldung ist der früheste Zeitpunkt, an dem überhaupt etwas zu
    /// zählen wäre** — früher anzusetzen kann also gar nichts gewinnen, nur danebengehen.
    ///
    /// `startedAtBytes` hält fest, wo der Abschnitt begann. Damit ist die Auskunft „zählt diese
    /// Bilanz von Anfang an?" beobachtet statt behauptet.
    private func countProgressReport(attemptID: UUID, byteCount: Int64) {
        if progressCounters[attemptID] != nil {
            progressCounters[attemptID]?.seen += 1
            return
        }
        // Der Deckel ist das Sicherheitsnetz gegen eine Sammlung, die niemand mehr leert — und er
        // greift nicht still: Ohne die Zeile sähe eine unvollständige Messung aus wie eine
        // vollständige (Muster `EPGImportDiagnostics`).
        guard progressCounters.count < DownloadPolicy.progressCountersLimit else {
            logDownloadProgressCountersOverflow(
                attemptID: attemptID, tracked: progressCounters.count
            )
            return
        }
        progressCounters[attemptID] = DownloadProgressCounters(
            attemptID: attemptID, startedAtBytes: byteCount, seen: 1
        )
    }

    /// Verbucht einen tatsächlich geschriebenen Fortschritt und meldet an der Zählerschwelle.
    ///
    /// Erst **nach** der angenommenen Schreibung: `persisted` behauptet damit nichts, was nicht
    /// dauerhaft gespeichert wurde.
    private func recordPersistedProgress(attemptID: UUID, byteCount: Int64) {
        guard progressCounters[attemptID] != nil else { return }
        progressCounters[attemptID]?.persisted += 1
        progressCounters[attemptID]?.byteCount = byteCount
        guard let counters = progressCounters[attemptID],
              DownloadPolicy.shouldLogProgressDiagnostics(persistedCount: counters.persisted)
        else { return }
        logDownloadProgressCounts(counters, final: false)
    }

    /// Schließt den Abschnitt eines Versuchs ab.
    ///
    /// Gerufen vom terminalen Transportereignis — der letzten Meldung dieses Versuchs — und vom
    /// Startabgleich für Versuche, die kein lebender Auftrag mehr trägt.
    func flushProgressCounters(attemptID: UUID) {
        guard let counters = progressCounters.removeValue(forKey: attemptID) else { return }
        logDownloadProgressCounts(counters, final: true)
    }

    /// Räumt den Anzeige-Stand eines beendeten Versuchs.
    ///
    /// **Bewusst getrennt von der Bilanz darüber**, obwohl beide dieselbe Lebensdauer haben: Die
    /// Bilanz muss VOR der Behandlung des terminalen Ereignisses abschliessen (Begründung dort),
    /// der Anzeige-Stand erst DANACH. Dazwischen liegt der Abschluss, der die exakte Endgrösse
    /// schreibt; wer vorher räumt, lässt den Balken auf den groben Datenbankstand zurückfallen.
    func clearPublishedProgress(attemptID: UUID) {
        if lastPublishedProgress?.attemptID == attemptID { lastPublishedProgress = nil }
        guard let sink = progressSink else { return }
        deliverToSink { sink.clear(attempt: attemptID) }
    }

    /// Schließt die Abschnitte aller Versuche ab, die **kein lebender Auftrag** mehr trägt.
    ///
    /// **Dieser Teil des Startabgleichs bleibt, auch nachdem die Erzeugung dort entfallen ist**:
    /// Endet ein Lauf am erschöpften Schreibpfad, verwirft der Neuaufbau des
    /// Ereignisstroms ungelesene Meldungen — auch ein terminales. Der zugehörige Eintrag bekäme
    /// sonst nie seinen Abschluss und bliebe für immer in der Sammlung stehen.
    func flushProgressCountersOfDeadAttempts(alive: [DownloadSessionPool: Set<UUID>]) {
        let liveAttempts = Set(alive.values.joined())
        for attemptID in progressCounters.keys where !liveAttempts.contains(attemptID) {
            flushProgressCounters(attemptID: attemptID)
            // Hier ist das sofortige Räumen richtig: Diese Versuche sind tot, es kommt kein
            // Abschluss mehr, der eine Endgrösse schreiben könnte.
            clearPublishedProgress(attemptID: attemptID)
        }
    }

    /// Meldet den Stand an die Anzeige — mit eigener, feinerer Schwelle als die Persistenz.
    ///
    /// **Der Empfänger ist optional, und die Vorgabe ist „keiner".** Damit bleibt das Paket ohne
    /// Oberfläche vollständig, und Tests verdrahten nichts, was sie nicht prüfen.
    ///
    /// **Ohne Registry-Zugriff, und das ist der Punkt.** Der Empfänger schlüsselt nach
    /// Versuchskennung; welche Zeile dazu gehört, entscheidet erst der Lesepfad anhand ihres
    /// aktuellen Versuchs. Hier die Zeile aufzulösen wäre genau der Aktor-Wechsel, den die
    /// Koaleszenz vermeidet — und die Doku dieser Datei warnt mit sechs Funden davor, den
    /// heissen Pfad um Bookkeeping zu erweitern.
    private func publishProgress(attemptID: UUID, byteCount: Int64) {
        guard let sink = progressSink else { return }
        // **Nur der laufende Versuch wird überhaupt gemeldet**.
        //
        // Beim Kaltstart können gepufferte Meldungen längst toter Systemaufträge eintreffen —
        // Zombies, deren Abbruch erst danach quittiert wird. Sie in den Anzeige-Speicher zu lassen
        // und ihn dann sortieren zu lassen, welcher Eintrag der wichtige ist, war der Denkfehler
        // hinter drei Fassungen: Der Speicher weiß nicht, welcher Versuch gerade an einer Zeile
        // hängt, und jede Näherung dafür hatte einen Nachbarfall.
        //
        // Hier weiß es der Aktor. Ein Versuch, der nicht der laufende ist, kann ohnehin an keiner
        // Zeile erscheinen — die Vorrangregel der Anzeige verlangt Gleichheit mit deren aktuellem
        // Versuch. Ihn erst gar nicht zu melden kostet also nichts und nimmt dem Speicher jeden
        // Anlass zu verdrängen.
        //
        // Ist noch kein Versuch als laufend vermerkt (die allererste Meldung nach `begin`, oder
        // ein Startabgleich, der noch läuft), wird gemeldet: Ein einzelner Eintrag ist harmlos,
        // und ihn zu unterschlagen ließe den Balken ohne Grund stehen.
        if let laufend = activeAttempt, laufend.id != attemptID { return }
        if let last = lastPublishedProgress, last.attemptID == attemptID {
            guard DownloadPolicy.shouldPublishProgress(
                lastPublished: last.byteCount, current: byteCount
            ) else { return }
        }
        lastPublishedProgress = (attemptID, byteCount)
        deliverToSink { sink.record(bytes: byteCount, forAttempt: attemptID) }
    }

    /// **Eine Kette statt vieler unabhängiger Aufgaben**.
    ///
    /// Melden und Räumen wechseln beide die Isolation. Als je eigene Aufgabe gestartet ist ihre
    /// Reihenfolge nicht zugesichert — und dann können verspätete Meldungen bereits beendeter
    /// Versuche nach dem laufenden eintreffen und ihn im Speicher nach hinten drücken, bis er
    /// verdrängt wird. Der Balken fiele für einen Moment auf den groben Datenbankstand zurück.
    ///
    /// **Zweite Schicht, nicht die einzige.** Diese Kette allein wäre keine belastbare Zusage: Eine
    /// Reihenfolge zwischen zwei Isolationsbereichen ist nicht verlässlich prüfbar — ein Test
    /// dagegen war in drei Läufen grün, obwohl die Zustellung nachweislich ungeordnet war. Die
    /// belastbare Zusage ist die Selbstpflege des Speichers; sie fängt jede ausgefallene Wartung
    /// ab. Die Kette sorgt dafür, dass der Normalfall gar nicht erst in ihre Nähe kommt.
    ///
    /// Die Kette ist kurzlebig: Jedes Glied ist ein Wörterbuchzugriff auf dem Hauptakteur.
    private func deliverToSink(_ operation: @escaping @MainActor () -> Void) {
        let vorherige = sinkDelivery
        sinkDelivery = Task { @MainActor in
            _ = await vorherige?.value
            operation()
        }
    }

    /// Die Koaleszenz entscheidet **vor** jedem Registry-Zugriff — unterhalb des Deltas gibt es
    /// weder Aktor-Wechsel noch Schreibvorgang. Der erste Fortschritt eines Versuchs zählt immer.
    private func shouldPersistProgress(attemptID: UUID, byteCount: Int64) -> Bool {
        guard let last = lastPersistedProgress, last.attemptID == attemptID else { return true }
        return DownloadPolicy.shouldPersistProgress(
            lastWritten: last.byteCount, current: byteCount, isFinal: false
        )
    }

}

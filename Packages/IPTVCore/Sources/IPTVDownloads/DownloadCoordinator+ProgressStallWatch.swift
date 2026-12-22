import Foundation
import IPTVModels

/// Die Fortschritts-Frist auf dem **teuren** Pfad, nach dem ersten Byte (B-735 PR 2).
///
/// **Der Defekt, den sie schließt:** Beim Wechsel WLAN → Mobilfunk wird ein laufender Transfer
/// korrekt nicht verdrängt — er liegt auf einer Sitzung, die weiter übertragen darf. Aber danach
/// schaute niemand mehr hin. Die Erste-Byte-Frist fragt nur „ist je ein Byte angekommen?"; bei
/// vorhandenem Bestand lautet die Antwort „ja" und sie tut nichts mehr. Ein Transfer, der **nach**
/// seinen ersten Bytes verstummt, lief damit in die 24-Stunden-Frist aus B-682, während die Zeile
/// sichtbar auf „Wird geladen" stand.
///
/// **Die eine Formulierung:** Sobald ein Bestand über null bekannt ist — durch die erste
/// Fortschrittsmeldung (S1) oder durch einen Klassenwechsel auf `expensive` mit vorhandenem
/// Bestand (S2) — schärft eine eigene Minute. Bei Ablauf liest der Transport erneut den
/// Byte-Stand: Gewachsene Bytes schärfen mit neuer Basislinie erneut, unveränderte Bytes kehren
/// über dieselbe Tür wie die Erste-Byte-Frist nach `queued` zurück — **ohne** `cellularStalled`,
/// damit die Zeile auf dem teuren Pfad sofort wieder wählbar ist.
///
/// **Geteilt mit `DownloadProgressWatch` aus PR 1** (Basislinie, Griff, Epoche, Token) — kein
/// Feld ist pfadspezifisch. Die **Logik** bleibt bewusst getrennt: PR 1 verdrängt roh und startet
/// neu, dieser Wächter kehrt nach `queued` zurück und lässt den Scheduler regulär neu einreihen.
/// Ein gemeinsamer parametrisierter Motor für zwei fundamental verschiedene Ausgänge wäre das
/// Duplikat, das dieses Projekt schon zweimal auseinanderlaufen ließ — nur an der falschen Stelle
/// zusammengezogen.
///
/// **Eigenes Budget je Netz-Epoche** (Nutzerentscheid 2026-08-20, `progressStallRequeues`): Eine
/// Zeile bekommt in derselben Epoche höchstens eine Rettung durch diesen Wächter. Ohne den Deckel
/// requeued jeder neue Rohversuch nach genau einer Minute erneut — ein zäher, aber nie ganz
/// stummer Mobilfunkpfad drehte sich sonst endlos im Kreis, statt einmal ehrlich zu scheitern.
///
/// **Bewusst angenommene Grenzen, nicht geschlossen:**
/// - Die Zeilen-Eignungsprüfung existiert danach in einer dritten, fast gleichen Fassung neben
///   `stalledRow` (Erste-Byte-Frist) und `pathWatchRow` (PR 1). Sie zusammenzuziehen hieße, beide
///   anzufassen — außerhalb des Zuschnitts dieses PRs.
/// - Ein beim Startabgleich **adoptierter** Versuch bei durchgehend teurer Netzlage bekommt nie
///   den Erste-Byte-Griff und damit nie S1 — dieselbe Lücke, die `+FirstByteDeadline.swift` als
///   Fall 2 schon benennt.
extension DownloadCoordinator {

    /// Schärft die Überwachung — **nur** für den aktiven Versuch auf der Mobilfunk-Sitzung unter
    /// teurer Netzlage.
    ///
    /// `baseline`, wenn schon bekannt (S1 aus `handleProgress` mit der Meldung selbst, oder ein
    /// gewachsener Stand beim Ablauf), erspart einen zweiten Transport-Hop. Fehlt er, liest diese
    /// Funktion ihn selbst (S2 aus `+NetworkUpdates`, oder ein Nachschärfen nach einem
    /// Lesefehler). `replacing` ist derselbe Lebensbeweis wie in PR 1: Ohne das Flag bleibt ein
    /// schon stehender Griff stehen, sonst setzte jeder Anlass die Minute zurück.
    func armProgressStallWatch(
        attemptID: UUID, pool: DownloadSessionPool, baseline: Int64? = nil, replacing: Bool = false,
        rearmOutcome: DownloadProgressStallWatchOutcome? = nil
    ) async {
        guard pool == .allowsCellular, networkClass == .expensive else { return }
        let epoch = healingEpoch.generation
        if !replacing, let existing = progressStallWatches[attemptID], existing.epoch == epoch {
            return
        }
        let resolvedBaseline: Int64
        if let baseline {
            resolvedBaseline = baseline
        } else {
            guard let read = await transport.receivedByteCount(attemptID: attemptID) else {
                logDownloadProgressStallWatch(
                    attemptID: attemptID, pool: pool, networkClass: networkClass, outcome: .noTask
                )
                return
            }
            resolvedBaseline = read
        }
        // Dieselbe Re-Validierung wie PR 1: Ist der Bestand über einen Transport-Hop entstanden,
        // kann der Aktor zwischenzeitlich freigegeben worden sein. War `baseline` schon bekannt,
        // ist die Prüfung trivial erfüllt — es gab keinen Wartepunkt, der etwas verändert haben
        // könnte.
        guard networkClass == .expensive, activeAttempt?.id == attemptID,
              healingEpoch.generation == epoch else { return }
        progressStallWatches.removeValue(forKey: attemptID)?.handle.cancel()
        let token = UUID()
        let handle = deadlines.schedule(
            after: DownloadPolicy.progressStallTimeout
        ) { [weak self] in
            await self?.progressStallWatchExpired(attemptID: attemptID, token: token)
        }
        progressStallWatches[attemptID] = DownloadProgressWatch(
            handle: handle, baseline: resolvedBaseline, epoch: epoch, token: token,
            appRevision: appActivityRevision
        )
        logDownloadProgressStallWatch(
            attemptID: attemptID, pool: pool, networkClass: networkClass,
            outcome: rearmOutcome ?? (replacing ? .bytesGrew : .armed), baseline: resolvedBaseline
        )
    }

    func disarmProgressStallWatch(attemptID: UUID) {
        progressStallWatches.removeValue(forKey: attemptID)?.handle.cancel()
        guard progressStallCancelPermit?.attemptID == attemptID else { return }
        progressStallCancelPermit?.permit.invalidate()
    }

    func disarmAllProgressStallWatches() {
        for watch in progressStallWatches.values { watch.handle.cancel() }
        progressStallWatches.removeAll()
        progressStallCancelPermit?.permit.invalidate()
        progressStallCancelPermit = nil
    }

    /// Die Frist ist abgelaufen. Ob daraus eine Rückkehr nach `queued` folgt, entscheidet der
    /// Byte-Stand — im selben Block auf der Delegate-Reihe, nicht an der Uhr.
    private func progressStallWatchExpired(attemptID: UUID, token: UUID) async {
        guard progressStallWatches[attemptID]?.token == token,
              let watch = progressStallWatches.removeValue(forKey: attemptID) else { return }
        guard let active = activeAttempt, active.id == attemptID else {
            logDownloadProgressStallWatch(
                attemptID: attemptID, pool: nil, networkClass: networkClass, outcome: .attemptGone
            )
            return
        }
        guard networkClass == .expensive else {
            logDownloadProgressStallWatch(
                attemptID: attemptID, pool: active.pool, networkClass: networkClass,
                outcome: .networkNoLongerExpensive
            )
            return
        }
        guard watch.epoch == healingEpoch.generation else {
            logDownloadProgressStallWatch(
                attemptID: attemptID, pool: active.pool, networkClass: networkClass,
                outcome: .epochEnded
            )
            return
        }
        // **Reine Triage, nie der Beweis** — dieselbe Hausregel wie die Erste-Byte-Frist und
        // PR 1: Ein lebender Transfer behält seine Überwachung, unabhängig vom Budget darunter.
        guard let received = await transport.receivedByteCount(attemptID: attemptID) else {
            logDownloadProgressStallWatch(
                attemptID: attemptID, pool: active.pool, networkClass: networkClass,
                outcome: .attemptGone
            )
            return
        }
        if received > watch.baseline {
            await armProgressStallWatch(
                attemptID: attemptID, pool: active.pool, baseline: received, replacing: true
            )
            return
        }
        guard await progressStallWindowCounts(watch, attemptID: attemptID, pool: active.pool) else {
            return
        }
        guard let row = await progressStallWatchRow(attemptID: attemptID, pool: active.pool) else {
            return
        }
        // **Der Budget-Guard sitzt synchron zwischen Lookup-Rückkehr und Persistierung.** Steht
        // dieser Zeile in dieser Epoche schon keine weitere Rettung mehr zu, wird nichts mehr
        // angefasst: kein erneutes Schärfen, kein Abbruch. Der Wächter ist damit für den Rest
        // dieser Epoche weg — beabsichtigt (Nutzerentscheid 2026-08-20).
        if progressStallRequeues[row.id] == healingEpoch.generation {
            logDownloadProgressStallWatch(
                attemptID: attemptID, pool: active.pool, networkClass: networkClass,
                outcome: .budgetSpent
            )
            return
        }
        await stopSilentProgressTransfer(row, attemptID: attemptID, pool: active.pool, watch: watch)
    }

    /// Die Zeile dieses Versuchs — **dieselbe Lesenaht und dieselbe retained-Rollen-Prüfung wie
    /// `pathWatchRow` in PR 1.** Eine dritte, fast gleiche Fassung ist hier bewusst in Kauf
    /// genommen: Sie zusammenzuziehen hieße, PR 1 und die Erste-Byte-Frist anzufassen — außerhalb
    /// des Zuschnitts dieses PRs.
    /// B-920: Nur ein volles Fenster im Vordergrund ist ein Befund (`stallWindowCounts`).
    /// Sonst kein Urteil, sondern dieselbe Basislinie unter der jetzigen App-Lage neu geschärft.
    private func progressStallWindowCounts(
        _ watch: DownloadProgressWatch, attemptID: UUID, pool: DownloadSessionPool
    ) async -> Bool {
        guard await !stallWindowCounts(appRevision: watch.appRevision) else { return true }
        logDownloadProgressStallWatch(
            attemptID: attemptID, pool: pool, networkClass: networkClass, outcome: .appPhaseChanged
        )
        await armProgressStallWatch(
            attemptID: attemptID, pool: pool, baseline: watch.baseline, replacing: true,
            rearmOutcome: .appPhaseRearmed
        )
        return false
    }

    private func progressStallWatchRow(
        attemptID: UUID, pool: DownloadSessionPool
    ) async -> DownloadSnapshot? {
        do {
            guard let match = try await activationAttemptLookup(attemptID) else {
                logDownloadProgressStallWatch(
                    attemptID: attemptID, pool: pool, networkClass: networkClass,
                    outcome: .attemptGone
                )
                return nil
            }
            if match.role == .retained {
                guard match.resumeStatus == .preparing || match.resumeStatus == .downloading,
                      !match.awaitsTerminalEvent else {
                    logDownloadProgressStallWatch(
                        attemptID: attemptID, pool: pool, networkClass: networkClass,
                        outcome: .attemptGone
                    )
                    return nil
                }
            }
            return match.snapshot
        } catch {
            // **Ein Lesefehler ist keine Antwort** — dieselbe Hausregel wie bei PR 1 und der
            // Erste-Byte-Frist: Die Überwachung ist schon entnommen; ohne erneutes Schärfen liefe
            // ein stummer Transfer in die 24-Stunden-Frist.
            await armProgressStallWatch(attemptID: attemptID, pool: pool)
            logDownloadProgressStallWatch(
                attemptID: attemptID, pool: pool, networkClass: networkClass,
                outcome: .rowUnreadable
            )
            return nil
        }
    }

    /// Erst persistieren, dann im selben Transport-Block den Byte-Stand prüfen und nur bei
    /// Stille abbrechen. Kein neues Übergangsereignis: Die Tabelle trägt
    /// `(.downloading, .firstByteDeadlineExpired)` → `.preempting`, genau wie die Erste-Byte-Frist
    /// selbst. `confirmsStall` ist hier **hart `false`** — keine Berechnung: Die B-739-Rechnung in
    /// `stopStalledTransfer` beantwortet die Zurückstellungsfrage für den **Null-Byte**-Fall; hier
    /// sind Bytes bewiesen, also gibt es keine Marke zu setzen.
    private func stopSilentProgressTransfer(
        _ row: DownloadSnapshot, attemptID: UUID, pool: DownloadSessionPool,
        watch: DownloadProgressWatch
    ) async {
        let baseline = watch.baseline
        let epoch = watch.epoch
        // **Vorrang der Zugangs-Suspendierung, entschieden an der Mutation** (B-859):
        // Ein Transfer mit Bytes, unter dem seit seinem Beginn keine Klassengrenze lag, ist
        // kein Fall für den Heilweg dieser Wache — der Rückfall nach `queued` verlöre den Teilstand
        // und startete sofort neu, also genau den automatischen Neuanlauf, der den fremden Zugang
        // erneut kappt. Er geht in dieselbe Zurückstellung wie bei der Zugangs-Wache; welche der
        // beiden Uhren zuerst abläuft, ändert damit nichts. Der Heilweg bleibt echten
        // Netzwechseln vorbehalten.
        if contentionDeadlines != nil, let active = activeAttempt, active.id == attemptID,
           sourceBoundaries() <= active.bornAtBoundaries {
            await suspendSilentTransfer(
                row, attemptID: attemptID, pool: pool, watch: watch, trigger: .progressStall
            )
            return
        }
        guard let result = await applyTerminalAndSettle(
            .firstByteDeadlineExpired(attemptID: attemptID, confirmsStall: false), to: row.id
        ), result.accepted else {
            logDownloadProgressStallWatch(
                attemptID: attemptID, pool: pool, networkClass: networkClass, outcome: .notApplied
            )
            return
        }
        // **Ab hier ohne jede Unterbrechung bis zur Entscheidung.** Der Schreibvorgang oben hat
        // den Aktor freigegeben; kippt die Netzlage in dieser Lücke, wäre der Abbruch dieselbe
        // Fehlentscheidung wie eine Verdrängung, die niemandem mehr hilft.
        // B-920: Auch der Heilweg prüft die App-Lage nach dem Schreiben — erst an der Quelle (der
        // letzte Wartepunkt), dann synchron am zugestellten Pegel direkt vor dem Abbruch.
        let windowCounts = await stallWindowCounts(appRevision: watch.appRevision)
        guard networkClass == .expensive, windowCounts,
              stallJudgementAllowed(appRevision: watch.appRevision) else {
            await withdrawAndRearmProgressStallIfQualified(row, attemptID: attemptID, pool: pool)
            return
        }
        // **Der Guard sitzt IM Abbruch, nicht davor.** Byte-Stand und Erlaubnis werden auf der
        // Delegate-Reihe im selben Block gelesen. Die Erlaubnis wird hier ausgestellt und bei
        // jedem Verlassen von `expensive` ungültig — auch wenn die Überwachung schon entnommen
        // ist und `disarm` sie deshalb sonst nicht mehr fände. Eigener Slot, nicht der von PR 1:
        // Nach einem schnellen Klassen-Flip kann ein in-flight-Abbruch des einen Wächters mit dem
        // Schärfen des anderen überlappen.
        let permit = stallCancellationPermit(appRevision: watch.appRevision)
        progressStallCancelPermit = (attemptID, permit)
        let runID = activeAttempt?.id == attemptID ? activeAttempt?.runID : nil
        let cancellation = await transport.cancelIfWithoutBytes(
            attemptID: attemptID, beyond: baseline, permit: permit
        )
        if progressStallCancelPermit?.permit === permit { progressStallCancelPermit = nil }
        if cancellation == .cancelled || cancellation == .noTask {
            recordCancellationSpoken(attemptID: attemptID, runID: runID)
        }
        await concludeProgressStallCancellation(
            cancellation, row: row, attemptID: attemptID, pool: pool, epoch: epoch
        )
    }

    private func concludeProgressStallCancellation(
        _ cancellation: DownloadCancellationOutcome,
        row: DownloadSnapshot, attemptID: UUID, pool: DownloadSessionPool,
        epoch: DownloadHealingGeneration
    ) async {
        switch cancellation {
        case .cancelled:
            // **Der Budget-Vermerk entsteht am Punkt seines Beweises, nicht früher.** Früher
            // gesetzt müssten ihn drei Zweige (`.bytesArrived`, `.noLongerWanted`, `.noTask`)
            // einzeln zurückrollen. Ist die Epoche inzwischen gekippt, ist der mit `epoch`
            // gestempelte Eintrag konstruktiv inert — Generationen sind Einmalkennungen.
            // **Das Nachzügler-Fenster ist bekannt und heilt sich selbst**: Rotiert
            // die Epoche zwischen dem Abbruch im Transport und dieser Zeile, landet der Eintrag
            // NACH dem Räumen der Rotation. Er ist dann inert, und das Räumen der nächsten
            // Rotation nimmt ihn mit — die Tabelle bleibt beschränkt. Ein zusätzlicher Guard
            // „nur schreiben, wenn die Generation noch aktuell ist" wäre eine zweite Prüfstelle
            // ohne Verhaltensänderung. Der Hauptweg ist ohnehin zu: Jede Klassengrenze
            // invalidiert das Permit, ein Abbruch danach meldet gar kein `.cancelled`.
            progressStallRequeues[row.id] = epoch
            logDownloadProgressStallWatch(
                attemptID: attemptID, pool: pool, networkClass: networkClass,
                outcome: .cancelRequested
            )
        case .bytesArrived:
            // **Die Nachhol-Marke geht mit** (wörtlich wie `+FirstByteDeadline.swift` im
            // `.bytesArrived`-Zweig): Hier sind Bytes nachgewiesen. Ohne diesen Verbrauch
            // speicherte das nächste Aktivwerden eine zweite Verdrängung; scheitert deren
            // Rücknahme, bleibt ein gesunder Transfer auf `preempting`.
            await withdrawAndRearmProgressStallIfQualified(
                row, attemptID: attemptID, pool: pool,
                consumeActivationRestart: true, replacing: true
            )
        case .noLongerWanted:
            await withdrawAndRearmProgressStallIfQualified(row, attemptID: attemptID, pool: pool)
            // Neutral: Entzogen wird die Erlaubnis von einer Klassengrenze ODER
            // einer geänderten App-Lage (B-920); den Grund zeigt die `dl-net`-Zeile davor.
            logDownloadProgressStallWatch(
                attemptID: attemptID, pool: pool, networkClass: networkClass,
                outcome: .permitWithdrawn
            )
        case .noTask:
            // Kein Auftrag mehr: Sein terminales Ereignis ist per Ordnungszusage unterwegs und
            // führt die Zeile aus `preempting` heraus — hier ist nichts zu tun.
            logDownloadProgressStallWatch(
                attemptID: attemptID, pool: pool, networkClass: networkClass,
                outcome: .attemptGone
            )
        }
    }

    /// Jede erfolgreiche Rücknahme nach verbrauchter Überwachung schärft neu, wenn die Lage das
    /// noch hergibt. Sonst bleibt nach einem Rundlauf während des Schreibens ein stiller Transfer
    /// ohne Frist stehen. Wörtlich nach dem Vorbild von `withdrawAndRearmIfQualified` aus PR 1.
    private func withdrawAndRearmProgressStallIfQualified(
        _ row: DownloadSnapshot, attemptID: UUID, pool: DownloadSessionPool,
        consumeActivationRestart: Bool = false, replacing: Bool = false
    ) async {
        let withdrawn = await withdrawPreemption(
            row, attemptID: attemptID, pool: pool,
            consumeActivationRestart: consumeActivationRestart
        )
        logDownloadPreemption(
            attemptID: attemptID, pool: pool,
            networkClass: networkClass ?? .expensive,
            outcome: withdrawn ? .withdrawn : .withdrawalRejected
        )
        if withdrawn {
            await armProgressStallWatch(attemptID: attemptID, pool: pool, replacing: replacing)
        }
    }
}

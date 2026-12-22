import Foundation
import SwiftUI
import SwiftData
import IPTVModels
import IPTVSync

/// Steuert einen blockierenden Import-Lauf für das Vollbild-Overlay `ImportProgressScreen`:
/// startet `SourceImporter.import(_:onEvent:)` in einem eigenen Task, übersetzt dessen
/// `ImportProgressEvent`s in `stageStates`, markiert die Quelle nach Erfolg als aktualisiert
/// (`ChannelCacheRepository.markRefreshed`, geräte-lokal seit B-409) und erlaubt jederzeit
/// Abbruch über `cancel()`.
@MainActor @Observable
final class ImportFlowController {
    private(set) var phase: Phase = .running
    /// B-524: monoton steigender Zähler ABGESCHLOSSENER Import-Läufe (Bilanz/Erfolg/
    /// Fehler). Katalog-Grids lesen ihn, um beim Zurückkommen aus einer Detailseite zu erkennen, ob
    /// währenddessen ein Import (auch aus den Einstellungen) fertig wurde und sie neu laden müssen —
    /// ohne bei bloßem Zurückkommen OHNE Import neu zu laden (das würde die Scroll-Position werfen).
    private(set) var completionCount = 0
    /// B-709: Geglückter Import räumt die Detail-Stände dieser Quelle, ohne auf den Stempel zu warten.
    var onCatalogDidUpdate: ((UUID) -> Void)?
    private(set) var stageStates: [ImportStageRowState] = []
    /// Steuert das Overlay — `start(source:container:)` setzt `true`, `cancel()` wieder `false`.
    var isPresented = false
    /// Warum `start`/`retry` den Lauf nicht begonnen hat. Leer nach einem erfolgreichen Start.
    /// PR 3 liest das statt still zu tun, als wäre der Knopf nie gedrückt.
    private(set) var lastStartRefusal: ActivityQuiesced?

    /// `true` GENAU während tatsächlich Import-Arbeit läuft (B-414) — für
    /// Verbraucher, die an den ARBEITS-Zustand koppeln müssen (z.B. `IdleTimerGuard` in
    /// `AppRootView`: die Display-Sperre darf nur laufen, solange wirklich etwas passiert, nicht
    /// solange nur das Abschluss-/Fehler-Overlay angezeigt wird und auf einen Tap wartet).
    /// Bewusst NICHT nur `phase == .running` — `cancel()`/`dismiss()` setzen `isPresented` sofort
    /// auf `false`, lassen `phase` aber unangetastet (der kooperativ abgebrochene Task kann noch
    /// nachlaufen und `phase` bleibt bis dahin auf dem unterbrochenen `.running`-Stand). Ein reiner
    /// `phase == .running`-Check würde also nach einem Abbruch fälschlich weiter `true` liefern.
    /// Beide Bedingungen zusammen sind über alle Ausgänge reset-sicher: `start()`/`retry()` → `true`
    /// (Overlay sichtbar UND Phase `.running`); `finished`/`failed` (Overlay bleibt sichtbar, Phase
    /// wechselt) → `false`; `cancel()`/`dismiss()` (Overlay verschwindet sofort) → `false`.
    var isImporting: Bool {
        isPresented && phase == .running
    }
    /// Für `retry()` gehalten — derselbe Lauf muss ohne erneute Eingabe wiederholbar sein.
    private(set) var source: SourceSnapshot?
    private var container: ModelContainer?
    private var importTask: Task<Void, Never>?
    /// Sequenzielle Warteschlange (B-520, Option A): per QR-Kopplung übertragene Quellen werden
    /// nacheinander importiert, in EINEM durchgehenden Overlay statt N einzelner/kollidierender
    /// Läufe. `queue` hält die noch AUSSTEHENDEN Quellen (ohne die gerade laufende), `queueTotal`
    /// bleibt über den gesamten Lauf konstant für die Kopfzeile „Quelle X von N". Beide sind bei
    /// einem Einzel-Import über `start(source:container:)` unverändert `[]`/`0` — `queuePosition`
    /// liefert dann `nil`, die Kopfzeile bleibt wie bisher unsichtbar.
    private var queue: [SourceSnapshot] = []
    private var queueTotal = 0
    /// W6: Fehlschläge DIESES Warteschlangen-Laufs, gesammelt für die Abschlussbilanz — siehe
    /// `ImportQueueTransition.summaryPhase`. Bei Einzel-Import (`queueTotal == 0`) bleibt sie leer
    /// und wirkungslos (`summaryPhase` liefert dafür ohnehin immer `nil`).
    private var queueFailures: [ImportQueueFailure] = []
    /// W7 („Teilfehler als Teilerfolg zeigen"): Quellen, die durchliefen, aber einen nicht-fatalen
    /// Teilfehler hatten — zählen WEITER als aktiviert, bekommen aber eine eigene, ruhige Zeile in
    /// der Abschlussbilanz. Leer/wirkungslos bei Einzel-Import, exakt wie `queueFailures`.
    private var queuePartialFailures: [ImportQueuePartialFailure] = []
    /// Kopfzeile „Quelle X von N" — `nil` bei Einzel-Import über `start(source:container:)`.
    var queuePosition: (index: Int, total: Int)? {
        guard queueTotal > 0 else { return nil }
        return ImportQueueTransition.position(total: queueTotal, remainingCount: queue.count)
    }
    /// Handle auf einen per `cancel()` abgebrochenen, aber (kooperative Cancellation!) noch
    /// laufenden Task. `SourceImporter`/`ChannelCacheRepository.replace…` prüfen `Task.isCancelled`
    /// nur an eigenen Checkpoints — bei großen Cache-Writes kann der Task also nach `cancel()`
    /// noch länger weiterlaufen. `run(...)` wartet auf dieses Handle, BEVOR ein neuer Import
    /// startet, damit nie zwei Läufe parallel gegen dieselben Repositories schreiben
    /// (Cache-Verzahnung bei schnellem Cancel+Restart derselben Quelle). Der `runEpoch`-Guard
    /// unten schützt nur die UI-Anzeige, nicht die Daten — deshalb zusätzlich dieses Handle.
    private var cancellingTask: Task<Void, Never>?

    /// Generation des aktuell aktiven Laufs (B-211-Muster aus `AVKitPlaybackEngine`): jeder
    /// `run(...)`-Aufruf erhöht sie und bindet seine Event-Hops/Abschluss-Handler an den dabei
    /// eingefangenen Wert. `cancel()` bricht zwar den `Task` ab, aber ein VOR dem Abbruch bereits
    /// geschedulter `onEvent`-Hop (oder der Erfolgs-/Fehler-Pfad selbst, falls der Abbruch exakt
    /// nach der letzten Cancellation-Checkpoint-Prüfung im Importer kommt) kann trotzdem noch
    /// eintreffen — startet der Nutzer währenddessen erneut (`start()`/`retry()`), darf dieses
    /// verspätete Ereignis NICHT mehr das frisch zurückgesetzte `stageStates`/`phase` des neuen
    /// Laufs überschreiben. Jeder Hop prüft deshalb `runEpoch == epoch`, bevor er Zustand mutiert.
    private var runEpoch = 0
    var didNoteCatalogChangeThisRun = false
    /// Eigentümer-Kennung dieser Instanz für `SourceImportReservations` — Begründung und Nutzung in
    /// `ImportFlowController+Reservation.swift`.
    let reservationOwner = UUID()
    /// B-894: Hintergrund-Laufzeit auf iPhone und iPad; `nil` auf tvOS und in Tests.
    private let runObserver: (any ImportRunObserving)?
    /// Ob der Beobachter für den laufenden Lauf noch ein Ende erwartet. `cancel()` erhöht die
    /// Epoche nicht; ein abgebrochener Lauf kann deshalb danach noch über `advanceOrFinish`
    /// enden (gefunden von `ImportRunObserverHostedTests`). Ohne diese Klinke hörte der
    /// Beobachter zwei Enden für denselben Lauf.
    private var observerExpectsEnd = false

    init(runObserver: (any ImportRunObserving)? = nil) {
        self.runObserver = runObserver
    }

    /// Startet den Import und hält den Task für `cancel()`. Ein bereits laufender Lauf wird
    /// nicht doppelt gestartet (z.B. Doppel-Tap auf „Aktualisieren").
    func start(source: SourceSnapshot, container: ModelContainer) {
        guard !recordResetRefusal() else { return }
        guard importTask == nil else { return }
        guard let reservation = reserveOrLog(sourceID: source.id, context: "start") else { return }
        self.source = source
        self.container = container
        phase = .running
        stageStates = []
        isPresented = true
        queueFailures = []
        queuePartialFailures = []
        run(source: source, container: container, reservation: reservation)
    }
    /// Startet eine SEQUENZIELLE Warteschlange (B-520: mehrere per QR-Kopplung aktivierte Quellen
    /// nacheinander importieren, EIN durchgehendes Overlay statt N einzelner/kollidierender Läufe).
    /// Die erste Quelle startet wie der bestehende Einzel-Import — bereits im `importTask`-Re-Entry-
    /// Guard verankert, ein Doppel-Aufruf ist also genauso ein No-op wie bei `start(source:container:)`.
    /// `advanceOrFinish(container:outcome:)` zieht nach `.finished`/`.failed` automatisch die
    /// nächste Quelle, OHNE dass die Nutzerin bestätigen muss — der Aufrufer darf diese Methode
    /// deshalb NICHT in einer Schleife pro Quelle aufrufen (das wäre exakt der No-op-Bug des
    /// bisherigen Einzel-`start`).
    ///
    /// **M9 (bekannte Lücke, bewusst NICHT automatisch behoben):** läuft bereits ein Import (Einzel-
    /// oder Warteschlangen-Lauf), ist dieser Aufruf wegen des `importTask == nil`-Guards ein
    /// STILLER No-op — die frisch per QR-Kopplung übertragenen Quellen werden schlicht NICHT
    /// importiert, ohne jeden Hinweis an die Nutzerin. Eine saubere Behebung (z. B. die neuen
    /// Quellen ans Ende der LAUFENDEN Warteschlange anhängen) ist eine Produkt-/UX-Entscheidung
    /// (wie reagiert die Kopfzeile „Quelle X von N", wenn sie mitten in einem Einzel-Import
    /// rückwirkend zu einer Warteschlange wird?) und wurde hier bewusst NICHT selbstständig
    /// getroffen — siehe Abschlussbericht.
    func start(sources: [SourceSnapshot], container: ModelContainer) {
        guard !recordResetRefusal() else { return }
        guard importTask == nil, let (first, remaining) = ImportQueueTransition.start(sources: sources) else { return }
        guard let reservation = reserveOrLog(sourceID: first.id, context: "start(sources:)") else { return }
        queue = remaining
        queueTotal = sources.count
        queueFailures = []
        queuePartialFailures = []
        self.source = first
        self.container = container
        phase = .running
        stageStates = []
        isPresented = true
        run(source: first, container: container, reservation: reservation)
    }
    /// Bricht einen laufenden Import ab und schließt das Overlay. Die Task-Cancellation ist
    /// kooperativ — der Task kann bis zum nächsten Checkpoint im Importer/Cache-Write weiterlaufen
    /// —, deshalb bleibt die Referenz in `cancellingTask` erhalten, damit ein nachfolgender
    /// `run(...)` sein echtes Ende abwartet, statt parallel zu starten.
    func cancel() {
        if let importTask {
            endObservedRun(succeeded: false)
            importTask.cancel()
            cancellingTask = importTask
            // B-524: Ein Abbruch kann den Katalog bereits verändert haben
            // (Xtream schwenkt je Art einzeln um). Grids und Detail-Stände müssen das sehen.
            // Nur bei aktivem Task — `dismiss()` nach `.finished` hat beides schon gezählt.
            noteCatalogMayHaveChanged()
            completionCount += 1
        }
        importTask = nil
        isPresented = false
        // Option A (Produktentscheidung): ein Abbruch verwirft die GESAMTE Warteschlange, nicht
        // nur die gerade laufende Quelle — die Nutzerin bricht den ganzen Kopplungs-Import ab.
        queue = []
        queueTotal = 0
        queueFailures = []
        queuePartialFailures = []
    }

    /// Schließt das Overlay nach einem abgeschlossenen Lauf (`.finished`) — semantisch vom
    /// Abbrechen eines LAUFENDEN Imports getrennt (siehe „Fertig" im Screen), auch wenn beide
    /// intern denselben Reset ausführen: ein bereits abgeschlossener Task hat nichts mehr
    /// abzubrechen, `Task.cancel()` auf ihm ist ein reines No-op.
    func dismiss() {
        cancel()
    }

    /// Wiederholt denselben Import (gleiche Quelle/Container wie beim letzten `start(...)`).
    /// No-op, falls noch nie gestartet wurde. Derselbe Re-Entry-Guard wie `start(...)`: ohne ihn
    /// könnte ein Doppel-Tipp auf „Erneut versuchen" (zwei Tap-Events vor dem nächsten SwiftUI-
    /// Rerender) `run(...)` zweimal synchron hintereinander auslösen, bevor der erste `importTask`
    /// überhaupt gesetzt ist — der Guard verhindert den zweiten Lauf bereits am Eintritt.
    func retry() {
        guard !recordResetRefusal() else { return }
        guard importTask == nil, let source, let container else { return }
        guard let reservation = reserveOrLog(sourceID: source.id, context: "retry") else { return }
        phase = .running
        stageStates = []
        run(source: source, container: container, reservation: reservation)
    }

    func clearStartRefusal() {
        lastStartRefusal = nil
    }

    private func recordResetRefusal() -> Bool {
        ResetGate.recordRefusal(&lastStartRefusal)
    }

    /// Bricht einen laufenden Import ab und wartet auf sein Ende. Die Engine kann das
    /// als Teilnehmer rufen, damit kein Katalogschreiben das Nachfegen überholt.
    func cancelInFlightWork() async {
        clearStartRefusal()
        let running = importTask ?? cancellingTask
        cancel()
        _ = await running?.value
    }

    private func run(source: SourceSnapshot, container: ModelContainer, reservation: SourceImportReservation) {
        runEpoch += 1
        didNoteCatalogChangeThisRun = false
        let epoch = runEpoch

        // Generalisierte Serialisierung: IMMER den bisherigen Vorgänger-Task als Erstes abwarten,
        // bevor der neue Import beginnt — unabhängig davon, ob er noch aktiv läuft (`importTask`,
        // z.B. wenn ein Aufrufer den `start()`/`retry()`-Re-Entry-Guard umgeht) oder bereits per
        // `cancel()` abgebrochen wurde, aber kooperativ noch nachläuft (`cancellingTask` — `cancel()`
        // nullt `importTask` sofort, damit `start()` direkt danach neu starten kann, hält die
        // Referenz aber hier fest). So kann nie parallel gegen dieselben Repositories geschrieben
        // werden. Die UI blockiert dabei nicht: das Overlay zeigt sofort den frischen
        // running-Zustand des neuen Laufs, nur die eigentliche Importarbeit wartet unsichtbar.
        //
        // Trägt seit der Import-Reservierung (Plan 2026-09-03 §3.3) auch deren Wiedereintritt: Die
        // Nachbedingung „am Ende ist höchstens eine Reservierung je Quelle aktiv" stützt sich auf
        // GENAU dieses Warten — Begründung in `ImportFlowController+Reservation.swift`.
        let taskToAwait = importTask ?? cancellingTask
        cancellingTask = nil
        let observer = runObserver
        let position = queuePosition ?? (index: 1, total: 1)
        observerExpectsEnd = observer != nil

        importTask = Task { [weak self] in
            // Reservierung STARK halten, synchron per `defer` freigeben — nicht über `self` (das
            // ist schwach), siehe `ImportFlowController+Reservation.swift`.
            defer { SourceImportReservations.shared.release(reservation) }
            _ = await taskToAwait?.value
            let cache = ChannelCacheRepository.make(modelContainer: container)
            let importer = SourceImporterFactory.live(cache: cache)
            if let observer {
                // B-894: Startart aus dem gerätelokalen Stempel (Entscheid E7). Erst nach dem
                // Warten auf den Vorgänger melden — ein inzwischen abgebrochener Lauf darf keinen
                // Hintergrund-Auftrag mehr anmelden, der nie wieder beendet würde.
                let stamp = (try? await cache.lastRefreshed(sourceID: source.id)) ?? nil
                if !Task.isCancelled, let self, self.runEpoch == epoch {
                    observer.importSourceDidBegin(
                        source: source,
                        position: position,
                        startKind: BackgroundImportStartKind(lastRefreshed: stamp)
                    )
                }
            }
            do {
                let summary = try await importer.import(source) { [weak self] event in
                    // Der Callback ist `@Sendable` (SourceImporter ruft ihn synchron aus dem
                    // Import-Task heraus auf) — Rücksprung auf den MainActor per eigenem Task,
                    // Muster wie VLCPlaybackEngine/AVKitPlaybackEngine. `epoch` wandert MIT, damit
                    // ein Hop, der erst nach einem `cancel()` + erneutem `start()`/`retry()`
                    // eintrifft, sich selbst als veraltet erkennt (siehe `runEpoch`-Kommentar).
                    Task { @MainActor in
                        self?.applyEvent(event, epoch: epoch)
                    }
                }
                // Oberfläche ZUERST abschließen, Zeitstempel danach (B-600 PR 2): `markRefreshed`
                // läuft jetzt unter der Quellen-Sperre und kann minutenlang warten, wenn ein anderes
                // Fenster dieselbe Quelle schreibt. Davor stehend hinge dieses Overlay im
                // „läuft"-Zustand hinter einem fremden Import, obwohl der eigene fertig ist.
                if let self, self.runEpoch == epoch {
                    self.importTask = nil
                    self.advanceOrFinish(container: container, outcome: .succeeded(summary))
                }
                // Best-effort, GERÄTE-LOKAL (B-409): der Zeitstempel ist rein informativ — ein
                // Fehlschlag hier darf den bereits erfolgreichen Import nicht als Fehlerzustand
                // zeigen (analog zu den `try?`-Stellen in SourceListView/AddSourceView). Läuft
                // unabhängig von der Epoche — der Import ist echt geglückt, das Metadatum darf
                // geschrieben werden, auch wenn die UI inzwischen einen neueren Lauf zeigt.
                // Bewusst NICHT mehr `SourceRepository.markRefreshed` (schreibt das CloudKit-
                // synced `Source.lastRefreshedAt`, siehe dortiger Doku-Kommentar) — die Anzeige
                // braucht die Frische DIESES Geräts, nicht den zuletzt SYNCED Wert irgendeines
                // Geräts.
                try? await cache.markRefreshed(sourceID: source.id)
            } catch is CancellationError {
                // Abbruch kam über `cancel()` — das Overlay ist dort bereits geschlossen.
            } catch ImportError.sourceRemoved {
                // B-616: Die Quelle wurde gelöscht, während sie aktualisiert wurde. Kein Fehler,
                // sondern der Produktentscheid „die Aktualisierung hört leise auf" — es gibt
                // nichts mehr zu melden, die Quelle ist ja weg. Anders als beim Abbruch hat aber
                // NIEMAND das Overlay geschlossen; ohne diesen Zweig hinge es im „läuft"-Zustand.
                guard let self, self.runEpoch == epoch else { return }
                self.importTask = nil
                self.advanceOrFinish(container: container, outcome: .sourceRemoved)
            } catch {
                guard let self, self.runEpoch == epoch else { return }
                self.importTask = nil
                self.advanceOrFinish(container: container, outcome: .failed(message: Self.errorMessage(for: error)))
            }
        }
    }

    /// Zieht nach Abschluss der aktuellen Quelle (Erfolg ODER Fehler, B-520 Option A) automatisch
    /// die nächste aus der Warteschlange — die Nutzerin muss dafür NICHT bestätigen, das Overlay
    /// bleibt durchgehend offen und wechselt direkt in den `.running`-Zustand der nächsten Quelle.
    /// Ist die Warteschlange danach leer, entscheidet `ImportQueueTransition.summaryPhase` (W6/W7):
    /// bei mehr als einer Quelle UND mindestens einem gesammelten harten Fehlschlag ODER Teilfehler
    /// zeigt `phase` die aggregierte Bilanz; sonst bleibt das bisherige Verhalten (`.finished`/
    /// `.failed` NUR für diese zuletzt gelaufene Quelle) unverändert. W7: eine durchgelaufene
    /// Quelle mit nicht leerem `ImportSummary.partialFailures` zählt WEITER als aktiviert, wird
    /// aber zusätzlich in `queuePartialFailures` vermerkt — sonst ginge der Teilfehler beim
    /// Weiterschalten (`phase = .running`, `stageStates = []`) verloren, wie vor dem W6-Fix bei
    /// harten Fehlschlägen.
    private func advanceOrFinish(container: ModelContainer, outcome: SourceOutcome) {
        recordQueueOutcome(outcome)
        if let (next, remaining) = ImportQueueTransition.advance(remaining: queue) {
            queue = remaining
            guard let reservation = reserveOrLog(sourceID: next.id, context: "advanceOrFinish") else {
                // W6-Muster: als Fehlschlag verbuchen, Reihe läuft weiter (Begründung und
                // Lokalisierungs-Hinweis in `ImportFlowController+Reservation.swift`). `source`
                // MUSS vor dem rekursiven Aufruf schon auf `next` zeigen, sonst schriebe
                // `recordQueueOutcome` den Fehlschlag der vorigen Quelle zu.
                source = next
                advanceOrFinish(
                    container: container,
                    outcome: .failed(message: String(localized: "Der Import ist fehlgeschlagen."))
                )
                return
            }
            source = next
            phase = .running
            stageStates = []
            run(source: next, container: container, reservation: reservation)
            return
        }
        // B-524: Ab hier ist DER Import-Lauf terminal (Bilanz ODER Erfolg/Fehler);
        // der Katalog-Cache kann sich geändert haben. Ein Bump deckt alle terminalen Ausgänge ab.
        completionCount += 1
        if case .failed = outcome {
            endObservedRun(succeeded: false)
        } else {
            endObservedRun(succeeded: queueFailures.isEmpty)
        }
        if let summary = ImportQueueTransition.summaryPhase(
            total: queueTotal,
            failures: queueFailures,
            partialFailures: queuePartialFailures
        ) {
            phase = .queueSummary(summary)
            return
        }
        finishQueue(outcome)
    }

    private func recordQueueOutcome(_ outcome: SourceOutcome) {
        switch outcome {
        case .succeeded, .failed:
            noteCatalogMayHaveChanged()
        case .sourceRemoved:
            break
        }
        // B-616: Eine gelöschte Quelle zählt WEDER als Erfolg noch als Fehlschlag —
        // sie muss deshalb aus der Gesamtzahl verschwinden. `ImportQueueSummary.succeededCount`
        // rechnet `total - failures.count`; bliebe sie in `total` stehen und fehlte (richtigerweise)
        // in den Fehlschlägen, meldete die Bilanz sie als erfolgreich aktiviert.
        if case .sourceRemoved = outcome, queueTotal > 0 {
            queueTotal -= 1
        }
        if case .failed(let message) = outcome, queueTotal > 0, let currentSource = source {
            queueFailures.append(ImportQueueFailure(displayName: currentSource.displayName, reason: message))
        }
        if case .succeeded(let summary) = outcome,
           !summary.partialFailures.isEmpty,
           queueTotal > 0,
           let currentSource = source,
           let affectedAreas = summary.affectedAreasText {
            queuePartialFailures.append(
                ImportQueuePartialFailure(displayName: currentSource.displayName, affectedAreas: affectedAreas)
            )
        }
    }

    private func finishQueue(_ outcome: SourceOutcome) {
        switch outcome {
        case .succeeded(let summary): phase = .finished(summary)
        case .failed(let message): phase = .failed(message: message)
        case .sourceRemoved:
            // B-616: Für DIESE Quelle gibt es nichts zu zeigen — ein „fertig" wäre gelogen, ein
            // „fehlgeschlagen" falsch: Sie wurde gelöscht, und genau das war die Absicht.
            //
            // Aber die Fehlschläge der ÜBRIGEN Quellen dürfen dabei nicht verschwinden:
            // Fällt die Gesamtzahl durch das Herausrechnen auf 1, liefert
            // `summaryPhase` oben `nil` (sie verlangt mehr als eine Quelle), und ein stilles
            // Schließen ließe den Nutzer glauben, alles sei durchgelaufen. Deshalb hier die
            // eigene Entscheidung: Gibt es Gesammeltes, wird es gezeigt.
            if queueFailures.isEmpty, queuePartialFailures.isEmpty {
                // Wie `cancel()` den Warteschlangen-Zustand räumen: Das stille
                // Schließen ist der EINZIGE terminale Ausgang, der kein Abschluss-Overlay
                // hinterlässt, auf dem `dismiss()` später aufräumen könnte. Ohne das erbte ein
                // späterer Einzel-Import den verkleinerten, aber positiven `queueTotal` — die
                // Kopfzeile zeigte „Quelle X von N" für einen Lauf mit einer einzigen Quelle, und
                // ein Teilfehler ergäbe eine Bilanz, die Quellen des VORIGEN Laufs mitzählt.
                queue = []
                queueTotal = 0
                queueFailures = []
                queuePartialFailures = []
                isPresented = false
            } else {
                // Bewusst NICHT über `summaryPhase`: Die verlangt mehr als eine Quelle, und genau
                // diese Schwelle kann das Herausrechnen der gelöschten Quelle unterschreiten. Die
                // gelöschte Quelle darf dabei auch nicht wieder in `total` auftauchen — sonst
                // zählte `total - failures.count` sie als erfolgreich aktiviert.
                phase = .queueSummary(ImportQueueSummary(
                    succeededCount: queueTotal - queueFailures.count,
                    total: queueTotal,
                    failures: queueFailures,
                    partialFailures: queuePartialFailures
                ))
            }
        }
    }
    /// Meldet dem Beobachter das Ende genau einmal je Lauf (siehe `observerExpectsEnd`).
    private func endObservedRun(succeeded: Bool) {
        guard observerExpectsEnd else { return }
        observerExpectsEnd = false
        runObserver?.importRunDidEnd(succeeded: succeeded)
    }

    private func applyEvent(_ event: ImportProgressEvent, epoch: Int) {
        guard runEpoch == epoch else { return }
        runObserver?.importDidReport(event)
        stageStates = Self.apply(event, to: stageStates)
        if case .stageCompleted(let stage, _) = event, stage.replacesCatalog { noteCatalogStageCommitted() }
    }
}

extension ImportFlowController: AppResetQuiesceParticipating {}

#if DEBUG
extension ImportFlowController {
    /// Reiner Anzeigezustand für Layout-Messtests ohne Importer, Netz oder Speicher (B-1004).
    static func makeLayoutPreview(
        source: SourceSnapshot,
        phase: Phase,
        stageStates: [ImportStageRowState],
        queueTotal: Int = 0
    ) -> ImportFlowController {
        let controller = ImportFlowController()
        controller.source = source
        controller.phase = phase
        controller.stageStates = stageStates
        controller.queueTotal = queueTotal
        controller.queue = queueTotal > 1 ? Array(repeating: source, count: queueTotal - 1) : []
        controller.isPresented = true
        return controller
    }
}
#endif

import Foundation
import IPTVModels

/// Ein abgelehnter Sendeabschnitt (Deckel, Pause) — rein intern, verlässt den Dienst nie.
struct EpisodeSegmentRefusal: Error {}

/// **Ablaufsicherung des Abschnittsdienstes** (B-907, Plan-Nachtrag 2026-11-26).
///
/// Jede Wirkung — Bindung schreiben, Tageszähler buchen und senden, Antwort speichern, Marken ausgeben — läuft
/// durch **genau eine** Prüffunktion `perform`, in einem synchronen Abschnitt auf dem Actor, ohne `await`
/// zwischen Prüfung und Wirkung. Vier Schutzmechanismen in fester Reihenfolge, jeder genau die Sperre, die sein
/// Entwerter ohnehin nimmt:
/// 1. **Actor-Isolation** — Referenzwechsel und `purge` ändern die Bindungsnummer nur auf dem Actor
///    (`isCurrent`).
/// 2. **`performGuardedWrite(sinceEpoch:)`** — ein Reset wartet auf den laufenden Abschnitt.
/// 3. **`permit.performIfValid`** — ein Widerruf wartet auf den laufenden Commit (Nutzerentscheid 2026-11-26:
///    auch auf einen kurzen Zeilen-Save).
/// 4. **`clearance.perform`** (B-907 PR 5b) — das **eine** Freigabefenster: Vordergrund
///    und online (nur `.network`), die Quelle bestätigt, dazu der Schalter. Ein Schließer (Hintergrund, offline,
///    Quelle entfernt, Liste unbestätigt, Schalter aus) wartet auf den laufenden Abschnitt; danach beginnt keiner
///    mehr.
/// Davor, **außerhalb** der Sperren, stehen nur Abkürzungen (`Task.isCancelled`, `isEnabled()`, `isOpen`, `stage`):
/// Sie dürfen eine Wirkung ablehnen, nie zulassen. Zugelassen wird allein unter dem Fenster. Sperrreihenfolge:
/// Widerruf → Fenster → Commit; kein Aufrufer hält zwei Sperren in anderer Reihenfolge.
/// Unter beiden Sperren läuft nur `commit` — kurz, synchron, ohne Rückruf in Quelle, Fenster oder Reset: Aus einem
/// Commit darf nie `engage()`, `clearance.perform`, `writeSwitch` oder ein Schließer gerufen werden (die Fenstersperre
/// ist nicht rekursiv). Nachbedingung jedes Abschnitts: Der Kontext hat keine ungespeicherten Änderungen.
extension EpisodeSegmentService {
    /// Der Auftragsschein eines Aufrufs.
    struct Ticket {
        let request: EpisodeSegmentRequest
        let permit: EpisodeSegmentFetchPermit
        /// Beim Öffnen gebunden; der TaskLocal wird nur einmal gelesen.
        let quiesce: ActivityQuiesce
        let epoch: UInt64
        /// Bindungsnummer des Streams; `nil` = Start ohne Kontext bzw. reiner Lesezugriff.
        var binding: UInt64?
    }

    func open(_ request: EpisodeSegmentRequest, permit: EpisodeSegmentFetchPermit) -> Ticket {
        let quiesce = ActivityQuiesce.current
        return Ticket(request: request, permit: permit, quiesce: quiesce, epoch: quiesce.epoch, binding: nil)
    }

    /// Wurde die Zeile dieses Streams nach einem gescheiterten Wechsel entwertet?
    func isRetired(_ request: EpisodeSegmentRequest) -> Bool {
        retiredRows.contains(key(request))
    }

    /// Die aktuelle Referenz eines Streams laut Bindung; `nil` ohne Bindung in diesem Prozess.
    func boundReference(_ request: EpisodeSegmentRequest) -> EpisodeSegmentReference? {
        bindings[key(request)]?.reference
    }

    /// Gilt der Schein noch für seinen Stream? Ohne Bindungsnummer: ja (Lesezugriff; die Referenz prüft
    /// `readStored`).
    func isCurrent(_ ticket: Ticket) -> Bool {
        guard let number = ticket.binding else { return true }
        return bindings[key(ticket.request)]?.number == number
    }

    /// **Der eine Wirkungspunkt.** `stage` bereitet vor (Tabelle ändern, ohne zu speichern), `commit` bewirkt
    /// (speichern, senden, ausgeben). `true`, wenn `commit` ohne Wurf lief.
    @discardableResult
    func perform(
        _ ticket: Ticket, need: EpisodeSegmentNeed = .local,
        stage: () throws -> Void = {}, commit: () throws -> Void
    ) -> Bool {
        guard isCurrent(ticket) else { return false }
        var done = false
        let sourceID = ticket.request.sourceID
        ticket.quiesce.performGuardedWrite(sinceEpoch: ticket.epoch) {
            defer { if modelContext.hasChanges { modelContext.rollback() } }
            // Abkürzung: Diese Prüfungen dürfen nur ablehnen; zugelassen wird erst unter dem Fenster.
            guard !Task.isCancelled, isEnabled(), clearance.isOpen(need, sourceID: sourceID),
                  (try? stage()) != nil
            else { return }
            ticket.permit.performIfValid {
                // Die Entscheidung: Fenster und Schalter werden hier, unter der Fenstersperre, gelesen — dieselbe
                // Sperre, die jeder Schließer nimmt. Transportstart, Buchung und Save liegen im selben Abschnitt.
                clearance.perform(need, sourceID: sourceID) {
                    guard isEnabled() else { return }
                    done = (try? commit()) != nil
                }
            }
        }
        return done
    }

    /// Eingang mit Referenz (A5): bindet die Folge an `reference` und vergibt die Bindungsnummer — beides im
    /// `commit`, also nur bei gültiger Freigabe. Ein widerrufener oder abgeschalteter Start überholt niemanden
    /// und ändert keine Zeile. `nil`: nicht eingetreten.
    func enter(_ ticket: Ticket, reference: EpisodeSegmentReference) -> UInt64? {
        let request = ticket.request
        var number: UInt64?
        let entered = perform(ticket, commit: {
            // Erst die Bindung im Arbeitsspeicher, dann Lesen, Ändern und Speichern der Zeile:
            // Scheitert irgendein Schritt danach, ist der zugelassene Wechsel trotzdem
            // vollzogen — überholte Aufträge und die alte Zeile gelten in diesem Prozess nicht mehr.
            number = assignBinding(request, reference: reference)
            // Vorsorglich entwertet, **bevor** die Tabelle gelesen wird: Scheitert
            // Lesen, Ändern oder Speichern, bleibt die alte Zeile gesperrt — auch für einen späteren Rückwechsel.
            let streamKey = key(request)
            let wasRetired = retiredRows.contains(streamKey)
            retiredRows.insert(streamKey)
            if try table.stageBind(sourceID: request.sourceID, streamID: request.streamID, reference: reference) {
                try beforeSave()
                try modelContext.saveUnlessResetting()
                retiredRows.remove(streamKey)
            } else if !wasRetired {
                // Keine Zeile oder schon dieselbe Referenz, und nichts war vorher entwertet.
                retiredRows.remove(streamKey)
            }
        })
        return entered ? number : nil
    }

    private func assignBinding(_ request: EpisodeSegmentRequest, reference: EpisodeSegmentReference) -> UInt64 {
        let key = key(request)
        if let current = bindings[key], current.reference == reference { return current.number }
        nextBindingNumber &+= 1
        bindings[key] = Binding(reference: reference, number: nextBindingNumber)
        return nextBindingNumber
    }

    private func key(_ request: EpisodeSegmentRequest) -> StreamKey {
        StreamKey(sourceID: request.sourceID, streamID: request.streamID)
    }
}

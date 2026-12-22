import Foundation
import IPTVModels

/// **Wie ein Lauf geendet hat — und ob sein Ereignisstrom noch unberührt ist** (B-719).
///
/// Der Unterschied entscheidet über eine einzige Frage beim Wiederanlauf: Darf der Dienst den
/// Strom erneuern? Ein Lauf, der **vor** jedem Konsum endete, hat nie einen Iterator auf ihn
/// eröffnet; sein Inhalt — insbesondere ein bereits eingetroffenes `transferFailed` — liegt
/// vollständig darin und geht verloren, sobald ihn jemand ersetzt. Ein Lauf, der beim Konsum
/// abgebrochen ist, hat dagegen bereits gelesen; ein zweiter Konsument auf demselben Strom ist
/// dort ausdrücklich verboten, und der Strom MUSS erneuert werden.
///
/// Der Grund wird deshalb ausdrücklich gemeldet und nicht am Zustand geraten: Eine falsche
/// Vermutung hätte hier zwei Konsumenten auf einem teilgelesenen Strom zur Folge.
public enum DownloadRunOutcome: Sendable, Equatable {
    /// Der Lauf endete am Startabgleich, bevor irgendein Ereignis gelesen wurde. Der Strom ist
    /// unberührt und darf beim Wiederanlauf **nicht** ersetzt werden.
    case stoppedBeforeConsumingEvents
    /// Der Lauf hat Ereignisse gelesen — regulär, per Cancellation oder am erschöpften
    /// Schreibpfad. Der Strom gehört danach niemandem mehr und wird erneuert.
    case stoppedAfterConsumingEvents
}

extension DownloadCoordinator {
    /// Startabgleich, gepufferte Ereignisse, dann Scheduler und laufender Ereigniskonsum bis zur
    /// Cancellation. **Genau ein Aufrufer.**
    ///
    /// Der Abgleich läuft vor dem ersten Ereignis. Der abgegrenzte alte Strom wird vor dem
    /// Scheduler geleert; damit bleibt die Zusage „Abgleich vor erstem Ereignis“ samt
    /// Quittungsordnung erhalten. Meldungen können trotzdem schon in den frischen Strom fallen,
    /// bevor der Scheduler endet. Deren alte Kennung bleibt deshalb zusätzlich als dauerhafter
    /// Altversuch adressierbar, bis ein terminales Ergebnis sie auflöst.
    public func run(
        onStopped: @escaping @Sendable (DownloadRunOutcome) -> Void = { _ in }
    ) async {
        // Der Ausgang wird an genau einer Stelle umgestellt — beim Betreten des Konsums. Solange
        // er hier steht, hat kein Iterator den Strom berührt.
        var outcome = DownloadRunOutcome.stoppedBeforeConsumingEvents
        // Ein beendeter Lauf hinterlässt keine scharfe Frist. Der übernommene Transfer läuft
        // weiter; über ihm bleibt die 24-Stunden-Frist.
        defer {
            disarmAllFirstByteDeadlines()
            disarmAllSynthesizedPathWatches()
            disarmAllProgressStallWatches()
            disarmAllContentionWatches()
            onStopped(outcome)
        }
        eventPersistenceFailed = false
        schedulerIsReady = false
        lastPersistedProgress = nil
        let bufferedEvents = transport.events
        // **Ein gescheiterter Abgleich beendet den Lauf** (B-719). Vorher lief die Ereignisschleife
        // trotzdem weiter: `schedulerIsReady` blieb `false`, es gab im ganzen Prozess keinen
        // zweiten Abgleich, und weil der Lauf nie zurückkehrte, blieb auch der Pipeline-Merker des
        // Dienstes besetzt — niemand baute neu auf. Jede Zeile stand damit bis zum nächsten
        // Kaltstart stumm auf „In der Warteschlange", in jeder Netzlage, auch frisch eingereihte.
        //
        // Der Rückweg ist bewusst **derselbe wie beim erschöpften Schreibpfad** darunter: aus
        // `run()` zurückkehren und dem Dienst den Neuaufbau überlassen. Ein Wiederholungs-Schleife
        // hier wäre gefährlicher als der Fehler — der abgebrochene Abgleich hat bereits Übergänge
        // geschrieben und Aufträge abgebrochen, und ein zweiter Durchlauf neben dem laufenden
        // Ereigniskonsum ist genau die Doppel-Adoption, gegen die `schedulerIsReady` schützt.
        //
        // Die gepufferten Ereignisse bleiben dabei bewusst unkonsumiert: Sie ohne gültigen Abgleich
        // zu verarbeiten hieße, auf einem Bestand zu rechnen, dessen Deckung niemand belegen konnte.
        //
        // **Damit sie der nächste Lauf wirklich sieht, darf der Strom nicht erneuert werden**:
        // Ungelesenes in der alten Leitung ist verloren, sobald jemand sie ersetzt,
        // und nachgereicht werden ausschließlich Sitzungs-Schlussmarker. Ein gepuffertes
        // `transferFailed` fiele sonst aus — die Zeile stünde danach als „unterbrochen" da und
        // wartete auf einen Beweis, den es nicht mehr gibt. Der Ausgang unten sagt dem Dienst
        // deshalb ausdrücklich, dass hier noch nichts gelesen wurde.
        guard await reconcile() else { return }
        // Die Transportgrenze steht NACH der Abgleich-Barriere: Alles, was diese noch gesehen
        // hat, bleibt im bisherigen Strom; spätere Meldungen gehen verlustfrei in den neuen.
        transport.prepareForNewPipeline()
        // Ab hier wird gelesen: Der Strom gehört diesem Lauf und muss beim nächsten erneuert werden.
        outcome = .stoppedAfterConsumingEvents
        let acknowledgements = await consumeReconciledEvents(from: bufferedEvents)
        if eventPersistenceFailed { return }
        schedulerIsReady = true
        // **B-684, dritter und letzter Durchsetzungspunkt**: Beim Kaltstart meldet
        // die App ihre Lage, bevor dieser Abgleich fertig ist — der übernommene Auftrag
        // existiert zu diesem Zeitpunkt für den Koordinator noch gar nicht. Die Meldung setzt
        // deshalb nur den Pegel; geprüft wird hier, sobald der Versuch bekannt ist. Ohne diese
        // Zeile bliebe genau der Alltagsfall liegen, für den B-684 gebaut ist: Staffel
        // eingereiht, Gerät gesperrt, App am nächsten Morgen geöffnet.
        await restartActiveAttemptIfBegunInactive()
        await schedulePass()
        if !eventPersistenceFailed {
            for pool in acknowledgements {
                await transport.acknowledgeBackgroundEvents(pool: pool)
            }
        }
        for await event in transport.events {
            await handle(event)
            if eventPersistenceFailed { return }
        }
    }

    /// Konsumiert die durch den Abgleich abgegrenzten Ereignisse bei noch ruhendem Scheduler.
    ///
    /// Schlussmarker werden erst NACH dem anschließenden Scheduler-Durchlauf quittiert. Sonst
    /// könnte ein Abschluss zwar gespeichert sein, sein zugesagter Folgestart aber noch fehlen,
    /// während das System die App bereits wieder suspendieren darf.
    private func consumeReconciledEvents(
        from events: AsyncStream<DownloadTransportEvent>
    ) async -> [DownloadSessionPool] {
        var acknowledgements: [DownloadSessionPool] = []
        for await event in events {
            if case let .backgroundEventsFinished(pool) = event {
                acknowledgements.append(pool)
            } else {
                await handle(event)
                if eventPersistenceFailed { break }
            }
        }
        return acknowledgements
    }
}

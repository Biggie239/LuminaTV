import Foundation
import IPTVPlayerSession
import SwiftData
import IPTVModels
import IPTVPlayback
import IPTVSync

/// Die Beobachtung einer per PiP DETACHTEN Session — ausgelagert aus `PiPPlaybackHolder.swift`
/// (Dateilängen-Gate, B-777): Registrierung/Detach/Release/Restore bleiben dort, hier steht nur,
/// was mit einer bereits abgedockten Session passiert, bis sie endet oder zurückgeholt wird.
/// `stateObservationTask`/`progressTickerTask` sind dafür nicht mehr `private` (Muster
/// `AppRootView.allSources`), `detachedContainer`s Setter bleibt es — nur der Getter wird hier
/// gebraucht.
extension PiPPlaybackHolder {
    /// Drei Ausgänge, EIN Final-Write (siehe Klassendoku in
    /// `PiPPlaybackHolder.swift`): letzter Fortschritts-Schnappschuss VOR dem Teardown der
    /// übergebenen Session — fire-and-forget (eigener `Task`, analog
    /// `PlayerScreen.onDisappear`s eigenem Muster), blockiert den synchronen Teardown-Aufrufer
    /// nicht. `session.engine.progressEvidenceTime` MUSS hier, vor `engine.teardown()`, gelesen werden —
    /// danach liefert er `nil` (`player.currentItem` ist dann `nil`, siehe
    /// `AVKitPlaybackEngine.playbackTime`). No-op für Live (schreibt nie) oder fehlende
    /// `sourceID`. Nicht mehr `private` (B-777): `finalizeDetachedSession(_:)`
    /// (`PiPPlaybackHolder.swift`) ruft dies.
    func writeFinalProgressIfNeeded(session: Session, container: ModelContainer) {
        guard session.item.kind != .live, let sourceID = session.item.sourceID else { return }
        let finalTime = session.engine.progressEvidenceTime
        let item = session.item
        let rounds = detachedFilmRounds
        Task {
            await WatchProgressWriter.write(
                time: finalTime, container: container, item: item, sourceID: sourceID, rounds: rounds
            )
        }
    }

    /// Reaktion auf das echte Wiedergabeende einer DETACHTEN Folge (B-604).
    ///
    /// Ohne diesen Zweig ginge das Ende endgültig verloren: Der Holder filterte bislang nur auf
    /// `.failed`, und `AVKitPlaybackEngine.statePublisher` spielt einem später wiederhergestellten
    /// Screen den aktuellen Zustand nicht noch einmal vor. Die Folge wäre also durchgelaufen, ohne
    /// je als fertig zu gelten — genau der Fall, für den `markFinished` gebaut wurde.
    ///
    /// **Der Ticker wird abgewartet, nicht nur abgebrochen:** `cancel()` allein
    /// wartet nicht auf einen bereits LAUFENDEN Schreibvorgang. Für Streams ohne Laufzeit-Uhr wäre
    /// das inzwischen egal (`record()` konserviert dort den Marker), aber ein Tick mit BEKANNTER
    /// Dauer und einem Stand unter 95 % — etwa nach einem Sprung ans Ende — schreibt weiterhin
    /// bewusst `finished = false` und würde den Abschluss überholen. Deshalb dieselbe Nachbedingung
    /// wie in `PlayerScreen.handlePlaybackEnded`: kein Fortschritts-Schreibvorgang mehr unterwegs,
    /// bevor markiert wird.
    ///
    /// Die Engine bleibt bewusst stehen (kein Teardown): Der Nutzer kann das PiP-Fenster jederzeit
    /// zurückholen. Es findet ausdrücklich KEIN Folgenwechsel statt — ohne sichtbaren Player gäbe
    /// es weder Countdown noch Abbruch (Produktentscheid, siehe `Session.autoplayQueue`).
    private func handleDetachedPlaybackEnded(engine: any PlaybackEngine) async {
        guard isDetached, let session, session.engine === engine else { return }
        guard session.item.kind == .series, let sourceID = session.item.sourceID else { return }
        let ticker = progressTickerTask
        progressTickerTask = nil
        ticker?.cancel()
        await ticker?.value

        // Erneut prüfen: Das Warten oben ist ein Unterbrechungspunkt, in dem ein Ausgang
        // (PiP-Ende, Verdrängung, Restore) die Session bereits abgelöst haben kann — dann gehört
        // der Marker nicht mehr hierher.
        guard isDetached, let current = self.session, current.engine === engine,
              let container = detachedContainer else { return }
        let item = current.item
        // Best effort wie jeder Fortschritts-Schreibvorgang: kein sichtbarer Screen, der einen
        // Fehler melden könnte. Schlägt er fehl, bleibt die Folge unmarkiert — der nächste
        // Wiedergabestart schreibt ohnehin frisch.
        await WatchProgressWriter.markFinished(item: item, sourceID: sourceID, container: container)
    }

    /// Gegenstück zum Ende-Zweig: Der Nutzer startet die beendete Folge im PiP-Fenster selbst
    /// wieder — über die Systemsteuerung des PiP-Fensters, ohne vorher in die App zurückzukehren.
    /// Ohne diesen Zweig liefe sie sichtbar weiter, während der Holder sie
    /// weiterhin als beendet behandelte: kein Ticker, und der Abschluss-Marker bliebe stehen —
    /// die Konservierungsregel hält ihn bei unbekannter Dauer ja bewusst.
    ///
    /// **Erkannt an der Nachbedingung, nicht an einem Merker:** Ein fehlender Ticker heißt genau
    /// „für diese Session wird gerade kein Fortschritt mitgeschrieben", und nach dem Ende ist das
    /// der Fall. Dieselbe Unterscheidung nutzt der sichtbare Player (`observePlayback`s
    /// Replay-Zweig) — beide Seiten bleiben damit ohne zusätzlichen Zustand deckungsgleich.
    private func handleDetachedPlaybackResumed(engine: any PlaybackEngine) async {
        guard isDetached, let session, session.engine === engine else { return }
        guard progressTickerTask == nil else { return }
        guard session.item.kind != .live, let sourceID = session.item.sourceID,
              let container = detachedContainer else { return }
        let item = session.item

        if item.kind == .series {
            let repository = WatchProgressRepository.make(modelContainer: container)
            try? await repository.reactivate(streamID: item.streamID, sourceID: sourceID, kind: .series)
        }

        // Nach dem Unterbrechungspunkt erneut prüfen (Muster wie im Ende-Zweig): Ein Ausgang oder
        // ein zwischenzeitlich gestarteter Ticker darf hier keinen zweiten bekommen.
        guard isDetached, let current = self.session, current.engine === engine,
              progressTickerTask == nil else { return }
        startProgressTicker(
            engine: engine, item: current.item, sourceID: sourceID, container: container, rounds: detachedFilmRounds
        )
    }

    /// Startet die Beobachtung (Fehler-Erkennung, Folgenende, Wiederaufnahme) UND — nur für
    /// VOD/Episoden — den 10s-Ticker. Nicht mehr `private` (B-777): `detachForPiP(engine:container:)`
    /// (`PiPPlaybackHolder.swift`) ruft dies.
    func startObserving(container: ModelContainer) {
        guard let session else { return }
        stopObserving()
        let engine = session.engine
        let item = session.item
        let rounds = FilmRoundHolder()
        detachedFilmRounds = rounds

        stateObservationTask = Task { [weak self] in
            // B-908 P5a (Klasse B): dieselbe Entscheidung „neue Abspielrunde Film“ wie in der Sitzung; die Engine kann schon
            // auf `.ended` stehen (Zurückholen), und der Film-Ticker läuft über das Ende hinaus weiter.
            var filmRound = FilmRoundTracker(engineState: engine.state)
            for await newState in engine.statePublisher {
                if filmRound.beginsNewRound(after: newState) {
                    await FilmRoundStart(item: item, holder: rounds)?.lift(container: container)
                }
                if newState == .ended {
                    await self?.handleDetachedPlaybackEnded(engine: engine)
                    continue
                }
                if newState == .playing {
                    await self?.handleDetachedPlaybackResumed(engine: engine)
                    continue
                }
                guard case .failed = newState else { continue }
                // Kein sichtbarer Screen, der einen Fehlertext zeigen könnte — best effort:
                // letzten Fortschritt sichern („Drei Ausgänge, ein
                // Final-Write", siehe Klassendoku), Engine sauber abbauen, Holder-Buchhaltung
                // räumen, damit ein später (nie kommender) Restore nicht auf eine tote Engine
                // trifft.
                guard let self, let currentSession = self.session, currentSession.engine === engine else { return }
                self.finalizeDetachedSession(currentSession)
                return
            }
        }

        guard item.kind != .live, let sourceID = item.sourceID else { return }
        startProgressTicker(engine: engine, item: item, sourceID: sourceID, container: container, rounds: rounds)
    }

    /// Der 10-Sekunden-Ticker der detachten Session — herausgezogen, weil ihn inzwischen zwei
    /// Stellen brauchen (Beobachtungsstart und Wiederaufnahme nach dem Ende).
    private func startProgressTicker(
        engine: any PlaybackEngine, item: PlayableItem, sourceID: UUID, container: ModelContainer, rounds: FilmRoundHolder
    ) {
        progressTickerTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { break }
                await WatchProgressWriter.write(
                    time: engine.progressEvidenceTime, container: container, item: item,
                    sourceID: sourceID, rounds: rounds
                )
            }
        }
    }
}

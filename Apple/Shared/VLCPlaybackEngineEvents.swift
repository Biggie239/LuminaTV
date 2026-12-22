import Foundation
import IPTVModels
import IPTVPlayback
import VLCKit

// Ausgelagert aus `VLCPlaybackEngine.swift` (Datei- und Typlängen-Gate): die Ereigniskette von VLCKit 4
// (B-930 D2-2) — vom Relais gestempelte Rohereignisse, Übersetzer, Abbildung auf den sichtbaren Zustand.

extension VLCPlaybackEngine {
    // MARK: - Ereigniskette (B-930 D2-2)

    /// Hängt das Relais an den aktiven Player und startet den Empfang im Hauptaktor. Einen Strom je
    /// Relais, nie ein `Task` je Ereignis: Die Reihenfolge von `Error`, `Stopping`, `Stopped` bleibt.
    func startEventDelivery(for newPlayer: VLCMediaPlayer) {
        stopEventDelivery()
        let relay = VLCPlayerEventRelay(stamp: gate.activeStamp ?? .init(epoch: gate.activeEpoch, role: .active))
        newPlayer.delegate = relay
        eventRelay = relay
        eventTask = Self.makeEventTask(for: relay, engine: self)
    }

    /// Empfang für ein Relais (aktiv oder vorausgeladen). Hält das Relais, nicht die Engine.
    static func makeEventTask(for relay: VLCPlayerEventRelay, engine: VLCPlaybackEngine) -> Task<Void, Never> {
        Task { @MainActor [weak engine] in
            for await stamped in relay.events {
                guard !Task.isCancelled, let engine else { return }
                engine.handleRelayEvent(stamped, from: relay)
            }
        }
    }

    func stopEventDelivery() {
        eventTask?.cancel()
        eventTask = nil
        eventRelay?.finish()
        eventRelay = nil
    }

    /// Einziger Eingang für Rohereignisse. Welcher Empfänger ein Ereignis verwerten darf, folgt aus
    /// dem Relais: das aktive Relais steuert den Zustand, das vorausgeladene nur Bs Lebenslauf — und
    /// ein Relais, das beim Eingang als Reserve gestempelt wurde, steuert nach der Übernahme nie den
    /// aktiven Zustand (der Übersetzer vergleicht die Rolle im Stempel).
    func handleRelayEvent(_ stamped: VLCPlayerEventRelay.StampedEvent, from relay: VLCPlayerEventRelay) {
        if relay === eventRelay {
            handleActiveEvent(stamped)
        } else if let standby = archiveStandby.standby, standby.relay === relay {
            handleArchiveStandbyEvent(stamped, generation: standby.generation)
        } else {
            Self.stateLogger.info("vlc-raw dropped=staleRelay")
        }
    }

    private func handleActiveEvent(_ stamped: VLCPlayerEventRelay.StampedEvent) {
        guard player != nil, let runID = gate.current else {
            Self.stateLogger.info("vlc-raw dropped=playerNil")
            return
        }
        // **Erst die Herkunft, dann jeder Schreibzugriff** (Weg 12): Ein Ereignis eines ersetzten Laufs oder einer
        // Reserve ändert weder Protokoll-Entprellung noch Zähler noch Beleg.
        guard gate.accepts(stamped.stamp) else {
            Self.stateLogger.info("vlc-raw dropped=stamp")
            return
        }
        logRawEvent(stamped.event)
        // Der Eingang selbst, nach der Herkunftsprüfung und VOR der Übersetzung: H5 will jeden VLC-Stopp des
        // aktiven Laufs sehen, auch den, den das Gate verwirft (Wechselfenster) oder als Lauf-Ende meldet.
        if stamped.event == .stopping || stamped.event == .stopped {
            stoppedEventCount += 1
            if firstStopUptime == nil { firstStopUptime = ProcessInfo.processInfo.systemUptime }
        }
        if stamped.event == .opening || stamped.event == .playing { run.sawOpeningOrPlaying = true }
        // Der Beleg „Fortschritt nach dem Öffnen" kommt auch aus dem Takt (V3.3); hier zusätzlich beim
        // Eingang, damit ein schnelles Ende nicht auf den nächsten Takt wartet. Das Gate erlaubt Uhrprobe und
        // Beleg nur für einen gestarteten Lauf.
        if gate.permits(.clockSample, for: runID) {
            // Das Pausenereignis nimmt weder Uhrprobe noch Position: VLC kann beim verzögerten Selbsthalt-Ereignis schon
            // wieder spielen, das Gate führt den Halt noch nicht, und die Probe schriebe die vorlaufende Zeit unmittelbar vor dem Einfrieren.
            // Den Startbeleg (Bild, Ton) liefert es weiter. Im laufenden Halt sperrt die Schreibstelle selbst (K6b).
            let isPause = stamped.event == .paused
            if !isPause { sampleCredibleClock() }
            // K3: Am Rohereignis `Paused`, `Stopping`, `Stopped` und `Error` liefert die Probe nur den Start-Beleg, nie den
            // Bildbeweis: Sonst könnte das eintreffende Ereignis selbst den letzten Beleg für einen Rücksprung liefern, bevor
            // das Gate es verarbeitet hat.
            let proofSample: Bool
            switch stamped.event {
            case .paused, .stopping, .stopped, .error: proofSample = false
            default: proofSample = true
            }
            reportEvidence(for: runID, timestamped: proofSample, withPosition: !isPause)
        }
        noteArchiveRawEvent(stamped.event)
        let orders = gate.receive(stamped.event, stamp: stamped.stamp)
        if orders.isEmpty {
            Self.stateLogger.info("vlc-raw dropped=gate")
            return
        }
        execute(orders)
    }

    private func logRawEvent(_ event: VLC4SignalTranslator.Event) {
        // B-555-Diagnose: MUSS vor der Abbildung stehen. `.opening`, `.stopped` und Spuren ändern den
        // Zustand nicht — genau die Zustände, in denen ein hängender Stream verharrt. Hinter der
        // Abbildung wären sie weiterhin unsichtbar. Der Rohzustand kommt aus dem Ereignis; gelesen
        // wird hier im Hauptaktor, nicht im VLC-Rückruf (Assertion, D0b Abschnitt 3).
        guard event != lastLoggedRawEvent else { return }
        lastLoggedRawEvent = event
        Self.stateLogger.info(
            """
            vlc-raw gen=\(self.loadGeneration, privacy: .public) \
            event=\(String(describing: event), privacy: .public) \
            isPlaying=\((self.player?.isPlaying ?? false), privacy: .public) \
            rawPlaying=\(self.gate.rawPlaying, privacy: .public)
            """
        )
    }
}

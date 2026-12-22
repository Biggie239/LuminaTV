import Foundation

/// **Die Übernahmephase** (B-930 D2-3b, Neuentwurf N2 nach K1): Bildvorbehalt, Tonentscheidung, Stummauftrag und
/// Uhrsperre sind ein laufgebundener Zustand (`Handoff`). Diese Datei trägt seine Übergänge.
///
/// | Zustand | Ereignis | Folge |
/// |---|---|---|
/// | none | `begin(.takeover)` | `open(neues Ticket, awaitingPicture)` |
/// | awaitingPicture | erstes eigenes Bild, kein Pausenwunsch | awaitingConsent, `releasePicture`, Anfrage als letzter Auftrag |
/// | awaitingPicture | erstes eigenes Bild, Pausenwunsch | awaitingConsent, `releasePicture`, keine Anfrage |
/// | awaitingPicture | erstes eigenes Bild, Selbstanhalten (VLC steht) | awaitingConsent, `releasePicture`, keine Anfrage |
/// | awaitingConsent | unaufgefordertes Roh-`Playing` nach Selbstanhalten (Entscheid 6) | bleibt, `selfHalted` weg, Anfrage |
/// | awaitingPicture | Tonzuwachs, `picture == .absent`, kein Bild | terminal(ownStop), Stopp, Abbruch gemeldet |
/// | awaitingConsent | `granted`, kein Pausenwunsch | none, hörbar, „spielt“, Uhrstart |
/// | awaitingConsent | `granted`, Pausenwunsch | bleibt, Stumm bleibt, Uhr steht |
/// | awaitingConsent | `denied` | bleibt, Pausenwunsch mit Stummhalten |
/// | awaitingConsent | `requestPlay` | bleibt, Pausenwunsch weg, **erneute Anfrage** |
/// | open(beliebig) | `start(.retry)` | `open(dasselbe Ticket, awaitingPicture)` |
/// | open(beliebig) | `begin(.load/.replay/.mediaChange)`, `abandon`, terminal | none, nie Entstummen |
/// | beliebig | Antwort mit fremdem Lauf, Ticket oder falscher Stufe | unverändert |
extension PlaybackRunGate {
    /// Die Phase je Startgrund (Schreibstelle `start`).
    mutating func beginHandoff(for reason: StartReason) {
        switch reason {
        case .takeover:
            handoffCounter += 1
            handoff = .open(HandoffTicket(id: handoffCounter), .awaitingPicture)
        case .retry:
            // Ein Neuansatz erbt die Phase vollständig: dasselbe Ticket, der Bildvorbehalt beginnt von vorn.
            if case .open(let ticket, _) = handoff { handoff = .open(ticket, .awaitingPicture) }
        case .load, .replay, .mediaChange:
            handoff = .none
        }
    }

    /// Bild- und Bildfreigabe genau einmal je Lauf, sobald die Tabelle sie erlaubt. In der Übernahmephase folgt
    /// die Anfrage an die Sitzung als **letzter** Auftrag — nur ohne Pausenwunsch und nur mit eigenem Bild.
    mutating func releaseIfDue() -> [Order] {
        guard !released, allows(.releasePicture) else { return [] }
        released = true
        releaseNeedsOwnPicture = false
        var orders: [Order] = [.releasePicture]
        if case .open(let ticket, .awaitingPicture) = handoff {
            handoff = .open(ticket, .awaitingConsent)
            // Haltezustände (Pausenwunsch, Selbstanhalten) stellen die Anfrage zurück: Erst ein ausdrückliches Play fragt (K4).
            if !plan.pauseIntent, !selfHalted, !consentOpen {
                consentOpen = true
                orders.append(.requestAudioConsent(ticket))
            }
        }
        return orders
    }

    /// Ein Medium ohne Bild bricht die Übernahme ab (Nutzerentscheid 2, E3): Es gibt Ton, aber nach dem Befund
    /// der Spurlage kein Bild. B wird **vor** der Meldung gestoppt, es bestehen also nie zwei Verbindungen.
    mutating func abortWithoutPicture(_ reading: Reading) -> [Order]? {
        guard case .open(let ticket, .awaitingPicture) = handoff, !pictureSeenThisRun,
              reading.evidence.audioGain > 0, reading.picture == .absent else { return nil }
        let orders = terminate(.ownStop, orders: [.sendStop], announceOwnStop: true)
        return orders.isEmpty ? nil : orders + [.declineHandoff(ticket, .noPicture)]
    }

    /// Die Zustimmung der Sitzung, **mit Ticket und Lauf-Kennung**. Erst jetzt liefert das Gate entweder die
    /// Pause (B bleibt stumm, die Uhr steht, kein `.playing`) oder die Startwirkungen. Für einen ersetzten oder
    /// beendeten Lauf, ein fremdes Ticket, die falsche Stufe und ohne offene Anfrage ergibt es nichts.
    public mutating func audioConsent(_ consent: AudioConsent, ticket: HandoffTicket, for run: RunID) -> [Order] {
        guard run == current, case .open(let open, .awaitingConsent) = handoff, open == ticket, consentOpen,
              phase == .confirmed, !verdictPending else { return [] }
        consentOpen = false
        switch consent {
        case .denied:
            pictureProof?.interrupt() // K3: Die Ablehnung hält B an, der Beweis ruht
            // Die Phase bleibt offen: Der Pausenwunsch hält B stumm und angehalten; ein späteres Play fragt neu (K1).
            var orders: [Order] = [.setAudioMuted(true)]
            if plan.requestPause(holdMute: true) == .pauseNow, rawPlaying, allows(.sendPause) {
                ledger.sendPause()
                orders += heldCaptureOrders()
                orders.append(.sendPause)
            }
            return orders + [.freezeWallClock]
        case .granted:
            // Ein Pausenwunsch oder ein Selbstanhalten, das zwischen Anfrage und Antwort kam, gewinnt: B bleibt stumm, die
            // Uhr steht, die Phase bleibt offen, bis ein ausdrückliches Play neu fragt (K4).
            if plan.pauseIntent || selfHalted { return [.freezeWallClock] }
            handoff = .none
            var orders: [Order] = []
            if allows(.audible) { orders.append(.setAudioMuted(false)) }
            // War B auf unseren Befehl angehalten (Pause oder noch offene Antwort darauf), setzt die Zustimmung es
            // fort. (Ein Selbstanhalten gäbe es hier nicht mehr: Es kehrte oben zurück.)
            var reopens = false
            if rawPaused || ledger.openPause != nil {
                // R-B1 (K2): Der Rücksprung steht vor der freigegebenen Fortsetzung, wenn B vor dem Bildbeweis angehalten war.
                // Im Neuansatz-Lauf (kein Übernahmelauf) steht an seiner Stelle das Gegenmittel des frühen Halts (D2, F7). Beide
                // geben selbst nichts frei; Ton, „spielt“ und Uhr stammen aus den Gate-Aufträgen dieser Folge.
                let resume = resumeHeldPlayback()
                orders += resume.orders
                reopens = resume.reopens
            }
            // Das Neuöffnen ersetzt den Lauf: Für ihn gibt es weder „spielt“ noch Uhrstart (K3, B4).
            if !reopens, allows(.publishPlaying) { orders += [.publish(.playing), .startWallClock] }
            return orders
        }
    }
}

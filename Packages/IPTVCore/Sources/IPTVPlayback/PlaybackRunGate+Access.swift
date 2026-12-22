import Foundation

/// Lesende Anschlüsse des Lauf-Gates für die Engine (B-930 D2-3b, PR B). **Nur Abfragen, keine neue
/// Regel:** Jede Antwort ist aus Feldern abgeleitet, die das Gate schon führt. Die Engine liest hier, wem
/// ein Rohereignis gehört und ob ein Pausenwunsch gilt; entscheiden tut weiterhin allein das Gate.
public extension PlaybackRunGate {
    /// Die Epoche des aktuellen Laufs. Das Relais stempelt jedes Rohereignis beim Eingang damit.
    var activeEpoch: Int { translator.activeEpoch }

    /// Der Stempel, mit dem das Relais ab jetzt stempelt (Epoche des aktuellen Laufs, Rolle aktiv).
    /// `nil`, solange kein Lauf je begonnen hat.
    var activeStamp: Stamp? {
        current.map { Stamp(epoch: $0.epoch, role: .active) }
    }

    /// Gehört dieser Stempel zum aktuellen Lauf (Epoche **und** Rolle)? Die Herkunftsprüfung, die ein
    /// Aufrufer **vor jedem eigenen Schreibzugriff** auf Grund eines Ereignisses braucht (Protokoll,
    /// Zähler). Sie sagt nichts über Phase oder Urteil — das entscheidet `receive`.
    func accepts(_ stamp: Stamp) -> Bool {
        current != nil && translator.accepts(stamp)
    }

    /// Ein Fehler ist aufgetreten: Nach `.failed` startet kein automatischer Pfad mehr (V2.4).
    var hasFailed: Bool { plan.hasFailed }

    /// Gilt ein Pausenwunsch (gewünscht, gesendet oder bestätigt)? Ersetzt den früheren Merker der
    /// gehaltenen Pause: Er wird nur noch mit dem Wunsch gesetzt und gelöst.
    var pauseWished: Bool { pauseStand != .none }

    /// Steht VLC roh angehalten (Roh-`Paused` gesehen, noch kein Play)? Die Engine nimmt dann vor dem Roh-`Playing` keine Uhrprobe: Die
    /// Uhr läuft im Halt weiter, und eine Probe schriebe die vorlaufende Zeit als bestätigten Stand (B-930 D2-4b, K6b).
    var isRawPaused: Bool { rawPaused }

    /// Ist der Lauf gereift (der Bildbeweis hat einmal „läuft“ gesagt, B-930 D2-4b)? Nur für Tests und die Geräteabnahme: Ab hier gibt es
    /// in diesem Lauf kein Gegenmittel mehr (B3).
    var isMatured: Bool { runMatured }

    /// Wie viele Ausführungserlaubnisse für das Gegenmittel (Sprung, Neuöffnen) stehen noch offen? Nach dem Fortsetzen gilt 0: Jeder
    /// ausgegebene Auftrag ist ausgeführt, abgelehnt oder abgebaut (B-930 D2-4b, K5). Nur für Tests und die Geräteabnahme.
    var openRemedyGrants: Int { heldResyncGrants + reopenGrants }

    /// Ist ein Pausenbefehl im Befehlsbuch offen (noch keine Roh-`Paused`-Antwort)?
    var hasOpenPauseCommand: Bool { ledger.openPause != nil }

    /// Läuft der Lauf (`opening`, `startedRaw`, `confirmed`) und steht kein Urteil über sein Ende aus?
    var isRunning: Bool {
        guard current != nil, !verdictPending else { return false }
        return phase == .opening || phase == .startedRaw || phase == .confirmed
    }

    /// Steht ein Ende-Urteil aus (`evaluateRunEnd` wurde ausgegeben, `concludeRunEnd`/`requestRetry` fehlt noch)?
    var awaitsRunEndVerdict: Bool { verdictPending }

    /// Hat dieser Lauf ein eigenes Bild gezeigt (B-930 D2-4, K8)? **Der eine laufgebundene Bildbeleg**, den Engine und
    /// Sitzung gemeinsam lesen: Zuwachs gegen die Zählerbasis dieses Laufs, nie ein Bild aus dem Vorladen.
    var ownPictureShown: Bool { pictureSeenThisRun }

    /// Wartet der Lauf noch auf die Bildfreigabe, die ein eigenes Bild verlangt (Übernahme, Medienwechsel)? Dann läuft der
    /// Takt der Engine mit 100 ms.
    var awaitsPictureRelease: Bool { isRunning && releaseNeedsOwnPicture && !released }
}

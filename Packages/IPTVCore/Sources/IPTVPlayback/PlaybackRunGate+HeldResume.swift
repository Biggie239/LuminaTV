import Foundation

/// Die Felder des Gegenmittels als **ein** Wert: Das Gate führt sie je Lauf (`beginHeldResume`), nur der Deckel der Neuöffnungen lebt über
/// Neuansätze hinweg.
struct HeldResumeState: Sendable, Equatable {
    /// **Die Reife des Laufs** (Festlegung 1): Der Bildbeweis hat einmal „läuft“ gesagt. Ab da gibt es in diesem Lauf kein Gegenmittel
    /// mehr (B3): Gereifte Pausen sind sauber (M12a, 18/18). Falsch ab jedem Start.
    var matured = false
    /// Das Gegenmittel (Sprung an die Haltestelle) ist ausgegeben, der Beweis „läuft“ steht aus: Nur dann gibt es Stufe 3
    /// (`.restartStuckPicture`) im Nicht-Übernahmelauf (B6).
    var remedyPending = false
    /// Offene Ausführungserlaubnis für `.resyncHeldPosition`: Der Auftrag gibt genau eine, `requestSeek(resyncingHeld:)` verbraucht sie,
    /// `cancelHeldResync` baut sie ab.
    var resyncGrants = 0
    /// Offene Erlaubnis für `.reopenHeld`: `requestRetry(cause: .heldResume)` verbraucht sie.
    var reopenGrants = 0
    /// Stufe 3 ist in diesem Lauf einmal ausgegeben (K7b, B6).
    var stuckRestartConsumed = false
    /// Neuöffnungen des Mediums ohne dazwischenliegende Reife (K4a): der Deckel gegen eine Neuöffnungsschleife gegen den Anbieter.
    var reopensWithoutMaturity = 0
    /// Die Nummer des aktuellen oder zuletzt begonnenen frühen Halts (B-930 D2-4b). Sie steigt, wenn ein neuer Halt sein
    /// Einfrieren auslöst. Was die Engine zu einem Halt aufnimmt, gilt nur für seine Nummer: Wurde ein Halt nie verbraucht (spontanes
    /// Weiterlaufen in einer offenen Phase), ist die Stelle im nächsten Halt veraltet.
    var haltEpoch = 0
    /// Ein früher Halt läuft. Er endet mit Play, später Antwort, spontanem Roh-`Playing` und jedem Start — an genau diesen Stellen wird es gelöscht.
    var inHalt = false
}

/// **Das Gegenmittel nach einem frühen Halt** (B-930 D2-4b, Plan 4.2, Korrekturen K1–K7). Ein Halt, der VLC **vor der Reife** des
/// Laufs trifft (Pause beim ersten `Playing`, kurz danach, Selbstanhalten), lässt die VLC-Uhr im Halt weiterlaufen; nach dem
/// Fortsetzen verwirft VLC fast jedes Bild als zu spät, das Bild steht (M8, M12a). Vorbeugen statt erkennen: Das Fortsetzen
/// springt vorher an die eingefrorene Haltestelle (`.resyncHeldPosition`) oder lädt bei echtem Live neu (`.reopenHeld`).
///
/// | Regel | Inhalt |
/// |---|---|
/// | Reife | `runMatured`: der Bildbeweis hat in diesem Lauf einmal „läuft“ gesagt (M12a: bis 100 ms nach dem ersten Bild defekt, ab +1 s sauber) |
/// | Prädikat | `needsHeldRemedy = !takeoverRun && !runMatured && (rawPaused || ein nicht überholter Pausenbefehl)` (K1) |
/// | D1 | `requestPlay` → `resumeHeldPlayback()` |
/// | D2 | das Ja der Zustimmung im Neuansatz-Lauf → dieselbe Hilfsfunktion |
/// | D3 | unaufgefordertes Roh-`Playing` nach Selbstanhalten, vor jedem `publish(.playing)`; nur ohne Pausenwunsch, ohne Phase, ohne Übernahmelauf (K3) |
/// | kein Gegenmittel | `.late`-Ausgleich (D4), erneutes `pause()` (D5), Start-Aufträge, Übernahmelauf (dort R-B1/R-B2), nach der Reife |
/// | Stufe 3 | `.restartStuckPicture` nach „läuft nicht“ nur nach einem Gegenmittel, höchstens einmal je Lauf (B6) |
///
/// Das Gegenmittel gibt selbst nichts frei: weder Ton noch „spielt“ noch Uhr (B4). `.reopenHeld` ersetzt genau das `.sendPlay`.
extension PlaybackRunGate {
    var runMatured: Bool {
        get { resumeState.matured }
        set { resumeState.matured = newValue }
    }

    var heldRemedyPending: Bool {
        get { resumeState.remedyPending }
        set { resumeState.remedyPending = newValue }
    }

    var heldResyncGrants: Int {
        get { resumeState.resyncGrants }
        set { resumeState.resyncGrants = newValue }
    }

    var reopenGrants: Int {
        get { resumeState.reopenGrants }
        set { resumeState.reopenGrants = newValue }
    }

    var stuckPictureRestartConsumed: Bool {
        get { resumeState.stuckRestartConsumed }
        set { resumeState.stuckRestartConsumed = newValue }
    }

    var heldReopensWithoutMaturity: Int {
        get { resumeState.reopensWithoutMaturity }
        set { resumeState.reopensWithoutMaturity = newValue }
    }

    /// Die Nummer des aktuellen oder zuletzt begonnenen Halts: ein Wert, den die Engine an der Stelle festhält und beim
    /// Aufnehmen und Verwenden prüft. Ein neuer Halt erhöht sie beim Einfrieren.
    public var haltEpoch: Int { resumeState.haltEpoch }

    /// Läuft ein früher Halt (eingefroren, noch nicht fortgesetzt)? Jedes Ende eines Halts löscht das.
    public var isInEarlyHalt: Bool { resumeState.inHalt }

    /// Schreibt der Takt jetzt keine Position, keinen Fortschritt und keine bestätigte Lage? Solange das Gate einen
    /// frühen Halt führt, läuft die VLC-Uhr womöglich schon wieder (oder noch weiter): Jede Probe wäre die vorlaufende Zeit. Start- und
    /// Bildbeleg bleiben zugelassen.
    public var holdsPositionWrites: Bool { needsHeldRemedy }

    /// Obergrenze der Neuöffnungen eines Mediums ohne dazwischenliegende Reife (K4a, B-664).
    static let maximumHeldReopens = 2

    /// Welches Gegenmittel ein Fortsetzen bekommt.
    enum HeldRemedy: Sendable, Equatable {
        case seekBack
        case reopen
    }

    /// Das Ergebnis des Fortsetzens: die Aufträge, die das nackte `.sendPlay` ersetzen (ohne Entstummen, Veröffentlichung, Uhr).
    struct HeldResume: Sendable, Equatable {
        var orders: [Order]
        /// `.reopenHeld` steht statt `.sendPlay`: Der Aufrufer gibt nichts für den alten Lauf frei.
        var reopens: Bool
    }

    /// Braucht ein Fortsetzen jetzt das Gegenmittel (K1)? Berechnet, nicht gespeichert. `ledger.openPause?.overtaken == false`
    /// statt „Eintrag offen“: Ein zweites `play()` vor dem späten Roh-`Paused` gehört zum selben Halt (B2).
    var needsHeldRemedy: Bool {
        !takeoverRun && !runMatured && (rawPaused || ledger.openPause?.overtaken == false)
    }

    /// Das Aufnahme-Auftragspaar vor jedem ausgegebenen `sendPause` und beim Einordnen eines Selbstanhaltens: Die Engine friert die
    /// Stelle ein. Nur vor der Reife und nie im Übernahmelauf.
    mutating func heldCaptureOrders() -> [Order] {
        guard !takeoverRun, !runMatured else { return [] }
        // Der erste Pausenbefehl eines neuen Halts beginnt ihn: neue Nummer, die alte Stelle ist damit veraltet.
        if !resumeState.inHalt {
            resumeState.inHalt = true
            resumeState.haltEpoch += 1
        }
        return [.captureHeldLocation]
    }

    /// **Der eine Weg zu `sendPlay` nach einem Halt** (D1 und D2): R-B1 im Übernahmelauf, sonst das Gegenmittel des frühen Halts,
    /// sonst nacktes `sendPlay`. Beide Gegenmittel schließen sich aus (`needsHeldRemedy` verlangt `!takeoverRun`).
    mutating func resumeHeldPlayback() -> HeldResume {
        // R-B1 und das Prädikat stehen **vor** der Änderung des Haltezustands: Sie fragen, ob VLC gerade angehalten ist.
        let rewinds = consumeRewindForResume()
        let remedy = rewinds ? nil : takeHeldRemedy()
        resumeState.inHalt = false // das Fortsetzen beendet den Halt
        rawPaused = false
        ledger.sendPlay()
        if rewinds { return HeldResume(orders: [.rewindToStart, .sendPlay], reopens: false) }
        switch remedy {
        case .seekBack: return HeldResume(orders: [.resyncHeldPosition, .sendPlay], reopens: false)
        case .reopen: return HeldResume(orders: [.reopenHeld], reopens: true)
        case nil: return HeldResume(orders: [.sendPlay], reopens: false)
        }
    }

    /// Gibt die Erlaubnis für das Gegenmittel dieses Fortsetzens aus, falls das Prädikat es verlangt.
    private mutating func takeHeldRemedy() -> HeldRemedy? {
        guard needsHeldRemedy else { return nil }
        return grantHeldRemedy()
    }

    /// Genau eine Erlaubnis je ausgegebenem Auftrag (K5); der Sprung merkt sich Stufe 3, das Neuöffnen ist gedeckelt (K4a).
    private mutating func grantHeldRemedy() -> HeldRemedy? {
        switch profile.heldResume {
        case .seekBack:
            heldResyncGrants += 1
            heldRemedyPending = true
            return .seekBack
        case .reopen:
            guard heldReopensWithoutMaturity < Self.maximumHeldReopens else { return nil }
            reopenGrants += 1
            return .reopen
        }
    }

    /// D3: das unaufgeforderte Roh-`Playing` nach einem Selbstanhalten vor der Reife (K3). Kein Befehl ging voraus, deshalb steht das
    /// Gegenmittel hier selbst vor jedem `publish(.playing)`. Unter Pausenwunsch (B8), offener Phase und im Übernahmelauf gibt es keins.
    mutating func takeSpontaneousRemedy(wasSelfHalted: Bool) -> HeldRemedy? {
        // Das spontane Weiterlaufen beendet den Halt — auch ohne Gegenmittel, etwa in einer offenen Phase. Bleibt ein
        // Pausenwunsch bestehen, geht `pause()` gleich wieder raus: Es ist derselbe Halt, mit derselben Nummer.
        if wasSelfHalted, !plan.pauseIntent { resumeState.inHalt = false }
        guard wasSelfHalted, !plan.pauseIntent, handoff == .none, !takeoverRun, !runMatured else { return nil }
        return grantHeldRemedy()
    }

    /// Hat der Sprung seine Erlaubnis? Der Rücksprung der Übernahme und das Gegenmittel brauchen je ihre eigene (K5); beide zugleich gibt es nie.
    func seekGrantExists(rewinding: Bool, resyncing: Bool) -> Bool {
        guard !(rewinding && resyncing) else { return false }
        return (!rewinding || (takeoverRun && rewindGrants > 0)) && (!resyncing || heldResyncGrants > 0)
    }

    /// Ein Sprung und der Bildbeweis (D2-4b): Das Gegenmittel verbraucht seine Erlaubnis und **unterbricht** den Beweis. Ein Nutzersprung beendet
    /// ihn im Übernahmelauf (er ist selbst die Abhilfe) und unterbricht ihn sonst nur; er löscht außerdem den Merker für Stufe 3, damit sie nie
    /// an die alte eingefrorene Stelle zurückspringt (K7c). Der Rücksprung der Übernahme lässt den Beweis unberührt.
    mutating func noteSeekForHeldResume(rewinding: Bool, resyncing: Bool) {
        if resyncing {
            heldResyncGrants -= 1
            pictureProof?.interrupt()
        } else if !rewinding {
            if takeoverRun { pictureProof = nil } else { pictureProof?.interrupt() }
            heldRemedyPending = false
        }
    }

    /// Die Engine hat keine Stelle (`skipped=noLocation`) oder der Sprung wurde abgelehnt: Die ungenutzte Erlaubnis wird abgebaut und
    /// Stufe 3 bleibt aus (K7a) — die Restklasse (U6) springt weder jetzt noch zwei Sekunden später an den Anfang.
    public mutating func cancelHeldResync(for run: RunID) {
        guard run == current else { return }
        heldResyncGrants = 0
        heldRemedyPending = false
    }

    /// Das Neuöffnen wurde abgelehnt: Ein Play bleibt nie wirkungslos (K4b). Nur für den aktuellen, laufenden Lauf ohne
    /// Pausenwunsch, Fehler und offene Phase; die offene Erlaubnis wird abgebaut.
    public mutating func heldReopenFallback(for run: RunID) -> [Order] {
        guard run == current, allows(.sendPlay), !plan.pauseIntent, !plan.hasFailed, handoff == .none else { return [] }
        reopenGrants = 0
        return [.sendPlay]
    }

    /// Der Bildbeweis sagt „läuft“: Der Lauf ist gereift (B3). Der Deckel der Neuöffnungen beginnt neu.
    mutating func matureRun() {
        runMatured = true
        heldRemedyPending = false
        heldReopensWithoutMaturity = 0
    }

    /// Stufe 3 im Nicht-Übernahmelauf (B6): „läuft nicht“ ergibt nur nach einem Gegenmittel dieses Laufs und nur einmal einen
    /// Auftrag. Sonst nichts — der Beweis beginnt von selbst neu.
    mutating func judgeStuckOutsideTakeover() -> [Order] {
        guard heldRemedyPending, !stuckPictureRestartConsumed else { return [] }
        stuckPictureRestartConsumed = true
        heldRemedyPending = false
        pictureProof = nil
        return [.restartStuckPicture]
    }

    /// Die Felder des Gegenmittels bei jedem Start (D6).
    mutating func beginHeldResume(for reason: StartReason) {
        resumeState.inHalt = false // ein Start beendet jeden Halt
        runMatured = false
        heldRemedyPending = false
        heldResyncGrants = 0
        reopenGrants = 0
        stuckPictureRestartConsumed = false
        switch reason {
        case .load, .replay, .mediaChange, .takeover: heldReopensWithoutMaturity = 0
        case .retry: break // der Deckel gilt über Neuansätze hinweg
        }
    }
}

import Foundation
@testable import IPTVPlayback

/// B-930 D2-4b: Gegenmittel, Neuöffnung und Neuansatz im Referenzmodell — aus den Tabellen des Plans (4.2), nicht aus dem Gate-Code.
extension RefModel {
    /// Das Gegenmittel dieses Fortsetzens nach Tabelle 4.2: Sprung beim Profil „Sprung“, Neuöffnen beim Profil „neu öffnen“ (solange
    /// der Deckel nicht erreicht ist). Genau eine Erlaubnis je Auftrag.
    mutating func takeRemedy() -> [RefTok] {
        guard needsRemedy else { return [] }
        if reopenProfile {
            guard reopenAllowed else { return [] }
            reopenGrant = true
            return [.reopen]
        }
        beginRemedySeek()
        return [.resync]
    }

    /// Der Sprung des Gegenmittels ist ein Sprung wie jeder andere: offen bis zur Landung, der Beweis wird unterbrochen.
    mutating func beginRemedySeek() {
        seekPending = true
        remedyPending = true
        stretch = []
    }

    /// Die Engine führt `.reopenHeld` aus: ein Neuansatz ohne Budget, gedeckelt (K4a). Ohne offenen Auftrag ergibt der Aufruf nichts.
    mutating func reopenAnswerStep() -> [RefTok] {
        guard reopenGrant else { return [] }
        reopenGrant = false
        guard alive, !wish, reopens < 2 else {
            // Abgelehnt: der Ausweg des Gates, ein Play bleibt nie wirkungslos (nur ohne Wunsch und ohne Phase).
            return alive && !wish && stage == .none ? [.sendPlay] : []
        }
        reopens += 1
        restart()
        selfHalt = false
        return [.open(muted: audioHeld), .sendPlay]
    }

    /// Der neue Lauf eines Neuansatzes (Lauf-Ende, Stillstand, Neuöffnen): Zähler, Reife, Gegenmittel und Beweis beginnen von vorn.
    mutating func restart() {
        takeoverRun = false // der Neuansatz kennt weder Schritt noch Rücksprung
        proofLive = true // der Beweis läuft in jedem Lauf (D2-4b)
        matured = false
        remedyPending = false
        stuckConsumed = false
        reopenGrant = false
        stretch = []
        shown = 0
        lostTotal = 0
        decodedTotal = 0
        ph = .opening
        vlcPlaying = false
        vlcHalted = false
        sawPlaying = false
        entry = .none
        asked = false
        pictureSeen = false
        released = false
        seekPending = false
        dataSteps = 0
        lastGain = 0
        if stage != .none { stage = .picture }
    }

    mutating func answer(granted: Bool) -> [RefTok] {
        guard stage == .consent, asked, ph == .confirmed else { return [] }
        asked = false
        if !granted {
            stretch = []
            wish = true
            hold = true
            var tokens: [RefTok] = [.mute(true)]
            if sawPlaying, vlcPlaying {
                entry = .open
                tokens += captureToken
                tokens.append(.sendPause)
            }
            return tokens + [.clockFreeze]
        }
        if wish || selfHalt { return [.clockFreeze] }
        stage = .none
        var tokens: [RefTok] = []
        if !audioHeld { tokens.append(.mute(false)) }
        var reopens = false
        if vlcHalted || entry != .none {
            let remedy = takeRemedy()
            let rewinds = resumeNeedsRewind()
            vlcHalted = false
            if entry == .open { entry = .overtaken }
            if rewinds { tokens.append(.rewind) }
            tokens += remedy
            reopens = remedy.contains(.reopen)
            if !reopens { tokens.append(.sendPlay) }
        }
        // Das Neuöffnen ersetzt den Lauf: kein „spielt“ und keine Ersatzuhr für ihn.
        if !reopens, canPublishPlaying { tokens += [.pubPlaying, .clockStart] }
        return tokens
    }

    /// Ein Neuansatz. `viaStall`: Stillstandsurteil statt Lauf-Ende; es verlangt zusätzlich, dass jemand Wiedergabe
    /// will und kein Sprung offen ist.
    mutating func retry(viaStall: Bool) -> [RefTok] {
        if viaStall {
            guard everConfirmed, !wish, !vlcHalted, !seekPending else { return [] }
        } else {
            guard ph == .confirmed else { return [] }
        }
        guard retries < RetryBudget.maxAttempts else {
            end()
            return viaStall ? [.sendStop] : []
        }
        retries += 1
        restart()
        // Entscheid 5: Ein Selbstanhalten überlebt das tatsächliche Laufende wie ein Pausenwunsch.
        if !viaStall, selfHalt { wish = true }
        selfHalt = false
        hold = wish
        return [.open(muted: audioHeld), .sendPlay]
    }
}

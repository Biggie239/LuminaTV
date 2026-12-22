import Foundation

/// **Rücksprung, Bildbeweis und Sicherheitsnetz der Übernahme** (B-930 D2-4, U3b „immer an den Anfang“, Nutzerentscheid N1,
/// Festlegungen nach M10). B steht nach `:start-paused` oder einer Pause am ersten Bild lange gehalten; nach dem
/// Fortsetzen läuft die VLC-Uhr der Haltedauer voraus und das Bild steht (M8, M10b).
///
/// | Regel | Inhalt |
/// |---|---|
/// | U3b | `start(.takeover)` liefert `… openMedia, rewindToStart, sendPlay …` (`position = 0` vor `play()`); kein anderer Startgrund, auch nicht `.retry` (frischer Player an der Ansatzstelle). Der Start-Rücksprung berührt den Verbrauchsmerker nicht |
/// | R-B2 | Zählbare Statistikproben ergeben nach 1 s Anlauf und 1 s Fenster ein Urteil (`HeldStartPictureProof`). „Läuft nicht“ ergibt genau einmal je Übernahmelauf `.rewindToStart`; „läuft“ erledigt den Beweis |
/// | R-B1 | Ein `sendPlay`, das im Übernahmelauf ein vor dem Bildbeweis angehaltenes VLC fortsetzt (Play, Ja nach Ablehnung), bekommt den Rücksprung davor. Gemeinsamer Verbrauchsmerker mit R-B2. Der Ausgleich einer verspäteten Pause löst keinen aus |
/// | Rückfall ohne Erfolg | Der neue Beweis nach dem Rücksprung sagt wieder „läuft nicht“: `.restartStuckPicture` (vorhandener Stillstandsweg), kein zweiter Rücksprung |
/// | Unterbrechung | Pause, Ablehnung, Halt von VLC, nicht zählbare Probe: Beweis verworfen, die nächste Probe beginnt neu. Nutzersprung, Neuansatz, Ende und Abbau beenden ihn |
/// | R-C (Schrittbild zählt) | entfällt (M10c): Das Schrittbild zählt nicht in `displayedPictures` |
extension PlaybackRunGate {
    /// Setzt die Felder des Übernahmelaufs (Schreibstelle `start`).
    mutating func beginHeldStart(for reason: StartReason) {
        takeoverRun = reason == .takeover
        // D2-4b: Der Bildbeweis läuft in **jedem** Lauf — er setzt die Reife; nur im Übernahmelauf löst er den Rücksprung aus.
        pictureProof = HeldStartPictureProof()
        lastPictureProofWindow = nil
        beginHeldResume(for: reason)
        rewindConsumed = false
        rewindGrants = reason == .takeover ? 1 : 0 // die Erlaubnis für den Start-Rücksprung
        switch reason {
        case .takeover, .mediaChange: releaseNeedsOwnPicture = true
        case .load, .replay: releaseNeedsOwnPicture = false
        case .retry: break // behält die Anforderung, bis die Freigabe einmal erfolgt ist
        }
    }

    /// R-B1: Setzt dieses `sendPlay` ein vor dem Bildbeweis angehaltenes VLC fort? Dann verbraucht es den gemeinsamen Merker
    /// und liefert den Rücksprung. Der Beweis beginnt nach dem Fortsetzen mit frischer Basis.
    mutating func consumeRewindForResume() -> Bool {
        guard takeoverRun, pictureProof != nil, !rewindConsumed, rawPaused || ledger.openPause != nil else { return false }
        rewindConsumed = true
        rewindGrants += 1
        pictureProof?.interrupt()
        return true
    }

    /// Ist diese Probe zählbar? Nur ein gestarteter, spielender Lauf ohne Pausenwunsch, Selbstanhalten, Urteil und offenen
    /// Sprung mit bekannter Videospur. Eine offene Übernahmephase zählt mit: B spielt stumm.
    private var proofSampleIsCountable: Bool {
        (phase == .startedRaw || phase == .confirmed) && rawPlaying && !rawPaused && !plan.pauseIntent && !selfHalted
            && !verdictPending && seek.stand != .pending
    }

    /// R-B2: Speist den Beweis mit einer echten Probe und übersetzt das Urteil in Aufträge.
    mutating func judgePictureProof(_ reading: Reading) -> [Order] {
        guard pictureProof != nil, let uptime = reading.uptime else { return [] }
        guard proofSampleIsCountable, reading.picture == .expected else {
            pictureProof?.interrupt()
            return []
        }
        let sample = HeldStartPictureProof.Sample(
            uptime: uptime, displayedPictures: reading.evidence.displayedPicturesGain,
            lostPictures: reading.lostPicturesGain, decodedVideo: reading.decodedVideoGain
        )
        guard let judgement = pictureProof?.judge(sample) else { return [] }
        lastPictureProofWindow = judgement.window
        switch judgement.verdict {
        case .running:
            pictureProof = nil
            matureRun()
            return []
        case .notRunning where !takeoverRun:
            return judgeStuckOutsideTakeover()
        case .notRunning where !rewindConsumed:
            rewindConsumed = true
            rewindGrants += 1
            return [.rewindToStart]
        case .notRunning:
            // Auch nach dem Rücksprung steht das Bild (K4): der vorhandene Weg, nicht noch ein Rücksprung.
            pictureProof = nil
            return [.restartStuckPicture]
        }
    }
}

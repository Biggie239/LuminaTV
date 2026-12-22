import Foundation
import IPTVModels
import IPTVPlayback
import IPTVSync

/// **Die Speicherfreigabe für Fortschrittsmesswerte** (B-908 P4b): eine einzige Wahrheit,
/// gebunden an Versuch und Engine. Solange sie fehlt, ist der Messwert der Engine **kein Fortschritt** — vor dem
/// Sprung des Erststarts steht er am Filmanfang und würde den gespeicherten Stand überschreiben (oder bei ≥ 95 %
/// löschen). Sie wird nur dort erteilt, wo Sprung und Takt starten; ein verworfener Start erteilt sie nie.
struct ProgressRelease {
    let attemptID: Int
    /// Stark gehalten: Eine freigegebene, abgebaute Engine kann so nie ihre Adresse an eine neue weitergeben.
    let engine: any PlaybackEngine
}

extension PlayerSessionModel {
    /// Prüft Versuch, Besitzer und Engine an der Schreibstelle nach einem Rücklauf.
    func isCurrentPlayback(_ attemptID: Int, engine candidate: any PlaybackEngine) -> Bool {
        !Task.isCancelled && holdsOwnership && !endsPlaybackObservation &&
            playbackAttemptID == attemptID && engine === candidate
    }

    /// Gilt die Freigabe für genau diese Engine (und, falls genannt, diesen Versuch)?
    func releasesProgress(of engine: any PlaybackEngine, attemptID: Int? = nil) -> Bool {
        guard let release = progressRelease,
              release.attemptID == (attemptID ?? playbackAttemptID),
              ObjectIdentifier(release.engine as AnyObject) == ObjectIdentifier(engine as AnyObject) else { return false }
        return true
    }

    /// **Die Abfrage beim Erfassen eines Messwerts:** Fortsetzregel und Freigabe. Alle Wege, die den Messwert einer
    /// Engine als Fortschritt festhalten (Schließen, Sperre, Verdrängung, Auslauf, Takt), fragen sie.
    ///
    /// Gesperrt ist nur, wo ein Start **läuft** (`didBeginPlayback`, erstes `.playing` verarbeitet) und die Freigabe
    /// noch fehlt. Vor dem ersten `.playing` gibt es keinen Start, der einen Messwert verfälschen könnte.
    func canCaptureProgress(of engine: any PlaybackEngine, attemptID: Int? = nil) -> Bool {
        shouldPersistProgress && (!didBeginPlayback || releasesProgress(of: engine, attemptID: attemptID))
    }

    /// Erteilt die Freigabe, wenn der Start noch der eigene ist: derselbe Versuch, dieselbe Engine, nichts verdrängt,
    /// Besitz und Lauf bestehen. Synchron — der Aufrufer springt und startet den Takt im selben Zug.
    func grantProgressRelease(for engine: any PlaybackEngine, attemptID: Int) -> Bool {
        guard isCurrentPlayback(attemptID, engine: engine) else { return false }
        progressRelease = ProgressRelease(attemptID: attemptID, engine: engine)
        notePlaybackBegan()
        return true
    }

    /// Erstes `.playing` je Beobachtung; `false`: verworfener Start (B-908 P4b, T1) — der Durchlauf endet, sonst entstünde ein Takt.
    func handleInitialPlaying(
        _ state: PlaybackState, handled: inout Bool, engine newEngine: any PlaybackEngine,
        probe: PlaybackStartupProbe?, episode: EpisodeAttemptToken?
    ) async -> Bool {
        guard state == .playing, !handled else { return true }
        handled = true
        return await beginFirstPlayback(engine: newEngine, probe: probe, episode: episode)
    }

    /// Das erste `.playing` eines Versuchs: Fortsetzposition anspringen und den Fortschrittstakt starten.
    /// Mit Folgenbindung (`episode`, jede Serienfolge) läuft `beginFirstBoundPlayback`, das nie auf das Fortschrittsbuch
    /// wartet; ohne Bindung (Film, Live) der Weg der Basis. **Die Speicherfreigabe fehlt während jedes Wartens** (Lesen des
    /// Standes) und wird erst erteilt, wo Sprung und Takt starten.
    func beginFirstPlayback(
        engine newEngine: any PlaybackEngine, probe: PlaybackStartupProbe?, episode: EpisodeAttemptToken?
    ) async -> Bool {
        let attemptID = playbackAttemptID
        didBeginPlayback = true
        // B-908 P5a (Klasse B): Beginn der Abspielrunde, synchron am Auslöser; `nil` bei geschlossenem Gate und für Nicht-Filme.
        let filmRound = FilmRoundStart(item: currentItem, holder: filmRounds)
        probe?.finish(outcome: .playing)
        noteFirstImageForArchive(engine: newEngine)
        if let episode {
            await beginFirstBoundPlayback(engine: newEngine, episode: episode)
            return true
        }
        // B-908 P4b: Film mit Titelstand-Zugang und offenem Lese-Tor; sonst der Weg der Basis.
        if let start = titleStart() {
            let began = await beginFirstTitlePlayback(start, engine: newEngine)
            // B-908 P5a (A3): Ein Film hebt seine Abschluss-Marke erst NACH der Startentscheidung auf — vorher gelesen,
            // würde die frisch jüngste Zeile mit dem Stand kurz vor dem Ende zum Fortsetzpunkt.
            if began { await liftFilmMarker(filmRound, attemptID: attemptID, engine: newEngine) }
            return began
        }
        let resume = activeResumePolicy == .automatic ? await savedResumePosition() : nil
        await resumeLookupObserver?()
        guard isCurrentPlayback(attemptID, engine: newEngine) else { return false }
        await liftFilmMarker(filmRound, attemptID: attemptID, engine: newEngine)
        // S-P der Basis: Wurde in der Lesepause geschlossen, gesperrt, verdrängt oder ersetzt, gibt es weder
        // Freigabe noch Sprung noch Takt.
        guard grantProgressRelease(for: newEngine, attemptID: attemptID) else { return false }
        if let resume { newEngine.seek(to: resume) }
        progressTask?.cancel()
        progressTask = startProgressTrackingIfNeeded(engine: newEngine)
        return true
    }
}

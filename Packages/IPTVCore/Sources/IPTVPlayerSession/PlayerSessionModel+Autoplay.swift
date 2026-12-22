import Foundation
import IPTVModels
import IPTVPlayback
import IPTVSync

/// Ende der Wiedergabe und Autoplay (unverändert aus `PlayerSessionModel.swift` verschoben, B-863:
/// Die Hauptdatei bleibt unter der Dateilängen-Grenze).
extension PlayerSessionModel {
    /// Natürliches Ende (A1). Nur Serienfolgen haben eines, und jede trägt seit B-931 eine Folgenbindung. `episode` ist
    /// die **bei Beobachtungsbeginn festgehaltene** Marke — nie neu gelesen: Wirkung nur, solange sie die
    /// lebende Bindung derselben Engine ist, höchstens einmal je Abspielrunde. Ohne Marke (Film, Live) oder mit einer
    /// entwerteten (etwa im Zwischenfenster nach dem Wechsel) bewirkt ein Ende nichts. „Gesehen“ geht ins Buch, das alle
    /// Fortschrittsschreiber dieser Sitzung ordnet. **Synchron:** Die Sitzung wartet nie auf das Schreiben;
    /// ein hängender Schreiber hält die Zustandsschleife nicht an.
    func handlePlaybackEnded(
        _ episode: EpisodeAttemptToken?, isAutoplayEnabled: Bool, endedEngine: (any PlaybackEngine)? = nil
    ) {
        guard let token = episode, isLive(token, engine: endedEngine),
              PlaybackEndedGate.acceptsEnded(engine?.playbackTime),
              let attempt = segmentRuntime.attempt, !attempt.didComplete
        else { return }
        let suppressAutoplay = suppressesEndOfEpisodeAutoplay
        segmentRuntime.attempt?.didComplete = true
        // Abgeschlossen: Nach der Abdeckung startet keine Abschnittsarbeit mehr.
        segmentRuntime.attempt?.resumesWorkAfterCover = false
        revokeSegmentWork()
        progressTask?.cancel()
        progressTask = nil
        attempt.ledger.finish()
        guard engine?.state == .ended else { return }
        guard isAutoplayEnabled, let queue = autoplayQueue else { return }
        if let next = queue.next(after: currentItem.streamID, requiresLocalPlayback: source == nil) {
            if suppressAutoplay {
                // „Abbrechen“ galt für die ganze Folge: nur der Knopf, keine Zählung.
                segmentRuntime.attempt?.showsEndButton = true
                // Unter der Abdeckung zeigt erst die Freigabe den Knopf (`resumeEpisodeSegmentsAfterCover`).
                if !intentState.isCovered {
                    publishSkipOffer(.nextEpisode(countdown: false, postCreditsScene: false))
                }
            } else {
                autoplayPrompt = next
            }
        } else if !suppressAutoplay {
            attachedDependencies.onDismissRequested()
        }
    }

    /// `.playing` nach dem Ende: gebunden neu anbieten (Nutzerentscheid 2026-11-27), sonst (Film, Live) nur den Takt
    /// wie in der Basis. `episode` ist die zu Beginn der Beobachtung festgehaltene Bindung — eine inzwischen entwertete
    /// startet nichts, auch keinen ungebundenen Takt. Das Reaktivieren einer Serienfolge läuft seit B-931 nur über das
    /// Buch (`resumeEpisodeAfterEnd`).
    func resumePlaybackAfterEnd(_ episode: EpisodeAttemptToken?, engine resumed: any PlaybackEngine) async {
        if let episode {
            resumeEpisodeAfterEnd(episode, engine: resumed)
            return
        }
        let attemptID = playbackAttemptID
        guard isCurrentPlayback(attemptID, engine: resumed) else { return }
        autoplayPrompt = nil
        progressTask = startProgressTrackingIfNeeded(engine: resumed)
    }

    func cancelLiveStreamStartupWatchIfPlaybackStarted(_ state: PlaybackState) {
        guard state == .playing else { return }
        if liveStreamStartupTask != nil {
            watchdogLogger.info(
                "watchdog-disarmed-by-playing attempt=\(self.playbackAttemptID, privacy: .public)"
            )
        }
        cancelLiveStreamStartupWatch()
    }

    public func cancelAutoplayAndDismiss() {
        autoplayPrompt = nil
        attachedDependencies.onDismissRequested()
    }
}

import Foundation
import IPTVModels

/// Bildet einen Rohzustand des VLC-Players auf den sichtbaren Zustand der Engine ab — und auf die
/// Aktionen, die dabei auszuführen sind (B-930 D1). Die Abbildung stammt aus
/// `VLCPlaybackEngine.handleStateChanged` (B-604, B-509, B-810).
///
/// **Warum getrennt** (A4): Dieselbe Folge sichtbarer Zustände kommt mit verschiedenen Aktionen
/// vor. `.playing` und `.buffering` bei laufendem Bild zeigen beide „spielt", aber nur `.playing`
/// stellt nach einem Neuansatz Tempo und Spuren wieder her; ein `esAdded` ändert den Zustand gar
/// nicht und stößt doch die Sprachwahl an. Wer nur den Zustand vergliche, sähe diesen Unterschied
/// nicht. Spätere Player tauschen die Quelle des Rohzustands, nicht diese Abbildung.
///
/// **Reihenfolge am Aufruf:** Die Aktionen laufen in der gelieferten Reihenfolge; `.publishState`
/// steht darin. Bei `.paused` friert zuerst die Ersatzuhr ein, dann erscheint `.paused` — so war es
/// vor der Auslagerung; `rememberCredibleTime` folgt danach, denn es liest die Uhr, und die richtet
/// sich nach dem Zustand (pausiert: keine Ersatzuhr).
public enum VLCStateReduction {
    public enum Action: Sendable, Equatable {
        /// Den sichtbaren Zustand (`Reduction.state`) veröffentlichen. Steht im Ablauf an der Stelle,
        /// an der es vorher geschah — bei `.paused` NACH dem Einfrieren der Ersatzuhr.
        case publishState
        /// Tempo und Spuren nach einem Neuansatz wiederherstellen (einmal je Neuansatz).
        case restoreAfterRecovery
        case resumeWallClock
        case freezeWallClock
        case applyVideoGravity
        /// Letzte glaubwürdige Position merken, solange VLC eine liefert.
        case rememberCredibleTime
        /// Gemerkte Serien-Spur oder Sprachvorgabe anwenden (B-810/B-811).
        case applyPreferredAudio
        /// Ende prüfen (`PlaybackEndDecision`) — der Zustand folgt aus dem Urteil.
        case evaluateEnd
    }

    public struct Reduction: Sendable, Equatable {
        /// Der neue sichtbare Zustand; `nil` = bleibt, wie er ist. Veröffentlicht wird er durch die
        /// Aktion `.publishState` — an ihrer Stelle im Ablauf, nicht vorab.
        public let state: PlaybackState?
        public let actions: [Action]

        public init(state: PlaybackState?, actions: [Action] = []) {
            self.state = state
            self.actions = actions
        }
    }

    /// - Parameters:
    ///   - current: Der bisherige sichtbare Zustand. `.ended` ist terminal bis zum nächsten
    ///     `load()` (B-604): VLC meldet danach Nachzügler, und keiner darf das Ende überschreiben.
    ///   - raw: Der Rohzustand, **nach dem Hop** vom Player gelesen.
    ///   - effectivelyPlaying: `isPlaying || hasVideoOut` — manche Streams halten trotz laufendem
    ///     Bild `isPlaying == false` (B-509).
    ///   - failureMessage: Text für einen Fehlerzustand (lokalisiert in der App, nicht im Paket).
    public static func reduce(
        current: PlaybackState,
        raw: ArchiveSeamlessSwitch.RawState,
        effectivelyPlaying: Bool,
        failureMessage: String
    ) -> Reduction {
        guard current != .ended else { return Reduction(state: nil) }
        switch raw {
        case .playing:
            return Reduction(state: .playing, actions: [
                .publishState, .restoreAfterRecovery, .resumeWallClock, .applyVideoGravity,
                .rememberCredibleTime, .applyPreferredAudio
            ])
        case .buffering:
            let resolved = PlaybackStateResolver.resolve(.buffering, engineIsPlaying: effectivelyPlaying)
            guard resolved == .playing else { return Reduction(state: resolved, actions: [.publishState]) }
            // Bewusst ohne `restoreAfterRecovery`: Das gehört dem echten `.playing`.
            return Reduction(state: resolved, actions: [
                .publishState, .resumeWallClock, .applyVideoGravity, .rememberCredibleTime, .applyPreferredAudio
            ])
        case .paused:
            return Reduction(state: .paused, actions: [.freezeWallClock, .publishState, .rememberCredibleTime])
        case .error:
            return Reduction(state: .failed(.loadFailed(failureMessage)), actions: [.publishState])
        case .ended:
            return Reduction(state: nil, actions: [.evaluateEnd])
        case .tracksChanged:
            // Spuren können nachgereicht werden, bevor `.playing` erneut kommt (B-810, PR #528).
            return Reduction(state: nil, actions: [.applyPreferredAudio])
        case .opening, .stopped, .other:
            return Reduction(state: nil)
        }
    }
}

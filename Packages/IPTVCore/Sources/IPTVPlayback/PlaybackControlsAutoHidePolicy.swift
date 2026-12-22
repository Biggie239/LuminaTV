import Foundation
import IPTVModels

/// Gemeinsame Regeln für Auto-Hide der Phone-Player-Controls (VLC und AVKit-Overlay).
///
/// Pure Entscheidung ohne Timer — Views starten den Sleep nur, wenn hier `true` zurückkommt.
public enum PlaybackControlsAutoHidePolicy: Sendable {
    /// Ob nach Interaktion ein Auto-Hide-Timer laufen darf.
    ///
    /// Bedingungen (wie VLC-Pfad): Controls sichtbar, Wiedergabe läuft, kein aktives Scrubbing,
    /// kein offenes Sheet/Panel.
    public static func shouldScheduleHide(
        controlsVisible: Bool,
        playbackState: PlaybackState,
        isScrubbing: Bool,
        isSheetOpen: Bool = false
    ) -> Bool {
        guard controlsVisible else { return false }
        guard playbackState == .playing else { return false }
        guard !isScrubbing else { return false }
        guard !isSheetOpen else { return false }
        return true
    }

    /// Seek-Ziel für ±Skip — klemmend an Dauer, sonst freier Offset.
    public static func skipTarget(
        position: TimeInterval,
        delta: TimeInterval,
        duration: TimeInterval?
    ) -> TimeInterval {
        PlaybackTime.clampedSeekTarget(position + delta, duration: duration)
    }
}

import Foundation

/// Entscheidet, ob ein Engine-`.ended` als echtes Titelende zählt (B-812).
///
/// Manche VOD-Streams melden unter VLCKit mitten in der Folge `.ended`. Ohne Gegenprobe
/// startet dann der Autoplay-Countdown und die Folge gilt als gesehen. Liegt eine bekannte
/// Laufzeit vor und die Position ist klar davor, gilt das Signal als Fehlalarm.
public enum PlaybackEndedGate: Sendable {
    /// Dieselbe Schwelle wie der Fortschritts-Abschluss (`WatchProgressRepository`).
    public static let nearEndThreshold = 0.95

    /// - Unbekannte Dauer oder Position → dem Engine-Signal vertrauen (kein Scrubber, Live-nah).
    /// - Bekannte Dauer und Position > 0 → nur nahe am Ende akzeptieren.
    public static func acceptsEnded(
        position: TimeInterval?,
        duration: TimeInterval?,
        threshold: Double = nearEndThreshold
    ) -> Bool {
        guard let duration, duration.isFinite, duration > 0 else { return true }
        guard let position, position.isFinite, position > 0 else { return true }
        return position >= duration * threshold
    }

    public static func acceptsEnded(
        _ time: PlaybackTime?,
        threshold: Double = nearEndThreshold
    ) -> Bool {
        acceptsEnded(position: time?.position, duration: time?.duration, threshold: threshold)
    }
}

import IPTVModels

/// Normalisiert widersprüchliche Zustandsmeldungen einer Wiedergabe-Engine, ohne deren
/// engine-spezifische Implementierung in die UI zu tragen.
public enum PlaybackStateResolver {
    /// VLCKit kann während bereits laufender Wiedergabe weiterhin `.buffering` melden. In diesem
    /// Fall ist der tatsächliche Wiedergabestatus autoritativ; alle anderen Zustände bleiben
    /// unverändert.
    public static func resolve(
        _ reportedState: PlaybackState,
        engineIsPlaying: Bool
    ) -> PlaybackState {
        guard reportedState == .buffering, engineIsPlaying else { return reportedState }
        return .playing
    }
}

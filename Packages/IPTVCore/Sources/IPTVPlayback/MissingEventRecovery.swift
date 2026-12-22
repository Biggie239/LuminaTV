import Foundation

/// **Fängt verlorene Anfangsereignisse auf** (B-930 D2-1, Plan V3.4, M5b): Rund 1 % der
/// Medienwechsel liefern unter 4.x gar keine Ereignisse. Kommt 2 s nach einem eigenen Start weder
/// `opening` noch `playing`, liest die Engine auf dem Hauptthread Player-Zustand, Medienbindung
/// und den Zuwachs der Statistik. Spielt der Player nachweislich, wird für diese Epoche
/// `.playing` synthetisiert; sonst greift die bestehende Startfrist der Sitzung.
///
/// Reine Entscheidung. **Schreibstelle:** Die Epoche des Auftrags wird hier gegen die aktuelle
/// verglichen — eine Antwort, die zu einem ersetzten Lauf gehört, ergibt `.discard`.
public enum MissingEventRecovery {
    public enum ObservedState: Sendable, Equatable {
        case nothingSpecial, opening, playing, paused, stopping, stopped, error
    }

    public enum Decision: Sendable, Equatable {
        /// Der Auftrag gehört zu einem ersetzten Lauf: nichts tun.
        case discard
        /// Ereignisse sind eingetroffen oder die Frist läuft noch.
        case noActionNeeded
        /// Spielt nachweislich: `.playing` für diese Epoche synthetisieren.
        case synthesizePlaying
        /// Kein Beleg: die Startfrist der Sitzung entscheidet.
        case leaveToStartDeadline
    }

    public static let deadline: TimeInterval = 2

    /// Was die Engine auf dem Hauptthread gelesen hat.
    public struct Evidence: Sendable, Equatable {
        public var playerState: ObservedState
        /// `player.media === activeVLCMedia`
        public var mediaIsBound: Bool
        public var readBytesGain: Int
        public var displayedPicturesGain: Int

        public init(playerState: ObservedState, mediaIsBound: Bool, readBytesGain: Int, displayedPicturesGain: Int) {
            self.playerState = playerState
            self.mediaIsBound = mediaIsBound
            self.readBytesGain = readBytesGain
            self.displayedPicturesGain = displayedPicturesGain
        }
    }

    public static func decide(
        scheduledEpoch: Int, currentEpoch: Int, sinceOwnStart: TimeInterval,
        sawOpeningOrPlaying: Bool, evidence: Evidence
    ) -> Decision {
        guard scheduledEpoch == currentEpoch else { return .discard }
        guard !sawOpeningOrPlaying, sinceOwnStart.isFinite, sinceOwnStart >= deadline else { return .noActionNeeded }
        let grew = evidence.readBytesGain > 0 || evidence.displayedPicturesGain > 0
        if evidence.playerState == .playing, evidence.mediaIsBound, grew { return .synthesizePlaying }
        return .leaveToStartDeadline
    }
}

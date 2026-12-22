import Foundation

/// Entscheidet, was die VLC-Engine mit dem Ende eines Wiedergabelaufs tut (B-930, V1.3).
///
/// Die Funktion steht in `PlaybackEndDecision+RunEnd.swift`: `decideRunEnd` urteilt über Ende,
/// Neuansatz oder Fehler. Die frühere Fassung für VLCKit 3.7.4 (`decide`, „Fehlalarm, weiterspielen")
/// ist mit D2-3 entfallen — unter 4.x ist ein unaufgefordertes `Stopping` endgültig, `play()` danach
/// startet das Medium von vorn (D0b Punkt 1). Ein Fehlalarm lässt sich dort nicht zurücknehmen; es
/// gibt nur Ende, gedeckelten Neuansatz oder Fehler.
public enum PlaybackEndDecision: Sendable {}

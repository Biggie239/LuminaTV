import Foundation

/// **Fortsetzen-Entscheidung über Fassungen** (B-908 P3, reine Funktion; Verbraucher folgt in P4/P5).
///
/// Was beim Start einer Fassung mit dem Stand des Titels geschieht (§19 K13, Nutzerentscheid
/// 2026-11-25): gleiche Uhrzeit im Film; weicht die Dauer um mehr als 10 % ab, **kein** automatisches
/// Fortsetzen, sondern ein Angebot „Fortsetzen bei ‹Zeit›".
public enum TitleResume: Sendable, Equatable {
    case none
    /// Automatisch an dieser Stelle fortsetzen.
    case resume(atSeconds: Double)
    /// Von vorn starten; die Stelle als Angebot zeigen.
    case offer(atSeconds: Double)
}

/// K13 als reine Funktion.
enum TitleResumeDecision {
    /// Abweichung der Dauer, ab der nicht mehr automatisch fortgesetzt wird.
    static let durationTolerance = 0.10

    static func decide(
        authoritative: WatchProgressSnapshot?, playingStreamID: String, playingDuration: Double?
    ) -> TitleResume {
        guard let authoritative, !authoritative.finished, authoritative.positionSeconds > 0 else { return .none }
        if authoritative.streamID == playingStreamID { return .resume(atSeconds: authoritative.positionSeconds) }
        // Ohne belegte Dauer auf einer der Seiten gibt es keine belegte Abweichung.
        guard let target = playingDuration, target.isFinite, target > 0,
              authoritative.durationSeconds.isFinite, authoritative.durationSeconds > 0
        else { return .resume(atSeconds: authoritative.positionSeconds) }
        let deviation = abs(authoritative.durationSeconds - target) / max(authoritative.durationSeconds, target)
        return deviation > durationTolerance
            ? .offer(atSeconds: authoritative.positionSeconds)
            : .resume(atSeconds: authoritative.positionSeconds)
    }
}

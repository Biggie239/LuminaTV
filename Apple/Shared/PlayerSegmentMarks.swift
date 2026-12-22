import Foundation
import IPTVPlayback
import SwiftUI

// B-898 R9-7 (PR B): Die Markierung von Intro, Rückblick und Abspann auf der Spulleiste der VLC-Bedienung.
//
// **Nur lesend gegenüber der Sitzung.** Die Sitzung veröffentlicht die geprüften Abschnitte (`episodeSegmentMarks`,
// PR A); diese Datei reicht sie über die Umgebung an die zwei Spulleisten (`PhonePlayerOverlay`, `TVPlayerOverlay`) und
// schreibt nichts zurück. Die Umgebung umgeht die drei Durchreich-Stationen (`VLCPlayerControls` und die Anbindungsdateien),
// die gesperrt sind. Gesetzt wird sie an genau einer Stelle (`PlayerScreen`), gelesen nur in den zwei Overlays.
//
// Jugendschutz: Die Sitzung räumt die Marken bei Abdeckung, Sperre, Wechsel, Übergabe und Ende selbst (Riegel 1 und 2);
// dieser Modifier ist der dritte Riegel und greift im selben Zeichnen, in dem das Tor abdeckt (`PlayerSegmentMarksRule`).

/// Die reinen Regeln der Darstellung, getrennt von der Ansicht, damit sie ohne Bühne prüfbar sind.
enum PlayerSegmentMarksRule {
    /// Unter dem Jugendschutz-Tor (Abdeckung) gibt es keine Marken, auch wenn die Sitzung noch welche trägt.
    static func shown(_ marks: EpisodeSegmentMarks, isCovered: Bool) -> EpisodeSegmentMarks {
        isCovered ? .none : marks
    }

    /// Die Bereiche, die eine Spulleiste zeichnet: keine bei Live (und damit zeitversetzt) und keine ohne bekannte, positive
    /// Dauer. Sonst die Anteile der Marken.
    static func spans(_ marks: EpisodeSegmentMarks, isLive: Bool, duration: TimeInterval?) -> [Range<Double>] {
        guard !isLive, let duration, duration.isFinite, duration > 0 else { return [] }
        return marks.spans
    }

#if DEBUG
    /// Meldung der Messnaht (nur Debug): die gezeichneten Anteile als Text, „leer“ ohne Bereiche.
    static func report(_ spans: [Range<Double>]) -> String {
        guard !spans.isEmpty else { return "leer" }
        return spans.map { String(format: "%.4f-%.4f", $0.lowerBound, $0.upperBound) }.joined(separator: ",")
    }
#endif
}

private struct PlayerSegmentMarksKey: EnvironmentKey {
    static let defaultValue = EpisodeSegmentMarks.none
}

extension EnvironmentValues {
    /// Die Marken der laufenden Folge für die Spulleiste; ohne Wert leer (Prüfstand, Film, Live, Vorschau).
    var playerSegmentMarks: EpisodeSegmentMarks {
        get { self[PlayerSegmentMarksKey.self] }
        set { self[PlayerSegmentMarksKey.self] = newValue }
    }
}

extension View {
    /// Setzt die Marken für alle Spulleisten darunter; abgedeckt zeigt es keine (`PlayerSegmentMarksRule.shown`).
    func playerSegmentMarks(_ marks: EpisodeSegmentMarks, isCovered: Bool) -> some View {
        environment(\.playerSegmentMarks, PlayerSegmentMarksRule.shown(marks, isCovered: isCovered))
    }
}

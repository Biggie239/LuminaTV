import Foundation
import IPTVModels

/// Plausibilität und Sichtfenster für überspringbare Abschnitte (B-907, Plan 3.5 und 11/A3, A6).
///
/// Alle Zahlen sind benannte Konstanten, damit Tests und Messung dieselben Werte sehen. Die Politik
/// ist rein (keine Uhr, kein Zustand); den Ablauf über die Zeit führt `SkipOfferState`.
public enum SkipSegmentPolicy {
    /// Kürzester glaubwürdiger Intro-/Rückblick-Abschnitt in Sekunden.
    public static let minimumSkipLength: TimeInterval = 5
    /// Längster glaubwürdiger Intro-/Rückblick-Abschnitt in Sekunden (10 Minuten).
    public static let maximumSkipLength: TimeInterval = 600
    /// Das Angebot verschwindet so viele Sekunden vor `end` — dahinter lohnt kein Knopf mehr.
    public static let visibleLeadOut: TimeInterval = 3
    /// Sprungziel (= `end`) muss bei bekannter Dauer darunter liegen; das Ende-Tor arbeitet mit
    /// 95 % (`PlaybackEndedGate`), 90 % hält Abstand davon.
    public static let maximumTargetFraction = 0.9
    /// Intro/Rückblick müssen bei bekannter Dauer in der ersten Hälfte beginnen.
    public static let introLatestStartFraction = 0.5
    /// Der Abspann muss bei bekannter Dauer in der zweiten Hälfte beginnen.
    public static let outroEarliestStartFraction = 0.5
    /// Ein Abspann darf die Laufzeit um so viele Sekunden überschreiten (belegt durch die Messung).
    public static let outroEndTolerance: TimeInterval = 10
    /// Endet der Abspann mehr als so viele Sekunden vor der Dauer, folgt eine Szene danach.
    public static let postCreditsSceneThreshold: TimeInterval = 30
    /// Mindest-Restlaufzeit für die Zählung vor dem Folgenwechsel.
    public static let countdownMinimumRemaining: TimeInterval = 15
    /// Länge der Zählung vor dem Folgenwechsel; sie muss vollständig in das Sichtfenster des
    /// Abspann-Knopfs passen, sonst startet sie nicht.
    public static let countdownLength = TimeInterval(AutoplayCountdownState.defaultDuration)
    /// Längste Sperre nach „Überspringen“ in Takten; bei 1-Hz-Takt entspricht ein Takt einer Sekunde.
    public static let maximumLockTicks = 10

    /// Ist der Abschnitt zur (ggf. unbekannten) Dauer plausibel? Dauer ≤ 0 oder nicht endlich gilt
    /// als unbekannt.
    public static func isPlausible(_ segment: SkipSegment, duration: TimeInterval?) -> Bool {
        let known = knownDuration(duration)
        switch segment.kind {
        case .intro, .recap:
            let length = segment.end - segment.start
            guard length >= minimumSkipLength, length <= maximumSkipLength else { return false }
            guard let known else { return true }
            return segment.start < known * introLatestStartFraction
                && segment.end < known * maximumTargetFraction
        case .outro:
            guard let known else { return false }
            return segment.start >= known * outroEarliestStartFraction
                && segment.end <= known + outroEndTolerance
        }
    }

    /// Die geprüften Abschnitte einer Folge (B-907, Lesezugang R9-7): plausibel zur Dauer, nach Beginn sortiert; bei
    /// Überlappung gewinnt der frühere Beginn, der spätere beginnt erst, wo der frühere endet. Angrenzende Abschnitte
    /// bleiben getrennt. Das ist die eine Wahrheit für Knopf (`SkipOfferState`) und Markierung (`EpisodeSegmentMarks`);
    /// ob ein Abspann ohne nächste Folge angeboten wird, entscheidet der Aufrufer.
    public static func verified(_ segments: [SkipSegment], duration: TimeInterval?) -> [SkipSegment] {
        let plausible = segments
            .filter { isPlausible($0, duration: duration) }
            .sorted { $0.start < $1.start }
        var result: [SkipSegment] = []
        var coveredUntil = -Double.infinity
        for segment in plausible {
            let start = max(segment.start, coveredUntil)
            coveredUntil = max(coveredUntil, segment.end)
            guard start < segment.end, let clipped = SkipSegment(kind: segment.kind, start: start, end: segment.end) else {
                continue
            }
            result.append(clipped)
        }
        return result
    }

    /// Sichtbar von `start` bis `end − visibleLeadOut` (rechts offen).
    public static func isVisible(_ segment: SkipSegment, at position: TimeInterval) -> Bool {
        position >= segment.start && position < segment.end - visibleLeadOut
    }

    /// Szene nach dem Abspann: `outro.end` liegt mehr als `postCreditsSceneThreshold` vor der
    /// bekannten Dauer. Ohne bekannte Dauer: nein.
    public static func hasPostCreditsScene(outro: SkipSegment, duration: TimeInterval?) -> Bool {
        guard let known = knownDuration(duration) else { return false }
        return outro.end < known - postCreditsSceneThreshold
    }

    static func knownDuration(_ duration: TimeInterval?) -> TimeInterval? {
        guard let duration, duration.isFinite, duration > 0 else { return nil }
        return duration
    }
}

import Foundation
import IPTVModels

/// Die geprüften Abschnitte einer Folge als Anteile an ihrer Dauer — der Lesezugang für die Spulleiste
/// (B-898 R9-7, PR A). Reiner Wert ohne Uhr; die Sitzung veröffentlicht ihn nur für die laufende, freigegebene,
/// nicht abgedeckte Folge. Sekundenwerte verlassen die Sitzung nicht.
///
/// - Geprüft heißt dieselbe Auswahl wie beim Knopf (`SkipSegmentPolicy.verified`), gerechnet gegen die
///   tatsächliche endliche Dauer. Der Abspann wird auch ohne nächste Folge markiert (Nutzerentscheid E4); bei
///   Überlappung gewinnt der frühere Abschnitt (E5).
/// - Ohne endliche, positive Dauer ist der Wert leer. Ein Abspann, der über das Ende hinausreicht, endet bei 1.
/// - Es gibt genau einen Bauweg von außen (`init(segments:duration:)`); er kanonisiert. Ein von Hand gebauter,
///   ungeprüfter Wert ist nicht möglich.
public struct EpisodeSegmentMarks: Sendable, Equatable {
    /// Eine Markierung: Art und Lage als Anteil an der Dauer, `0 ≤ start < end ≤ 1`, endlich.
    public struct Mark: Sendable, Equatable {
        public let kind: SkipSegmentKind
        public let start: Double
        public let end: Double
    }

    /// Eine Dauer, die um weniger als so viele Sekunden von der Rechengrundlage abweicht, gilt als dieselbe
    /// (Beruhigung des Nenners, siehe `updated`).
    public static let settleTolerance: TimeInterval = 1

    /// Aufsteigend nach Beginn, ohne Überlappung, höchstens drei.
    public let marks: [Mark]
    /// Die Dauer, gegen die die Anteile gerechnet wurden; 0 beim leeren Wert.
    private let basis: TimeInterval
    /// Was ausgewählt wurde (Art und ob am Ende der Dauer gekappt); nur zum Erkennen einer geänderten Auswahl.
    private let shape: [Shape]

    private struct Shape: Equatable {
        let kind: SkipSegmentKind
        let clippedAtEnd: Bool
    }

    /// Ein geprüfter, auf die Dauer gekappter Abschnitt in Sekunden.
    private struct Pick {
        let kind: SkipSegmentKind
        let start: TimeInterval
        let end: TimeInterval
        let clippedAtEnd: Bool
    }

    /// Der leere Wert: keine Marken.
    public static let none = EpisodeSegmentMarks(marks: [], basis: 0, shape: [])

    public var isEmpty: Bool { marks.isEmpty }

    /// Dieselben Marken als schlichte Anteilsbereiche für den Balken.
    public var spans: [Range<Double>] { marks.map { $0.start..<$0.end } }

    /// Normiert die Abschnitte gegen die Dauer. Fehlt eine endliche, positive Dauer, ist das Ergebnis leer.
    public init(segments: EpisodeSegments, duration: TimeInterval?) {
        guard let known = SkipSegmentPolicy.knownDuration(duration) else {
            self = .none
            return
        }
        self = Self.make(Self.picks(segments, known: known), denominator: known)
    }

    private init(marks: [Mark], basis: TimeInterval, shape: [Shape]) {
        self.marks = marks
        self.basis = basis
        self.shape = shape
    }

    /// Rechnet neu. **Auswahl, Plausibilität, Überlappung und Kappen gelten immer gegen die aktuelle Dauer**, genau wie
    /// beim Knopf. Nur die Anteile werden beruhigt: Bleibt die Auswahl (Arten und Kappung am Ende) gleich und weicht
    /// die Dauer um weniger als `settleTolerance` von der bisherigen Rechengrundlage ab, wird weiter durch diese geteilt.
    /// So kippt ein Zittern an einer Rundungsgrenze die Anteile nicht. Ändert sich die Auswahl, gilt die aktuelle
    /// Dauer. Ohne endliche, positive Dauer ist das Ergebnis leer.
    public func updated(segments: EpisodeSegments, duration: TimeInterval?) -> EpisodeSegmentMarks {
        guard let known = SkipSegmentPolicy.knownDuration(duration) else { return .none }
        let picks = Self.picks(segments, known: known)
        let shapes = picks.map { Shape(kind: $0.kind, clippedAtEnd: $0.clippedAtEnd) }
        if basis > 0, abs(known - basis) < Self.settleTolerance, shapes == shape {
            let calmed = Self.make(picks, denominator: basis)
            if calmed.marks.count == picks.count { return calmed }
        }
        return Self.make(picks, denominator: known)
    }

    private static func picks(_ segments: EpisodeSegments, known: TimeInterval) -> [Pick] {
        SkipSegmentPolicy.verified(segments.all, duration: known).compactMap { segment in
            guard segment.start < known else { return nil }
            return Pick(
                kind: segment.kind, start: segment.start, end: min(segment.end, known),
                clippedAtEnd: segment.end > known
            )
        }
    }

    private static func make(_ picks: [Pick], denominator: TimeInterval) -> EpisodeSegmentMarks {
        var marks: [Mark] = []
        for pick in picks {
            let start = pick.start / denominator
            // Ein an der aktuellen Dauer gekappter Endpunkt ist exakt 1, auch bei beruhigtem Nenner.
            let end = pick.clippedAtEnd ? 1 : min(pick.end / denominator, 1)
            guard start.isFinite, end.isFinite, start >= 0, start < end else { continue }
            marks.append(Mark(kind: pick.kind, start: start, end: end))
        }
        guard !marks.isEmpty else { return .none }
        return EpisodeSegmentMarks(
            marks: marks, basis: denominator,
            shape: picks.map { Shape(kind: $0.kind, clippedAtEnd: $0.clippedAtEnd) }
        )
    }
}

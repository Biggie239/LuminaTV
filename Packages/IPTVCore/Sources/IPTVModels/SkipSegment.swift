import Foundation

/// Art eines überspringbaren Abschnitts einer Serienfolge (B-907).
public enum SkipSegmentKind: String, Sendable, Equatable, Hashable, CaseIterable {
    case intro
    case recap
    case outro
}

/// Ein Abschnitt einer Folge in Sekunden ab Folgenbeginn.
///
/// Der Initializer kanonisiert: Nicht endliche, negative oder umgekehrte Werte ergeben `nil` —
/// ein `SkipSegment` mit `start < end` und `start >= 0` ist damit immer wohlgeformt. Ob der
/// Abschnitt zur Laufzeit der Folge passt, prüft erst `SkipSegmentPolicy` (Plausibilität).
public struct SkipSegment: Sendable, Equatable {
    public let kind: SkipSegmentKind
    public let start: TimeInterval
    public let end: TimeInterval

    public init?(kind: SkipSegmentKind, start: TimeInterval, end: TimeInterval) {
        guard start.isFinite, end.isFinite, start >= 0, start < end else { return nil }
        self.kind = kind
        self.start = start
        self.end = end
    }
}

/// Die geprüften Abschnitte einer Folge samt Zahl der Meldungen je Abschnitt.
///
/// `submissionCount` ist KEIN Qualitätsmaß, sondern nur Rohinformation (die `confidence` des
/// Dienstes ist bei einer einzelnen Meldung wertlos, siehe Messung 2026-11-25). Ein Abschnitt in
/// einem Feld der falschen Art wird verworfen; negative Zähler werden zu `nil`.
public struct EpisodeSegments: Sendable, Equatable {
    public let intro: SkipSegment?
    public let recap: SkipSegment?
    public let outro: SkipSegment?
    public let introSubmissionCount: Int?
    public let recapSubmissionCount: Int?
    public let outroSubmissionCount: Int?

    public init(
        intro: SkipSegment? = nil,
        recap: SkipSegment? = nil,
        outro: SkipSegment? = nil,
        introSubmissionCount: Int? = nil,
        recapSubmissionCount: Int? = nil,
        outroSubmissionCount: Int? = nil
    ) {
        self.intro = intro?.kind == .intro ? intro : nil
        self.recap = recap?.kind == .recap ? recap : nil
        self.outro = outro?.kind == .outro ? outro : nil
        self.introSubmissionCount = Self.canonical(count: introSubmissionCount)
        self.recapSubmissionCount = Self.canonical(count: recapSubmissionCount)
        self.outroSubmissionCount = Self.canonical(count: outroSubmissionCount)
    }

    /// Keine Abschnitte vorhanden (Dienst kennt die Folge nicht oder alles verworfen).
    public var isEmpty: Bool { intro == nil && recap == nil && outro == nil }

    /// Alle vorhandenen Abschnitte, Reihenfolge Intro, Rückblick, Abspann.
    public var all: [SkipSegment] { [intro, recap, outro].compactMap { $0 } }

    private static func canonical(count: Int?) -> Int? {
        guard let count, count >= 0 else { return nil }
        return count
    }
}

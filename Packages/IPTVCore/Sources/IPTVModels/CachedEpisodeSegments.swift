import Foundation
import SwiftData

/// Was der Abschnittsdienst zuletzt zu einer Folge geantwortet hat (B-907).
public enum EpisodeSegmentsResultKind: String, Sendable, Equatable, CaseIterable {
    /// Mindestens ein brauchbarer Abschnitt.
    case found
    /// Der Dienst kennt die Folge nicht oder hat keine Abschnitte (auch: Film).
    case notFound
    /// Der Dienst hat die Anfrage als ungültig abgelehnt (HTTP 400).
    case invalid
}

/// Lokaler Zwischenspeicher der Abschnittsmarken (Intro, Rückblick, Abspann) je Folge (B-907, Plan 3.2/3.4) —
/// **nicht verdrahtet** bis PR 5. Dieselben Regeln wie `CachedMDBListRating`: nie über CloudKit synchronisiert
/// (Regel 3), reiner Lesecache, jederzeit neu befüllbar, kein `@Attribute(.unique)`, am Ende von `localTypes`.
///
/// **Eine Zeile je Inhaltsidentität** (`sourceID`, `streamID`) mit der **Referenz**, für die die Marken gelten
/// (`imdbID` der Serie, Staffel, Folge). Marken dürfen nur bei **identischer** Referenz ausgegeben werden
/// (Plan 11, A5): Wer die Zeile liest, vergleicht die volle Referenz.
///
/// `boundFromTrustedContext`: Die Bindung stammt aus einem vertrauenswürdigen Start. Nur solche Starts
/// binden überhaupt; das Feld hält fest, dass ein Start **ohne** Kontext (Home-Rückfall, Download, PiP)
/// die gespeicherte Bindung lesen darf.
@Model
public final class CachedEpisodeSegments {
    #Index<CachedEpisodeSegments>([\.sourceID, \.streamID], [\.fetchedAt])

    public var sourceID: UUID = UUID()
    public var streamID: String = ""

    // Referenz
    public var imdbID: String = ""
    public var season: Int = 0
    public var episode: Int = 0

    // Marken in Sekunden ab Folgenbeginn; nur Werte, die `SkipSegment` kanonisiert hat.
    public var introStart: Double?
    public var introEnd: Double?
    public var introSubmissionCount: Int?
    public var recapStart: Double?
    public var recapEnd: Double?
    public var recapSubmissionCount: Int?
    public var outroStart: Double?
    public var outroEnd: Double?
    public var outroSubmissionCount: Int?

    /// `no_intro`/`no_recap`/`no_outro` des Dienstes: „diese Folge hat keinen …“. `nil` heißt unbekannt.
    public var noIntro: Bool?
    public var noRecap: Bool?
    public var noOutro: Bool?

    /// `EpisodeSegmentsResultKind.rawValue` — `#Predicate` kann keine Enums vergleichen.
    public var resultKindRawValue: String = EpisodeSegmentsResultKind.notFound.rawValue
    public var boundFromTrustedContext: Bool = true
    public var fetchedAt: Date = Date()

    public init(
        sourceID: UUID = UUID(),
        streamID: String = "",
        imdbID: String = "",
        season: Int = 0,
        episode: Int = 0,
        resultKind: EpisodeSegmentsResultKind = .notFound,
        boundFromTrustedContext: Bool = true,
        fetchedAt: Date = Date()
    ) {
        self.sourceID = sourceID
        self.streamID = streamID
        self.imdbID = imdbID
        self.season = season
        self.episode = episode
        self.resultKindRawValue = resultKind.rawValue
        self.boundFromTrustedContext = boundFromTrustedContext
        self.fetchedAt = fetchedAt
    }

    /// Unbekannte Rohwerte (spätere Fassung) zählen als „nichts gefunden“.
    public var resultKind: EpisodeSegmentsResultKind {
        get { EpisodeSegmentsResultKind(rawValue: resultKindRawValue) ?? .notFound }
        set { resultKindRawValue = newValue.rawValue }
    }

    /// Die gebundene Referenz; `nil`, wenn die gespeicherten Werte keine gültige Referenz ergeben.
    public var reference: EpisodeSegmentReference? {
        EpisodeSegmentReference(imdbID: imdbID, season: season, episode: episode)
    }

    /// Die Marken, neu über die Werttypen kanonisiert — kaputte Zeilen ergeben leere Felder.
    public var segments: EpisodeSegments {
        EpisodeSegments(
            intro: Self.segment(.intro, introStart, introEnd),
            recap: Self.segment(.recap, recapStart, recapEnd),
            outro: Self.segment(.outro, outroStart, outroEnd),
            introSubmissionCount: introSubmissionCount,
            recapSubmissionCount: recapSubmissionCount,
            outroSubmissionCount: outroSubmissionCount
        )
    }

    /// Ersetzt die Marken (nicht Referenz, Ergebnisart oder Zeit).
    public func setSegments(_ segments: EpisodeSegments) {
        introStart = segments.intro?.start
        introEnd = segments.intro?.end
        introSubmissionCount = segments.introSubmissionCount
        recapStart = segments.recap?.start
        recapEnd = segments.recap?.end
        recapSubmissionCount = segments.recapSubmissionCount
        outroStart = segments.outro?.start
        outroEnd = segments.outro?.end
        outroSubmissionCount = segments.outroSubmissionCount
    }

    private static func segment(_ kind: SkipSegmentKind, _ start: Double?, _ end: Double?) -> SkipSegment? {
        guard let start, let end else { return nil }
        return SkipSegment(kind: kind, start: start, end: end)
    }
}

import Foundation
import IPTVModels

/// `no_intro`/`no_recap`/`no_outro` des Dienstes: „diese Folge hat nachweislich keinen …“.
struct IntroDBNoFlags: Sendable, Equatable {
    var intro: Bool?
    var recap: Bool?
    var outro: Bool?

    init(intro: Bool? = nil, recap: Bool? = nil, outro: Bool? = nil) {
        self.intro = intro
        self.recap = recap
        self.outro = outro
    }
}

/// Was der Client aus einer Antwort macht.
enum IntroDBOutcome: Sendable, Equatable {
    /// Mindestens ein brauchbarer Abschnitt (`intro`, `recap` oder `outro`).
    case found(EpisodeSegments, IntroDBNoFlags)
    /// 200 ohne brauchbaren Abschnitt (alles `null`, alles verworfen, oder ein Film).
    case notFound(IntroDBNoFlags)
    /// 400: Der Dienst lehnt die Anfrage ab.
    case invalid
}

private enum IntroDBResponseKeys: String, CodingKey {
    case intro, recap, outro
    case noIntro = "no_intro"
    case noRecap = "no_recap"
    case noOutro = "no_outro"
    case isMovie = "is_movie"
}

private enum IntroDBSegmentKeys: String, CodingKey {
    case startSec = "start_sec"
    case endSec = "end_sec"
    case startMs = "start_ms"
    case endMs = "end_ms"
    case submissionCount = "submission_count"
}

/// Nachsichtiger Parser der IntroDB-Antwort (B-907). Gelesen wird nur, was die App braucht; `confidence`
/// und `updated_at` bleiben ungelesen (`confidence` ist bei einer Meldung wertlos, Messung 2026-11-25), und
/// `post_credits` wird ignoriert (nur Filme). Ein einzelner kaputter Abschnitt lässt nur sich selbst
/// entfallen; ist die Antwort kein JSON-Objekt, ist sie kaputt.
enum IntroDBDTOs {
    private struct SegmentDTO: Decodable {
        let start: Double?
        let end: Double?
        let submissionCount: Int?

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: IntroDBSegmentKeys.self)
            // Millisekunden sind genauer; Sekunden nur als Rückfall.
            let startMs = try? container.decodeIfPresent(Double.self, forKey: .startMs)
            let endMs = try? container.decodeIfPresent(Double.self, forKey: .endMs)
            if let startMs, let endMs {
                start = startMs / 1000
                end = endMs / 1000
            } else {
                start = (try? container.decodeIfPresent(Double.self, forKey: .startSec)) ?? nil
                end = (try? container.decodeIfPresent(Double.self, forKey: .endSec)) ?? nil
            }
            if let whole = try? container.decodeIfPresent(Int.self, forKey: .submissionCount) {
                submissionCount = whole
            } else if let fractional = try? container.decodeIfPresent(Double.self, forKey: .submissionCount),
                      fractional.isFinite, abs(fractional) < Double(Int.max) {
                submissionCount = Int(fractional)
            } else {
                submissionCount = nil
            }
        }

        func segment(_ kind: SkipSegmentKind) -> SkipSegment? {
            guard let start, let end else { return nil }
            return SkipSegment(kind: kind, start: start, end: end)
        }
    }

    /// Wie ein Abschnittsfeld in der Antwort stand.
    enum FieldState: Equatable {
        case absent
        /// Ausdrücklich `null`: Niemand hat den Abschnitt erfasst.
        case null
        case present
        /// Weder `null` noch ein Objekt (falscher Typ).
        case malformed
    }

    private struct ResponseDTO: Decodable {
        let intro: SegmentDTO?
        let recap: SegmentDTO?
        let outro: SegmentDTO?
        let fieldStates: [FieldState]
        let noIntro: Bool?
        let noRecap: Bool?
        let noOutro: Bool?
        let isMovie: Bool

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: IntroDBResponseKeys.self)
            fieldStates = [IntroDBResponseKeys.intro, .recap, .outro].map { Self.state(container, $0) }
            intro = Self.segment(container, .intro)
            recap = Self.segment(container, .recap)
            outro = Self.segment(container, .outro)
            noIntro = Self.flag(container, .noIntro)
            noRecap = Self.flag(container, .noRecap)
            noOutro = Self.flag(container, .noOutro)
            isMovie = Self.flag(container, .isMovie) ?? false
        }

        private static func segment(
            _ container: KeyedDecodingContainer<IntroDBResponseKeys>, _ key: IntroDBResponseKeys
        ) -> SegmentDTO? {
            (try? container.decodeIfPresent(SegmentDTO.self, forKey: key)) ?? nil
        }

        private static func state(
            _ container: KeyedDecodingContainer<IntroDBResponseKeys>, _ key: IntroDBResponseKeys
        ) -> FieldState {
            guard container.contains(key) else { return .absent }
            if (try? container.decodeNil(forKey: key)) == true { return .null }
            return (try? container.decode(SegmentDTO.self, forKey: key)) != nil ? .present : .malformed
        }

        private static func flag(
            _ container: KeyedDecodingContainer<IntroDBResponseKeys>, _ key: IntroDBResponseKeys
        ) -> Bool? {
            (try? container.decodeIfPresent(Bool.self, forKey: key)) ?? nil
        }
    }

    /// 200-Antwort → Ergebnis. Wirft `IntroDBError.badResponse`, wenn die Antwort kein JSON-Objekt ist **oder
    /// keine erkennbare Abschnittsantwort**: „nichts gefunden“ heißt nur ein Film oder eine
    /// Antwort, in der alle drei Felder ausdrücklich `null` sind. Fehlt ein Feld, oder ist ein Feld kaputt, ohne
    /// dass ein brauchbarer Abschnitt vorliegt, ist das ein Formatfehler — sonst löschte etwa
    /// `{"error":"…"}` gespeicherte Marken und hielte Abrufe für sieben Tage an. Liegt mindestens ein
    /// brauchbarer Abschnitt vor, entfallen einzelne kaputte Felder nachsichtig.
    static func outcome(from data: Data) throws -> IntroDBOutcome {
        guard let dto = try? JSONDecoder().decode(ResponseDTO.self, from: data) else {
            throw IntroDBError.badResponse
        }
        let flags = IntroDBNoFlags(intro: dto.noIntro, recap: dto.noRecap, outro: dto.noOutro)
        // Filme zählen als „nichts gefunden“ (Nutzerentscheid 2026-11-25: nur Serienfolgen).
        guard !dto.isMovie else { return .notFound(flags) }
        let segments = EpisodeSegments(
            intro: dto.intro?.segment(.intro),
            recap: dto.recap?.segment(.recap),
            outro: dto.outro?.segment(.outro),
            introSubmissionCount: dto.intro?.submissionCount,
            recapSubmissionCount: dto.recap?.submissionCount,
            outroSubmissionCount: dto.outro?.submissionCount
        )
        if !segments.isEmpty { return .found(segments, flags) }
        guard dto.fieldStates.allSatisfy({ $0 == .null }) else { throw IntroDBError.badResponse }
        return .notFound(flags)
    }
}

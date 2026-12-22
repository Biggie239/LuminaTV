import Foundation

/// Vorrangregeln für Kacheln in Rastern und Reihen (B-902 PR 4a, Plan 5.1 und 5.3).
///
/// **TMDB gewinnt, der Anbieter füllt Lücken** (F4, F7) — aber nur bei **vertrauenswürdiger**
/// Zuordnung (`TMDBMatchQuality.trusted`). Bei schwacher Zuordnung behält der Anbieter Vorrang und
/// TMDB füllt nur dort, wo der Anbieter nichts hat (Plan 5.2). Reine Funktionen ohne Netz und
/// Speicher; die Aufrufer reichen bereits wirksame Anbieterwerte herein (tote Bildadressen sind
/// dann schon `nil`).
public enum TMDBCardRules {
    /// Mindestzahl an Stimmen, ab der die TMDB-Wertung gilt (F7). **20, Nutzerentscheid 2026-11-20** nach
    /// der Zuordnungsmessung 10.2 gegen Testanbieter A: 15 % der Treffer haben weniger als 20 Stimmen (50 hätte 28 %
    /// ausgeschlossen); darunter schwanken die Werte stark.
    public static let minimumVoteCount = 20

    /// Das Plakat einer Kachel.
    public static func poster(match: TMDBMatch?, providerPoster: String?) -> String? {
        let tmdb = nonEmpty(match?.details.posterURL)
        let provider = nonEmpty(providerPoster)
        switch match?.quality {
        case .trusted: return tmdb ?? provider
        case .weak, .none: return provider ?? tmdb
        }
    }

    /// Woher die gewählte Wertung stammt (B-909 PR 3): Die Detailseite zeichnet die TMDB-Wertung mit dem
    /// TMDB-Logo, die des Anbieters mit dem Stern.
    public enum RatingOrigin: Sendable, Equatable {
        case tmdb
        case provider
    }

    /// Die gewählte Wertung samt Herkunft.
    public struct OriginRating: Sendable, Equatable {
        public let value: String
        public let origin: RatingOrigin

        public init(value: String, origin: RatingOrigin) {
            self.value = value
            self.origin = origin
        }
    }

    /// Die rohe Wertung einer Kachel — die Anzeige formt sie über `PosterRatingBadge`.
    /// TMDB nur bei vertrauenswürdiger Zuordnung **und** ausreichend Stimmen; sonst der Anbieter.
    /// Fehlt dem Anbieter eine Wertung, füllt eine TMDB-Wertung mit ausreichend Stimmen die Lücke
    /// auch bei schwacher Zuordnung — eine Lücke zu füllen verdrängt nichts.
    public static func rating(match: TMDBMatch?, providerRating: String?) -> String? {
        ratingWithOrigin(match: match, providerRating: providerRating)?.value
    }

    /// Dieselbe Entscheidung wie `rating(match:providerRating:)`, zusätzlich mit der Herkunft.
    public static func ratingWithOrigin(match: TMDBMatch?, providerRating: String?) -> OriginRating? {
        let tmdb = match.flatMap { tmdbRating($0.details) }.map { OriginRating(value: $0, origin: .tmdb) }
        let provider = nonEmpty(providerRating).map { OriginRating(value: $0, origin: .provider) }
        switch match?.quality {
        case .trusted: return tmdb ?? provider
        case .weak, .none: return provider ?? tmdb
        }
    }

    /// Das Jahr einer Kachel (Fokuszeile auf Apple TV).
    public static func year(match: TMDBMatch?, providerYear: Int?) -> Int? {
        let tmdb = match?.details.year.flatMap { $0 > 0 ? $0 : nil }
        let provider = providerYear.flatMap { $0 > 0 ? $0 : nil }
        switch match?.quality {
        case .trusted: return tmdb ?? provider
        case .weak, .none: return provider ?? tmdb
        }
    }

    static func tmdbRating(_ details: TMDBTitleDetails) -> String? {
        guard let rating = nonEmpty(details.rating), let votes = details.voteCount, votes >= minimumVoteCount else {
            return nil
        }
        return rating
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

import Foundation
import IPTVMetadata

/// **Eine Kapsel der Wertungsreihe — plattformneutral** (B-909 PR 3, Plan 4 und 7). Der Zusammensetzer kennt
/// weder SwiftUI noch `DetailRating` (das es nur auf iPhone und iPad gibt); iOS bildet daraus `DetailRating`,
/// der Apple TV bekommt seine Chips in PR 5 aus derselben Liste.
struct RatingChip: Equatable, Sendable {
    let id: String
    /// Der sichtbare Wert („7,8“, „93 %“, „74“, „3,8“).
    let value: String
    /// Name des Dienstes; für die Ansage und als Wort, falls das Logo im Bundle fehlt.
    let source: String?
    /// Name des Logo-Assets im App-Katalog; `nil`: Stern.
    let logo: String?
    /// Fertige Ansage; `nil`: „Bewertung“ plus `source` und `value`, wie bisher.
    let spoken: String?
}

/// **Die Reihenfolge und der Inhalt der Wertungsreihe als reine Funktion** (Plan 7.1):
///
/// 1. IMDb (nur die Note, B-958), 2. Rotten Tomatoes (Kritiker; Tomate ab 60 %, darunter Klecks),
/// 3. Metacritic, 4. Letterboxd.
/// Die heutige Kapsel (TMDB beziehungsweise Anbieter) **entfällt, sobald eine IMDb-Wertung gezeigt wird**
/// (Nutzerentscheid F3); ohne IMDb bleibt sie vorn — mit TMDB-Logo, wenn sie von TMDB stammt und
/// MDBList-Kapseln daneben stehen, mit Stern, wenn sie vom Anbieter stammt. **Ohne Fremdwertungen** ist das
/// Ergebnis exakt die heutige eine Kapsel, in Bild und Ansage unverändert.
///
/// Zahlen werden erst hier formatiert, nach `locale`; die Ansagen kommen aus dem Katalog des App-Hosts
/// (`bundle`, `locale`) — beides für Tests wählbar.
enum DetailRatingComposer {
    /// Die heutige Wertung des Titels samt Herkunft (`MetadataPriority.Fields.rating`/`ratingOrigin`).
    struct Base: Equatable, Sendable {
        /// Der Anzeigetext aus `PosterRatingBadge` („7.6“).
        let value: String
        let origin: TMDBCardRules.RatingOrigin?
    }

    /// Katalogname der Logo-Assets (`Apple/iOS/Assets.xcassets`).
    enum Logo {
        static let imdb = "RatingLogoIMDb"
        static let tomatoFresh = "RatingLogoRTFresh"
        static let tomatoRotten = "RatingLogoRTRotten"
        static let metacritic = "RatingLogoMetacritic"
        static let letterboxd = "RatingLogoLetterboxd"
        static let tmdb = "TMDBLogo"
    }

    /// Ab diesem Wert zeigt Rotten Tomatoes die rote Tomate, darunter den grünen Klecks (veröffentlichte Regel
    /// des Dienstes, Nutzerentscheid 2026-11-23).
    static let freshThreshold = 60

    /// Das Zeichen für einen Kritikerwert: Tomate ab 60, sonst Klecks.
    static func tomatoLogo(for percent: Int) -> String {
        percent >= freshThreshold ? Logo.tomatoFresh : Logo.tomatoRotten
    }

    static func chips(
        base: Base?, external: ExternalRatings?, locale: Locale = .current, bundle: Bundle = .main
    ) -> [RatingChip] {
        let external = external.flatMap { $0.isEmpty ? nil : $0 }
        guard let external else {
            // Wie heute: genau eine Kapsel ohne Quelle und Logo.
            return base.map { [RatingChip(id: "rating", value: $0.value, source: nil, logo: nil, spoken: nil)] } ?? []
        }
        var result: [RatingChip] = []
        if external.imdb == nil, let base {
            result.append(baseChip(base, locale: locale))
        }
        if let imdb = external.imdb { result.append(imdbChip(imdb, locale: locale, bundle: bundle)) }
        if let percent = external.rottenTomatoes {
            let text = percent.formatted(.number.locale(locale))
            result.append(RatingChip(
                id: "rottenTomatoes", value: percentText(percent, locale: locale), source: "Rotten Tomatoes",
                logo: tomatoLogo(for: percent),
                spoken: String(localized: "Bewertung Rotten Tomatoes \(String(text)) Prozent", bundle: bundle, locale: locale)
            ))
        }
        if let score = external.metacritic {
            let text = score.formatted(.number.locale(locale))
            result.append(RatingChip(
                id: "metacritic", value: text, source: "Metacritic", logo: Logo.metacritic,
                spoken: String(localized: "Bewertung Metacritic \(String(text)) von 100", bundle: bundle, locale: locale)
            ))
        }
        if let score = external.letterboxd {
            let text = oneDecimal(score, locale: locale)
            result.append(RatingChip(
                id: "letterboxd", value: text, source: "Letterboxd", logo: Logo.letterboxd,
                spoken: String(localized: "Bewertung Letterboxd \(String(text)) von 5", bundle: bundle, locale: locale)
            ))
        }
        return result
    }

    // MARK: - Kapseln

    /// Die heutige Wertung neben Fremdwertungen: TMDB mit Logo, der Anbieter mit Stern. Der Wert wird dabei
    /// nach Gerätesprache gesetzt, damit die Reihe einheitlich liest.
    private static func baseChip(_ base: Base, locale: Locale) -> RatingChip {
        let text = Double(base.value).map { oneDecimal($0, locale: locale) } ?? base.value
        switch base.origin {
        case .tmdb:
            return RatingChip(id: "rating", value: text, source: "TMDB", logo: Logo.tmdb, spoken: nil)
        case .provider, .none:
            return RatingChip(id: "rating", value: text, source: nil, logo: nil, spoken: nil)
        }
    }

    /// IMDb zeigt nur die Note, ohne Zahl der Stimmen (B-958, Nutzerentscheid): sichtbar „7,8“, gesprochen
    /// „Bewertung IMDb 7,8 von 10“.
    private static func imdbChip(_ imdb: ExternalRatings.IMDb, locale: Locale, bundle: Bundle) -> RatingChip {
        let score = oneDecimal(imdb.value, locale: locale)
        return RatingChip(
            id: "imdb", value: score, source: "IMDb", logo: Logo.imdb,
            spoken: String(localized: "Bewertung IMDb \(String(score)) von 10", bundle: bundle, locale: locale)
        )
    }

    // MARK: - Zahlen

    private static func oneDecimal(_ value: Double, locale: Locale) -> String {
        value.formatted(.number.precision(.fractionLength(1)).locale(locale))
    }

    /// „93 %“ — das Prozentzeichen setzt die Gerätesprache (mit oder ohne Leerraum).
    private static func percentText(_ percent: Int, locale: Locale) -> String {
        (Double(percent) / 100).formatted(.percent.precision(.fractionLength(0)).locale(locale))
    }
}

#if DEBUG && !os(tvOS)
extension DetailRatingComposer {
    /// **Nur DEBUG: Demo-Reihen für die Galerie** (`-EnrichedDemo on`, B-909 PR 3) — aus dem **echten** Zusammensetzer,
    /// damit die Zusammensetzung ohne MDBList-Schlüssel sichtbar ist: alle vier (die TMDB-Kapsel entfällt), rote
    /// Tomate gegen Klecks, TMDB mit Logo vor Fremdwertungen, Anbieterwert mit Stern, Wort-Rückfall bei fehlendem
    /// Asset und die heutige Kapsel allein. Erfundene Werte, kein Netz, kein Speicher.
    static var demoRows: [[RatingChip]] {
        let tmdb = Base(value: "7.6", origin: .tmdb)
        return [
            chips(base: tmdb, external: ExternalRatings(
                imdb: .init(value: 7.8, votes: 1_200_000), rottenTomatoes: 93, metacritic: 74, letterboxd: 3.8
            )),
            chips(base: tmdb, external: ExternalRatings(rottenTomatoes: 59, metacritic: 45)),
            chips(base: Base(value: "6.1", origin: .provider), external: ExternalRatings(rottenTomatoes: 60, letterboxd: 3.1)),
            [RatingChip(id: "x", value: "7,8", source: "IMDb", logo: "RatingLogoFehlt", spoken: nil)],
            chips(base: tmdb, external: nil)
        ]
    }
}
#endif

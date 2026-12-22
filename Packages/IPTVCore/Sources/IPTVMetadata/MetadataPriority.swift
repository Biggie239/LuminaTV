import Foundation

/// **Feldweiser Vorrang zwischen TMDB und Anbieterdaten für die Detailseiten** (B-902 PR 5a, Plan 5.1
/// und 5.2) — Nachfolger von `ProviderMetadataPriority` mit umgekehrter Grundrichtung und der Güte der
/// Zuordnung als Eingang. Parameterreihenfolge überall: `enriched:` zuerst.
///
/// - **vertrauenswürdig:** TMDB zuerst, der Anbieter füllt Lücken.
/// - **schwach:** der Anbieter zuerst, TMDB füllt Lücken — **außer beim Titel**, den eine schwache
///   Zuordnung nie liefert (ein falsches Werk würde sonst den Namen des richtigen überschreiben).
/// - **kein Treffer:** nur der Anbieter.
///
/// Rein und ohne Netz oder Speicher. Vorrang gilt beim **Lesen**: Basis und Treffer bleiben getrennt,
/// nichts wird vorab verschmolzen. Wertung und Jahr delegieren an `TMDBCardRules`, damit alle Leser
/// dieselbe Regel haben. Seit B-902 PR 5c lesen **alle** Detailseiten (Film, Xtream- und M3U-Serie, tvOS)
/// diese eine Regel; der frühere Anbieter-zuerst-Helfer `ProviderMetadataPriority` ist entfernt.
public enum MetadataPriority {
    /// Die Anbieterwerte eines Katalogeintrags, so wie die Detailseite sie schon kennt.
    public struct ProviderValues: Sendable, Equatable {
        public var title: String?
        public var posterURL: String?
        /// Das Anbieter-Querbild (tote Adressen schon entfernt, B-753).
        public var backdropURL: String?
        public var plot: String?
        public var year: Int?
        public var genre: String?
        /// Anbieter-Laufzeit in Sekunden (Xtream liefert Sekunden).
        public var runtimeSeconds: Int?
        /// Die Besetzung als Namensliste („A, B; C").
        public var cast: String?
        public var director: String?
        public var writer: String?
        public var rating: String?

        public init(
            title: String? = nil, posterURL: String? = nil, backdropURL: String? = nil, plot: String? = nil,
            year: Int? = nil, genre: String? = nil, runtimeSeconds: Int? = nil, cast: String? = nil,
            director: String? = nil, writer: String? = nil, rating: String? = nil
        ) {
            self.title = title
            self.posterURL = posterURL
            self.backdropURL = backdropURL
            self.plot = plot
            self.year = year
            self.genre = genre
            self.runtimeSeconds = runtimeSeconds
            self.cast = cast
            self.director = director
            self.writer = writer
            self.rating = rating
        }
    }

    /// Alle Felder, die eine Detailseite anzeigt — einmal ausgewertet, für iOS und tvOS gleich.
    public struct Fields: Sendable, Equatable {
        public let title: String?
        public let poster: String?
        public let backdrop: String?
        /// Alle brauchbaren Plakat- beziehungsweise Szenenbild-Adressen **in Gütereihenfolge** (`poster` und
        /// `backdrop` sind ihr erstes Element). Die Anzeige wählt daraus das erste, das nicht als tot gemeldet
        /// ist (B-753) — sonst verdrängte ein totes Vorzugsbild ein brauchbares Ersatzbild.
        public let posterCandidates: [String]
        public let backdropCandidates: [String]
        public let plot: String?
        public let year: Int?
        public let genre: String?
        public let runtimeMinutes: Int?
        public let cast: [CastMember]
        public let director: String?
        public let writer: String?
        /// Rohe Wertung; die Anzeige formt sie über `PosterRatingBadge`.
        public let rating: String?
        /// Herkunft von `rating` (B-909 PR 3); `nil`, wenn es keine Wertung gibt.
        public let ratingOrigin: TMDBCardRules.RatingOrigin?
        /// Altersfreigabe als Anzeigetext („FSK 16", „TV-MA"), `nil` ohne Angabe.
        public let ageRatingText: String?
    }

    /// Wertet alle Felder in einem Zug aus.
    public static func fields(
        enriched match: TMDBMatch?, rich: TMDBRichDetail?, provider: ProviderValues,
        contentLanguage: MetadataContentLanguage = .current
    ) -> Fields {
        let poster = poster(enriched: match, providerPoster: provider.posterURL)
        let rating = TMDBCardRules.ratingWithOrigin(match: match, providerRating: provider.rating)
        return Fields(
            title: title(enriched: match, providerTitle: provider.title, contentLanguage: contentLanguage),
            poster: poster,
            backdrop: backdrop(
                enriched: match, providerBackdrop: provider.backdropURL
            ),
            posterCandidates: candidates(match?.quality, tmdb: match?.details.posterURL, provider: provider.posterURL),
            backdropCandidates: candidates(match?.quality, tmdb: match?.details.backdropURL, provider: provider.backdropURL),
            plot: plot(enriched: match, providerPlot: provider.plot, contentLanguage: contentLanguage),
            year: TMDBCardRules.year(match: match, providerYear: provider.year),
            genre: genre(enriched: match, providerGenre: provider.genre, contentLanguage: contentLanguage),
            runtimeMinutes: runtimeMinutes(
                enriched: match, richMinutes: rich?.runtimeMinutes, providerSeconds: provider.runtimeSeconds
            ),
            cast: cast(enriched: match, richCast: rich?.cast ?? [], providerValue: provider.cast),
            director: director(enriched: match, richDirector: rich?.director, providerValue: provider.director),
            writer: writer(enriched: match, richWriters: rich?.writers ?? [], providerValue: provider.writer),
            rating: rating?.value,
            ratingOrigin: rating?.origin,
            ageRatingText: ageRatingText(value: rich?.ageRating, region: rich?.ageRatingRegion)
        )
    }

    // MARK: - Einzelne Felder

    public static func poster(enriched match: TMDBMatch?, providerPoster: String?) -> String? {
        TMDBCardRules.poster(match: match, providerPoster: providerPoster)
    }

    /// Querbild nach Güte: vertrauenswürdig TMDB vor Anbieter, sonst Anbieter vor TMDB. **Ohne
    /// Plakat-Rückfall:** Den liefert die Anzeige über `DisplayArtworkPriority.wideStageImage(…,
    /// isUnavailable:)`, die tote Adressen vorher aussortiert (B-753) — ein Rückfall hier umginge das.
    public static func backdrop(enriched match: TMDBMatch?, providerBackdrop: String?) -> String? {
        let tmdb = nonEmpty(match?.details.backdropURL)
        let provider = nonEmpty(providerBackdrop)
        return switch match?.quality {
        case .trusted: tmdb ?? provider
        case .weak, .none: provider ?? tmdb
        }
    }

    /// Beschreibung: bei vertrauenswürdiger Zuordnung `PlotSelection` (TMDB in Inhaltssprache →
    /// Anbieter → TMDB englisch), bei schwacher der Anbieter zuerst, bei keinem Treffer nur er.
    public static func plot(
        enriched match: TMDBMatch?, providerPlot: String?, contentLanguage: MetadataContentLanguage
    ) -> String? {
        let provider = nonEmpty(providerPlot)
        switch match?.quality {
        case .trusted: return match?.details.plot(contentLanguage: contentLanguage, providerText: provider)
        case .weak: return provider ?? match?.details.plot(contentLanguage: contentLanguage)
        case .none: return provider
        }
    }

    /// Titel: der TMDB-Titel nur bei **vertrauenswürdiger** Zuordnung **und** wenn die Zeile in der
    /// Inhaltssprache geholt wurde (`artworkLanguage`; fehlt sie, ist die Sprache unbelegt und der
    /// Anbietertitel gilt). Eine schwache Zuordnung füllt nie eine Lücke. Nur Anzeige — nie Schlüssel.
    ///
    /// **Ohne Übersetzung gilt der Katalogname** (B-975, Nutzerentscheid 2026-12-17): Kennt TMDB keinen Titel
    /// in der Inhaltssprache (`matchedTitle` leer), erscheint der fremdsprachige Originaltitel nur, wenn der
    /// Anbieter denselben Namen führt oder gar keinen. Diese eine Regel lesen Detailseiten **und** Bühnen.
    public static func title(
        enriched match: TMDBMatch?, providerTitle: String?, contentLanguage: MetadataContentLanguage
    ) -> String? {
        let provider = nonEmpty(providerTitle)
        guard let match, match.quality == .trusted, languageMatches(match.details, contentLanguage) else {
            return provider
        }
        if let translated = nonEmpty(match.details.matchedTitle) { return translated }
        return untranslatedTitle(original: match.details.matchedOriginalTitle, providerTitle: provider)
    }

    private static func untranslatedTitle(original: String?, providerTitle: String?) -> String? {
        guard let original = nonEmpty(original) else { return providerTitle }
        guard let providerTitle else { return original }
        // Gleicher Name bis auf Sprachpräfix, Jahr, Qualität und Satzzeichen: die saubere Schreibweise.
        return TitleMatch.normalizedQuery(providerTitle) == TitleMatch.folded(original) ? original : providerTitle
    }

    /// Genre: wie der Titel an die Sprache der Zeile gebunden (TMDB liefert es nur in der Abrufsprache);
    /// passt sie nicht, zählt TMDB nicht, auch nicht als Lückenfüller.
    public static func genre(
        enriched match: TMDBMatch?, providerGenre: String?, contentLanguage: MetadataContentLanguage
    ) -> String? {
        let provider = nonEmpty(providerGenre)
        let tmdb = match.flatMap { languageMatches($0.details, contentLanguage) ? nonEmpty($0.details.genre) : nil }
        switch match?.quality {
        case .trusted: return tmdb ?? provider
        case .weak, .none: return provider ?? tmdb
        }
    }

    /// Unter dieser Grenze gilt die Anbieter-Laufzeit eines Films als unbekannt. Beobachtet ist nur die
    /// Anzeige: Viele Filme zeigten „1 min“ (Gerät, 2026-10-09). Die Rohwerte der Panels sind nicht eingesehen —
    /// deshalb wird ein kleiner Wert nicht umgedeutet, nur verworfen. Die fünf Minuten sind eine gewählte,
    /// vorsichtige Anzeige-Grenze, keine nachgewiesene: Ein echter Kurzfilm darunter zeigt die TMDB-Laufzeit
    /// oder keine.
    static let minimumPlausibleProviderSeconds = 300

    /// Laufzeit: Anbieter ab 300 Sekunden plausibel, TMDB ab einer Minute.
    public static func runtimeMinutes(
        enriched match: TMDBMatch?, richMinutes: Int?, providerSeconds: Int?
    ) -> Int? {
        let tmdb = richMinutes.flatMap { $0 > 0 ? $0 : nil }
        let provider = providerSeconds.flatMap {
            $0 >= minimumPlausibleProviderSeconds ? $0 / 60 : nil
        }
        switch match?.quality {
        case .trusted: return tmdb ?? provider
        case .weak: return provider ?? tmdb
        case .none: return provider
        }
    }

    /// Besetzung: TMDB (höchstens zwölf, mit Bild) oder die Namensliste des Anbieters.
    public static func cast(
        enriched match: TMDBMatch?, richCast: [CastMember], providerValue: String?
    ) -> [CastMember] {
        let tmdb = Array(richCast.prefix(TMDBRichDetail.maximumCast))
        let provider = ProviderCastParser.members(from: providerValue)
        switch match?.quality {
        case .trusted: return tmdb.isEmpty ? provider : tmdb
        case .weak: return provider.isEmpty ? tmdb : provider
        case .none: return provider
        }
    }

    public static func director(
        enriched match: TMDBMatch?, richDirector: String?, providerValue: String?
    ) -> String? {
        firstByQuality(match, tmdb: nonEmpty(richDirector), provider: nonEmpty(providerValue))
    }

    /// Drehbuch: die TMDB-Liste kommaweise zusammengesetzt.
    public static func writer(
        enriched match: TMDBMatch?, richWriters: [String], providerValue: String?
    ) -> String? {
        let tmdb = nonEmpty(richWriters.compactMap(nonEmpty).joined(separator: ", "))
        return firstByQuality(match, tmdb: tmdb, provider: nonEmpty(providerValue))
    }

    // MARK: - Altersfreigabe

    /// Anzeigetext der Altersfreigabe: Region „DE" als „FSK 16", jede andere Region (US-Ersatz bei
    /// Serien) roh („TV-MA") — eine US-Einstufung soll nicht wie eine FSK aussehen. Leer oder `nil`
    /// ergibt `nil`. Trägt der Wert schon „FSK", wird nichts doppelt vorangestellt.
    public static func ageRatingText(value: String?, region: String?) -> String? {
        guard let value = nonEmpty(value) else { return nil }
        let isGerman = region?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "DE"
        guard isGerman, !value.uppercased().hasPrefix("FSK") else { return value }
        return "FSK \(value)"
    }

    // MARK: - Hilfen

    /// Bildadressen in Gütereihenfolge: vertrauenswürdig TMDB vor Anbieter, sonst Anbieter vor TMDB; leere
    /// und doppelte Einträge entfallen.
    private static func candidates(_ quality: TMDBMatchQuality?, tmdb: String?, provider: String?) -> [String] {
        let ordered = quality == .trusted ? [nonEmpty(tmdb), nonEmpty(provider)] : [nonEmpty(provider), nonEmpty(tmdb)]
        var seen = Set<String>()
        return ordered.compactMap { $0 }.filter { seen.insert($0).inserted }
    }

    private static func firstByQuality(_ match: TMDBMatch?, tmdb: String?, provider: String?) -> String? {
        switch match?.quality {
        case .trusted: tmdb ?? provider
        case .weak: provider ?? tmdb
        case .none: provider
        }
    }

    private static func languageMatches(_ details: TMDBTitleDetails, _ language: MetadataContentLanguage) -> Bool {
        details.artworkLanguage == language.rawValue
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

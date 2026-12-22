import Testing
import IPTVModels
@testable import IPTVMetadata

/// Feldweiser Vorrang der Detailseiten (B-902 PR 5a, Plan 5.1 und 5.2) als Entscheidungstabelle: je Feld
/// {beide, nur TMDB, nur Anbieter, keiner} × {vertrauenswürdig, schwach, kein Treffer}. Erwartungen
/// stehen ausgeschrieben.
@Suite struct MetadataPriorityTests {
    private enum Presence: String, CaseIterable, Sendable {
        case both, tmdbOnly, providerOnly, none
        var hasTMDB: Bool { self == .both || self == .tmdbOnly }
        var hasProvider: Bool { self == .both || self == .providerOnly }
    }

    private static let qualities: [TMDBMatchQuality?] = [.trusted, .weak, nil]

    private struct Row: Sendable, CustomTestStringConvertible {
        let quality: TMDBMatchQuality?
        let presence: Presence
        let expected: String?
        var testDescription: String { "\(quality.map { "\($0)" } ?? "kein Treffer") \(presence.rawValue)" }
    }

    /// Erwartung nach Regel: TMDB-Wert `t`, Anbieter-Wert `p`, jeweils nur wenn vorhanden.
    private static func rows(tmdb: String, provider: String) -> [Row] {
        qualities.flatMap { quality in
            Presence.allCases.map { presence in
                let t = presence.hasTMDB ? tmdb : nil
                let p = presence.hasProvider ? provider : nil
                let expected: String? = switch quality {
                case .trusted: t ?? p
                case .weak: p ?? t
                case nil: p
                }
                return Row(quality: quality, presence: presence, expected: expected)
            }
        }
    }

    private func match(
        _ quality: TMDBMatchQuality?, poster: String? = nil, backdrop: String? = nil, plotDeu: String? = nil,
        genre: String? = nil, year: Int? = nil, title: String? = nil, rating: String? = nil, votes: Int? = nil,
        language: String? = MetadataContentLanguage.german.rawValue
    ) -> TMDBMatch? {
        guard let quality else { return nil }
        return TMDBMatch(
            details: TMDBTitleDetails(
                tmdbID: 603, mediaType: .movie, posterURL: poster, backdropURL: backdrop, plotDeu: plotDeu,
                genre: genre, year: year, rating: rating, voteCount: votes, matchedTitle: title,
                hasFullDetails: true, artworkLanguage: language
            ),
            quality: quality
        )
    }

    private func rich(
        cast: [CastMember] = [], director: String? = nil, writers: [String] = [], runtime: Int? = nil,
        age: String? = nil, region: String? = nil
    ) -> TMDBRichDetail {
        TMDBRichDetail(
            cast: cast, director: director, writers: writers, runtimeMinutes: runtime,
            ageRating: age, ageRatingRegion: region
        )
    }

    // MARK: - Zeichenketten-Felder

    @Test("Poster", arguments: rows(tmdb: "tmdb.jpg", provider: "provider.jpg"))
    private func poster(row: Row) {
        let m = match(row.quality, poster: row.presence.hasTMDB ? "tmdb.jpg" : nil)
        let result = MetadataPriority.poster(enriched: m, providerPoster: row.presence.hasProvider ? "provider.jpg" : nil)
        #expect(result == row.expected)
    }

    @Test("Szenenbild (Querbild)", arguments: rows(tmdb: "tmdb-wide.jpg", provider: "provider-wide.jpg"))
    private func backdrop(row: Row) {
        let m = match(row.quality, backdrop: row.presence.hasTMDB ? "tmdb-wide.jpg" : nil)
        let result = MetadataPriority.backdrop(
            enriched: m, providerBackdrop: row.presence.hasProvider ? "provider-wide.jpg" : nil
        )
        // Kein Plakat-Rückfall hier — den übernimmt `wideStageImage` in der Anzeige.
        #expect(result == row.expected)
    }

    @Test("Beschreibung", arguments: rows(tmdb: "TMDB-Text", provider: "Anbietertext"))
    private func plot(row: Row) {
        let m = match(row.quality, plotDeu: row.presence.hasTMDB ? "TMDB-Text" : nil)
        let result = MetadataPriority.plot(
            enriched: m, providerPlot: row.presence.hasProvider ? "Anbietertext" : nil, contentLanguage: .german
        )
        // `PlotSelection` ist eine reine Reihenfolge (TMDB deutsch → Anbieter), keine Spracherkennung.
        #expect(result == row.expected)
    }

    @Test("Genre in passender Sprache", arguments: rows(tmdb: "Action", provider: "Krimi"))
    private func genreMatchingLanguage(row: Row) {
        let m = match(row.quality, genre: row.presence.hasTMDB ? "Action" : nil)
        #expect(MetadataPriority.genre(
            enriched: m, providerGenre: row.presence.hasProvider ? "Krimi" : nil, contentLanguage: .german
        ) == row.expected)
    }

    @Test("Genre in anderer Sprache gilt nie, auch nicht als Lückenfüller", arguments: qualities)
    private func genreWrongLanguage(quality: TMDBMatchQuality?) {
        let m = match(quality, genre: "Action", language: MetadataContentLanguage.english.rawValue)
        #expect(MetadataPriority.genre(enriched: m, providerGenre: nil, contentLanguage: .german) == nil)
        #expect(MetadataPriority.genre(enriched: m, providerGenre: "Krimi", contentLanguage: .german) == "Krimi")
    }

    @Test("Genre ohne Sprachangabe der Zeile gilt nicht")
    func genreUnknownLanguage() {
        let m = match(.trusted, genre: "Action", language: nil)
        #expect(MetadataPriority.genre(enriched: m, providerGenre: "Krimi", contentLanguage: .german) == "Krimi")
    }

    @Test("Regie", arguments: rows(tmdb: "TMDB-Regie", provider: "Anbieter-Regie"))
    private func director(row: Row) {
        let m = match(row.quality)
        #expect(MetadataPriority.director(
            enriched: m, richDirector: row.presence.hasTMDB ? "TMDB-Regie" : nil,
            providerValue: row.presence.hasProvider ? "Anbieter-Regie" : nil
        ) == row.expected)
    }

    @Test("Drehbuch", arguments: rows(tmdb: "A, B", provider: "Anbieter-Autor"))
    private func writer(row: Row) {
        let m = match(row.quality)
        #expect(MetadataPriority.writer(
            enriched: m, richWriters: row.presence.hasTMDB ? ["A", "B"] : [],
            providerValue: row.presence.hasProvider ? "Anbieter-Autor" : nil
        ) == row.expected)
    }

    @Test("Leere und Leerraum-Werte zählen als fehlend")
    func blankValuesAreMissing() {
        let m = match(.trusted, poster: "  ", genre: " ")
        #expect(MetadataPriority.poster(enriched: m, providerPoster: "p.jpg") == "p.jpg")
        #expect(MetadataPriority.director(enriched: m, richDirector: " ", providerValue: "X") == "X")
        #expect(MetadataPriority.director(enriched: m, richDirector: nil, providerValue: " ") == nil)
    }

    // MARK: - Titel

    private struct TitleRow: Sendable, CustomTestStringConvertible {
        let quality: TMDBMatchQuality
        let language: String?
        let expected: String
        var testDescription: String { "\(quality) sprache=\(language ?? "-")" }
    }

    @Test("Titel: TMDB nur vertrauenswürdig und sprachgleich", arguments: [
        TitleRow(quality: .trusted, language: MetadataContentLanguage.german.rawValue, expected: "Matrix"),
        TitleRow(quality: .trusted, language: MetadataContentLanguage.english.rawValue, expected: "Anbieter"),
        TitleRow(quality: .trusted, language: nil, expected: "Anbieter"),
        TitleRow(quality: .weak, language: MetadataContentLanguage.german.rawValue, expected: "Anbieter"),
    ])
    private func title(row: TitleRow) {
        let m = match(row.quality, title: "Matrix", language: row.language)
        #expect(MetadataPriority.title(enriched: m, providerTitle: "Anbieter", contentLanguage: .german) == row.expected)
    }

    @Test("Titel: schwache Zuordnung füllt nie eine Lücke")
    func weakTitleNeverFillsGap() {
        let m = match(.weak, title: "Matrix")
        #expect(MetadataPriority.title(enriched: m, providerTitle: nil, contentLanguage: .german) == nil)
        #expect(MetadataPriority.title(enriched: m, providerTitle: "  ", contentLanguage: .german) == nil)
    }

    @Test("Titel: vertrauenswürdig ohne TMDB-Titel und ohne Treffer gilt der Anbieter")
    func titleFallbacks() {
        #expect(MetadataPriority.title(enriched: match(.trusted), providerTitle: "Anbieter", contentLanguage: .german) == "Anbieter")
        #expect(MetadataPriority.title(enriched: nil, providerTitle: "Anbieter", contentLanguage: .german) == "Anbieter")
        #expect(MetadataPriority.title(enriched: match(.trusted, title: "Matrix"), providerTitle: nil, contentLanguage: .german) == "Matrix")
    }

    // MARK: - Jahr

    private struct YearRow: Sendable, CustomTestStringConvertible {
        let quality: TMDBMatchQuality
        let provider: Int?
        let expected: Int
        var testDescription: String { "\(quality) anbieter=\(provider.map(String.init) ?? "-")" }
    }

    /// TMDB-Jahr ist immer 1999.
    @Test("Jahr folgt TMDBCardRules", arguments: [
        YearRow(quality: .trusted, provider: 2000, expected: 1999),
        YearRow(quality: .weak, provider: 2000, expected: 2000),
        YearRow(quality: .weak, provider: nil, expected: 1999),
    ])
    private func year(row: YearRow) {
        let fields = MetadataPriority.fields(
            enriched: match(row.quality, year: 1999), rich: nil, provider: .init(year: row.provider),
            contentLanguage: .german
        )
        #expect(fields.year == row.expected)
    }

    // MARK: - Laufzeit

    private struct RuntimeRow: Sendable, CustomTestStringConvertible {
        let quality: TMDBMatchQuality?
        let rich: Int?
        let providerSeconds: Int?
        let expected: Int?
        var testDescription: String {
            "\(quality.map { "\($0)" } ?? "kein Treffer") tmdb=\(rich.map(String.init) ?? "-") anbieter=\(providerSeconds.map(String.init) ?? "-")"
        }
    }

    private static let runtimeRows: [RuntimeRow] = [
        .init(quality: .trusted, rich: 120, providerSeconds: 6000, expected: 120),
        .init(quality: .trusted, rich: nil, providerSeconds: 6000, expected: 100),
        .init(quality: .trusted, rich: 120, providerSeconds: nil, expected: 120),
        .init(quality: .trusted, rich: nil, providerSeconds: nil, expected: nil),
        .init(quality: .weak, rich: 120, providerSeconds: 6000, expected: 100),
        .init(quality: .weak, rich: 120, providerSeconds: nil, expected: 120),
        .init(quality: .weak, rich: nil, providerSeconds: 6000, expected: 100),
        .init(quality: .weak, rich: nil, providerSeconds: nil, expected: nil),
        .init(quality: nil, rich: 120, providerSeconds: 6000, expected: 100),
        .init(quality: nil, rich: nil, providerSeconds: 6000, expected: 100),
        // Ohne Treffer gibt es keine TMDB-Laufzeit zu zeigen.
        .init(quality: nil, rich: 120, providerSeconds: nil, expected: nil),
        // Unter 300 Sekunden gilt die Anbieter-Laufzeit als unbekannt.
        .init(quality: .trusted, rich: nil, providerSeconds: 299, expected: nil),
        .init(quality: .weak, rich: 90, providerSeconds: 299, expected: 90),
        .init(quality: .weak, rich: nil, providerSeconds: 300, expected: 5),
        .init(quality: .trusted, rich: 0, providerSeconds: 6000, expected: 100),
    ]

    @Test("Laufzeit", arguments: runtimeRows)
    private func runtime(row: RuntimeRow) {
        let result = MetadataPriority.runtimeMinutes(
            enriched: match(row.quality), richMinutes: row.rich, providerSeconds: row.providerSeconds
        )
        #expect(result == row.expected)
    }

    /// Migriert aus `EnrichmentPolicyTests.implausiblyShortProviderRuntimeYieldsToTheEnrichedValue` (B-902 PR 5c,
    /// `ProviderMetadataPriority` entfernt): eine unplausibel kurze Anbieter-Laufzeit weicht der TMDB-Laufzeit;
    /// ohne TMDB-Wert bleibt die Laufzeit leer, statt eine falsche zu zeigen (Gerätebeobachtung 2026-10-09).
    @Test("Unplausible Anbieter-Laufzeit weicht TMDB, ohne TMDB bleibt sie leer", arguments: [1, 96, 299, 0, -5])
    func implausibleProviderRuntimeYieldsToTMDB(seconds: Int) {
        for quality in [TMDBMatchQuality.trusted, .weak] {
            #expect(MetadataPriority.runtimeMinutes(enriched: match(quality), richMinutes: 136, providerSeconds: seconds) == 136)
            #expect(MetadataPriority.runtimeMinutes(enriched: match(quality), richMinutes: nil, providerSeconds: seconds) == nil)
        }
    }

    // MARK: - Besetzung

    private static func people(_ names: String...) -> [CastMember] {
        names.map { CastMember(name: $0, character: "Rolle", profileURL: "https://image.tmdb.org/\($0).jpg") }
    }

    @Test("Besetzung", arguments: qualities, Presence.allCases)
    private func cast(quality: TMDBMatchQuality?, presence: Presence) {
        let tmdbCast = presence.hasTMDB ? Self.people("T1", "T2") : []
        let provider = presence.hasProvider ? "P1, P2" : nil
        let providerCast = presence.hasProvider ? ProviderCastParser.members(from: provider) : []
        let result = MetadataPriority.cast(enriched: match(quality), richCast: tmdbCast, providerValue: provider)
        let expected: [CastMember] = switch quality {
        case .trusted: tmdbCast.isEmpty ? providerCast : tmdbCast
        case .weak: providerCast.isEmpty ? tmdbCast : providerCast
        case nil: providerCast
        }
        #expect(result == expected)
    }

    /// Migriert aus `EnrichmentPolicyTests.emptyProviderCastFallsBackToEnrichedCast`: Eine Anbieterliste ohne
    /// Namen (` , `) zählt als fehlend — auch bei schwacher Zuordnung füllt TMDB dann die Lücke.
    @Test("Anbieter-Besetzung ohne Namen zählt als fehlend", arguments: qualities)
    func blankProviderCastListIsMissing(quality: TMDBMatchQuality?) {
        let tmdb = Self.people("A", "B")
        let result = MetadataPriority.cast(enriched: match(quality), richCast: tmdb, providerValue: " , ")
        #expect(result == (quality == nil ? [] : tmdb))
    }

    @Test("Besetzung: höchstens zwölf aus TMDB")
    func castLimit() {
        let many = (1...20).map { CastMember(name: "N\($0)", character: nil, profileURL: nil) }
        #expect(MetadataPriority.cast(enriched: match(.trusted), richCast: many, providerValue: nil).count == 12)
    }

    // MARK: - Wertung (Stimmen-Grenze)

    @Test("Wertung: Stimmen-Grenze 19/20 bei vertrauenswürdiger Zuordnung", arguments: [19, 20, 21])
    private func ratingVoteBoundary(votes: Int) {
        let m = match(.trusted, rating: "8,5", votes: votes)
        let fields = MetadataPriority.fields(enriched: m, rich: nil, provider: .init(rating: "7,0"), contentLanguage: .german)
        #expect(fields.rating == (votes >= 20 ? "8,5" : "7,0"))
    }

    @Test("Wertung delegiert an TMDBCardRules", arguments: qualities, Presence.allCases)
    private func ratingDelegates(quality: TMDBMatchQuality?, presence: Presence) {
        let providerRating = presence.hasProvider ? "7,0" : nil
        let m = match(quality, rating: presence.hasTMDB ? "8,5" : nil, votes: 500)
        let fields = MetadataPriority.fields(enriched: m, rich: nil, provider: .init(rating: providerRating), contentLanguage: .german)
        #expect(fields.rating == TMDBCardRules.rating(match: m, providerRating: providerRating))
    }

}

/// Altersfreigabe und Gesamtauswertung (zweiter Teil, Dateigrenze der Suite-Länge).
@Suite struct MetadataPriorityFieldsTests {
    private static let qualities: [TMDBMatchQuality?] = [.trusted, .weak, nil]

    private func match(
        _ quality: TMDBMatchQuality?, poster: String? = nil, backdrop: String? = nil, genre: String? = nil,
        year: Int? = nil, title: String? = nil, rating: String? = nil, votes: Int? = nil
    ) -> TMDBMatch? {
        guard let quality else { return nil }
        return TMDBMatch(
            details: TMDBTitleDetails(
                tmdbID: 603, mediaType: .movie, posterURL: poster, backdropURL: backdrop, genre: genre,
                year: year, rating: rating, voteCount: votes, matchedTitle: title, hasFullDetails: true,
                artworkLanguage: MetadataContentLanguage.german.rawValue
            ),
            quality: quality
        )
    }

    private func rich(director: String? = nil, age: String? = nil, region: String? = nil) -> TMDBRichDetail {
        TMDBRichDetail(
            cast: [], director: director, writers: [], runtimeMinutes: nil, ageRating: age, ageRatingRegion: region
        )
    }

    // MARK: - Altersfreigabe

    private struct AgeRow: Sendable, CustomTestStringConvertible {
        let value: String?
        let region: String?
        let expected: String?
        var testDescription: String { "\(value ?? "nil") / \(region ?? "nil")" }
    }

    @Test("Altersfreigabe-Text", arguments: [
        AgeRow(value: "16", region: "DE", expected: "FSK 16"),
        AgeRow(value: "0", region: "de", expected: "FSK 0"),
        AgeRow(value: " 12 ", region: "DE", expected: "FSK 12"),
        AgeRow(value: "TV-MA", region: "US", expected: "TV-MA"),
        AgeRow(value: "16", region: nil, expected: "16"),
        AgeRow(value: "FSK 16", region: "DE", expected: "FSK 16"),
        AgeRow(value: "", region: "DE", expected: nil),
        AgeRow(value: "  ", region: "US", expected: nil),
        AgeRow(value: nil, region: "DE", expected: nil),
    ])
    private func ageRatingText(row: AgeRow) {
        #expect(MetadataPriority.ageRatingText(value: row.value, region: row.region) == row.expected)
    }

    @Test("Altersfreigabe füllt Lücken auch bei schwacher Zuordnung, ohne Treffer nur mit rich", arguments: qualities)
    private func ageRatingAllQualities(quality: TMDBMatchQuality?) {
        let r = rich(age: "16", region: "DE")
        #expect(MetadataPriority.fields(enriched: match(quality), rich: r, provider: .init(), contentLanguage: .german).ageRatingText == "FSK 16")
        #expect(MetadataPriority.fields(enriched: match(quality), rich: nil, provider: .init(), contentLanguage: .german).ageRatingText == nil)
    }

    // MARK: - Gesamtauswertung

    @Test("Ohne Treffer zeigt `fields` nur Anbieterwerte")
    func noMatchProviderOnly() {
        let provider = MetadataPriority.ProviderValues(
            title: "T", posterURL: "p.jpg", backdropURL: "b.jpg", plot: "Plot", year: 2001, genre: "Drama",
            runtimeSeconds: 6600, cast: "A, B", director: "Regie", writer: "Autor", rating: "6,5"
        )
        let fields = MetadataPriority.fields(enriched: nil, rich: nil, provider: provider, contentLanguage: .german)
        #expect(fields.title == "T")
        #expect(fields.poster == "p.jpg")
        #expect(fields.backdrop == "b.jpg")
        #expect(fields.plot == "Plot")
        #expect(fields.year == 2001)
        #expect(fields.genre == "Drama")
        #expect(fields.runtimeMinutes == 110)
        #expect(fields.cast.map(\.name) == ["A", "B"])
        #expect(fields.director == "Regie")
        #expect(fields.writer == "Autor")
        #expect(fields.rating == "6,5")
        #expect(fields.ageRatingText == nil)
    }

    @Test("Widersprüchliche Daten: vertrauenswürdig zeigt TMDB, schwach den Anbieter")
    func contradictingData() {
        let provider = MetadataPriority.ProviderValues(
            title: "Anbieter-Titel", posterURL: "p.jpg", backdropURL: "b.jpg", year: 2001, genre: "Drama", rating: "6,5"
        )
        let r = rich(director: "TMDB-Regie", age: "16", region: "DE")
        for quality in [TMDBMatchQuality.trusted, .weak] {
            let tmdbWins = quality == .trusted
            let m = match(
                quality, poster: "tp.jpg", backdrop: "tb.jpg", genre: "Action", year: 1999, title: "TMDB-Titel",
                rating: "8,5", votes: 100
            )
            let fields = MetadataPriority.fields(enriched: m, rich: r, provider: provider, contentLanguage: .german)
            #expect(fields.title == (tmdbWins ? "TMDB-Titel" : "Anbieter-Titel"))
            #expect(fields.poster == (tmdbWins ? "tp.jpg" : "p.jpg"))
            #expect(fields.backdrop == (tmdbWins ? "tb.jpg" : "b.jpg"))
            #expect(fields.year == (tmdbWins ? 1999 : 2001))
            #expect(fields.genre == (tmdbWins ? "Action" : "Drama"))
            #expect(fields.rating == (tmdbWins ? "8,5" : "6,5"))
            // Keine Anbieter-Regie: TMDB füllt die Lücke in beiden Güten.
            #expect(fields.director == "TMDB-Regie")
            #expect(fields.ageRatingText == "FSK 16")
        }
    }

    // MARK: - Bildkandidaten

    private func imageMatch(_ quality: TMDBMatchQuality) -> TMDBMatch {
        TMDBMatch(
            details: TMDBTitleDetails(
                tmdbID: 1, mediaType: .movie, imdbID: nil, posterURL: "tmdb-poster", backdropURL: "tmdb-scene",
                plotDeu: nil, plotEng: nil, genre: nil, year: nil, rating: nil, voteCount: nil,
                matchedTitle: nil, matchedOriginalTitle: nil, hasFullDetails: true, artworkLanguage: "de-DE"
            ),
            quality: quality
        )
    }

    @Test func imageCandidatesKeepBothSourcesInQualityOrder() {
        let provider = MetadataPriority.ProviderValues(posterURL: "prov-poster", backdropURL: "prov-scene")
        let trusted = MetadataPriority.fields(enriched: imageMatch(.trusted), rich: nil, provider: provider)
        let weak = MetadataPriority.fields(enriched: imageMatch(.weak), rich: nil, provider: provider)
        let none = MetadataPriority.fields(enriched: nil, rich: nil, provider: provider)

        #expect(trusted.posterCandidates == ["tmdb-poster", "prov-poster"])
        #expect(trusted.backdropCandidates == ["tmdb-scene", "prov-scene"])
        #expect(weak.posterCandidates == ["prov-poster", "tmdb-poster"])
        #expect(weak.backdropCandidates == ["prov-scene", "tmdb-scene"])
        #expect(none.posterCandidates == ["prov-poster"] && none.backdropCandidates == ["prov-scene"])
        #expect(trusted.poster == trusted.posterCandidates.first && weak.backdrop == weak.backdropCandidates.first)
    }
}

import Foundation
import IPTVDesignSystem
import IPTVMetadata
import IPTVPlayerSession
import IPTVProviders
import IPTVSync

/// **Was die Serien-Detailseiten zeigen — als reiner Wert** (B-902 PR 5c), damit die Verdrahtung an der sichtbaren
/// Ausgabe prüfbar ist (gehostete Tests mit widersprüchlichen Anbieter- und TMDB-Daten) und iOS, tvOS und die
/// Info-Seite nicht auseinanderlaufen. Xtream- und M3U-Serie bauen denselben Wert; sie unterscheiden sich nur in
/// den Anbieterwerten.
///
/// Basis und Treffer bleiben getrennt, `MetadataPriority.fields` wertet **einmal** aus — bisher stand derselbe
/// Genre-/Wertungs-Ausdruck an vier Stellen. Der TMDB-Titel ist nur Anzeige: `PlayableItem`, Downloads
/// (`DownloadRequestSeed`), Identität, Favoriten und `reloadFromEnrichment(title:)` behalten den Anbieter-Titel.
struct SeriesDetailDisplay {
    let fields: MetadataPriority.Fields
    private let catalogTitle: String
    /// Das echte Anbieter-Cover der Katalogzeile (Xtream) — Rückfall hinter dem Treffer nach Güte.
    private let providerPoster: String?
    /// Der Platzhalter einer M3U-Serie (Logo der ersten Episode, oft ein Folgenbild): kein Cover, daher **nie**
    /// vor TMDB — nur als letzter Rückfall (Regel der Karten, `RailArtworkStore.posterURL(seriesTitle:)`).
    private let placeholderLogo: String?
    private let providerScenes: [String]

    init(
        catalogTitle: String, providerPoster: String?, placeholderLogo: String?,
        providerBackdrop: String?, plot: String?, year: Int?, genre: String?, rating: String?, cast: String?,
        match: TMDBMatch?, rich: TMDBRichDetail?, contentLanguage: MetadataContentLanguage
    ) {
        self.catalogTitle = catalogTitle
        self.providerPoster = providerPoster
        self.placeholderLogo = placeholderLogo
        let scene = DisplayArtworkPriority.usable(providerBackdrop)
        providerScenes = [scene].compactMap { $0 }
        let provider = MetadataPriority.ProviderValues(
            title: catalogTitle, posterURL: providerPoster, backdropURL: scene,
            plot: plot, year: year, genre: genre, cast: cast, rating: rating
        )
        fields = MetadataPriority.fields(enriched: match, rich: rich, provider: provider, contentLanguage: contentLanguage)
    }

    /// Xtream-Serie: Panel (`get_series_info`) und Katalog-Cover. Ohne TMDB-Titel gilt der Katalogname, nicht der
    /// des Panels (B-975: derselbe Titel wie auf der Bühne). Vor dem Laden des Panels gilt nur der
    /// Katalogname und das Cover.
    static func xtream(
        seriesTitle: String, logoURL: String?, info: XtreamSeriesInfo?,
        tmdb: SeriesTMDBState?, contentLanguage: MetadataContentLanguage
    ) -> SeriesDetailDisplay {
        SeriesDetailDisplay(
            catalogTitle: seriesTitle, providerPoster: logoURL, placeholderLogo: nil,
            providerBackdrop: info?.info?.backdropURL, plot: info?.info?.plot, year: info?.info?.releaseYear,
            genre: info?.info?.genre, rating: info?.info?.rating, cast: info?.info?.cast,
            match: tmdb?.match, rich: tmdb?.rich, contentLanguage: contentLanguage
        )
    }

    /// M3U-Serie: Name, Beschreibung und Logo kommen aus dem Verzeichnis; sonst gibt es keine Anbieterwerte.
    static func m3u(
        series: CachedSeriesSnapshot, tmdb: SeriesTMDBState?, contentLanguage: MetadataContentLanguage
    ) -> SeriesDetailDisplay {
        SeriesDetailDisplay(
            catalogTitle: series.displayTitle, providerPoster: nil,
            placeholderLogo: series.logoURL, providerBackdrop: nil, plot: series.plot, year: nil, genre: nil,
            rating: nil, cast: nil, match: tmdb?.match, rich: tmdb?.rich, contentLanguage: contentLanguage
        )
    }

    /// Der Titel für die Anzeige (Navigationsleiste, Hero, tvOS-Layout).
    var title: String { fields.title ?? catalogTitle }
    /// Derselbe bereinigte Titel wie im iOS-Hero: ohne Sprachpräfix wie „DE - “, Qualitäts- und Herkunftsmarken (B-841).
    var heroTitle: String { DetailHeroTitle.display(title) }
    /// Die Wertung als Abzeichen-Text (`PosterRatingBadge`), `nil` heißt keine.
    var ratingText: String? { PosterRatingBadge.text(for: fields.rating) }
    /// Drehbuch als Liste für `CrewLine` und die tvOS-Werte.
    var writers: [String] { fields.writer.map { [$0] } ?? [] }

    /// Das Hero-Bild: das erste **verfügbare** Szenenbild in Gütereihenfolge, danach die Plakate. Tote Adressen
    /// (B-753) fallen je Kandidat aus — nicht erst nach der Vorrangentscheidung.
    func heroBackdropURL(isUnavailable: (String) -> Bool) -> String? {
        firstAvailable(fields.backdropCandidates + providerScenes + posterCandidates, isUnavailable: isUnavailable)
    }

    /// Das Szenenbild des Detailkopfs auf iPhone und iPad: nur echte Szenenbilder in Gütereihenfolge, **nie**
    /// ein Plakat oder Logo (B-898 R5a) — der Kopf stellt ein Plakat eingepasst statt beschnitten dar.
    func sceneURL(isUnavailable: (String) -> Bool) -> String? {
        firstAvailable(fields.backdropCandidates + providerScenes, isUnavailable: isUnavailable)
    }

    /// Das Detailplakat: das erste verfügbare Plakat in Gütereihenfolge — nie ein Szenenbild.
    func posterURL(isUnavailable: (String) -> Bool) -> String? {
        firstAvailable(posterCandidates, isUnavailable: isUnavailable)
    }

    /// Plakat-Kandidaten in Gütereihenfolge, dahinter das Anbieter-Cover und zuletzt der M3U-Platzhalter.
    var posterCandidates: [String] {
        fields.posterCandidates + [providerPoster, placeholderLogo].compactMap { $0 }
    }

    /// Der Kontext für den Player — mit denselben verfügbarkeitsgeprüften Kandidaten wie die Detailseite. Die
    /// Hochkantfläche bekommt ausschließlich Plakat-Kandidaten (B-668). Der Titel des Players bleibt der
    /// Anbieter-Titel (`PlayableItem`).
    func overlayContext(isUnavailable: (String) -> Bool) -> PlayerOverlayContext {
        let portrait = posterURL(isUnavailable: isUnavailable)
        return PlayerOverlayContext(
            posterURL: portrait ?? firstAvailable(fields.backdropCandidates + providerScenes, isUnavailable: isUnavailable),
            portraitPosterURL: portrait,
            categoryLabel: fields.genre,
            summary: fields.plot
        )
    }

    private func firstAvailable(_ candidates: [String], isUnavailable: (String) -> Bool) -> String? {
        candidates.lazy.compactMap { DisplayArtworkPriority.usable($0) }.first { !isUnavailable($0) }
    }
}

/// Die Folgentexte einer Staffel **samt der Werknummer, für die sie geladen wurden**. Wechselt der Treffer der
/// Seite (andere Werknummer), darf der alte Index nie unter dem neuen erscheinen: Ein Text an der falschen Folge
/// wäre derselbe Schaden wie ein Text eines anderen Werks (Nummern-Zuordnung, `EpisodePlotIndex`).
struct SeriesEpisodePlots: Equatable {
    let tmdbID: Int?
    let index: EpisodePlotIndex

    static let empty = SeriesEpisodePlots(tmdbID: nil, index: .empty)

    /// Der Index, aber nur für das Werk, für das er geladen wurde — sonst leer.
    func index(for currentTMDBID: Int?) -> EpisodePlotIndex {
        guard let tmdbID, tmdbID == currentTMDBID else { return .empty }
        return index
    }
}

/// Auslöse-Schlüssel für den Staffel-Abruf der Folgentexte (beide Serienseiten). Eigener Typ statt eines
/// zusammengesetzten Textes: Er macht sichtbar, woran der Abruf hängt, und Swift prüft die Gleichheit. Serie,
/// **TMDB-Nummer**, Staffel und **Inhaltssprache** gehören dazu — ein neues Werk oder ein Sprachwechsel lädt neu.
///
/// **Erst nach dem verbindlichen Detailergebnis**: Der lokal gelesene Treffer vor der Vollauflösung ist
/// nur vorläufig — die Auflösung kann ihn verwerfen (404, anderes Werk). `tmdbID(for:isBinding:)` gibt die Nummer
/// deshalb erst frei, wenn der Lauf ein Ergebnis hat (auch einen zulässigen gespeicherten Rückfall, dessen
/// gespeicherte Staffeltexte ohne Netz erscheinen); davor gibt es weder einen Staffelabruf noch Staffeltexte.
struct SeriesEpisodePlotRequest: Equatable {
    let seriesKey: String
    let tmdbID: Int?
    let season: Int?
    let language: MetadataContentLanguage

    static func tmdbID(for state: SeriesTMDBState?, isBinding: Bool) -> Int? {
        isBinding ? state?.match.details.tmdbID : nil
    }
}

/// **Wann ein Download sein Serienplakat festhalten darf** (B-902 PR 5c). Die Folgenliste ist
/// bedienbar, bevor das verbindliche Detailergebnis da ist; ein davor gespeichertes Bild (Anbieter-Cover oder das
/// Plakat eines vorläufigen Treffers) bliebe dauerhaft stehen, denn der Nachtrag und `storeIfMissing` überspringen
/// Zeilen mit Bild. Deshalb: Einreihen sofort, **Bild nur aus dem verbindlichen Kandidaten**.
enum SeriesDownloadPoster {
    /// Der Kandidat — `nil`, solange das Ergebnis nicht verbindlich ist (dann wird nichts gespeichert); danach das
    /// erste verfügbare Plakat der Seite in Gütereihenfolge.
    static func candidate(display: SeriesDetailDisplay, isBinding: Bool, isUnavailable: (String) -> Bool) -> String? {
        isBinding ? display.posterURL(isUnavailable: isUnavailable) : nil
    }

    /// Schlüssel des Nachtrags: Fingerabdruck, Werk, Güte, Freigabe **und der tatsächlich gewählte Kandidat** — ändert sich
    /// nur das Plakat (gleiches Werk, gleiche Güte), läuft der Nachtrag erneut.
    static func backfillPolicy(
        fingerprint: String, state: SeriesTMDBState?, isBinding: Bool, candidate: String?
    ) -> String {
        let work = state?.match.details.tmdbID ?? 0
        return "\(fingerprint)|\(work)|\(state?.match.quality == .trusted)|\(isBinding)|\(candidate ?? "-")"
    }
}

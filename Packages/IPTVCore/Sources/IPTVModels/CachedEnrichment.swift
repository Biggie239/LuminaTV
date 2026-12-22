import Foundation
import SwiftData

/// **Alter TMDB-Anreicherungs-Cache von Version 1.1 (B-311/B-312) — seit B-822 (PR 6) ohne Leser und
/// ohne Schreiber.** Der Typ bleibt im Schema registriert, weil Schemaänderungen additiv bleiben
/// (kein Entfernen von Modelltypen). Den Inhalt räumt `LegacyEnrichmentPurge` einmalig, idempotent
/// und im Hintergrund weg; Nachfolger ist `CachedTitleEnrichment` (TheTVDB).
///
/// Ursprünglich analog zu `CachedProgramme`: NICHT über CloudKit synchronisiert, reiner Lesecache.
@Model
public final class CachedEnrichment {
    // Beschleunigt den Cache-Lookup (früher `EnrichmentStore.cached(tmdbID:mediaType:)`) — Film 42 und
    // Serie 42 sind unabhängige TMDB-ID-Räume, daher der zusammengesetzte Schlüssel.
    #Index<CachedEnrichment>(
        [\.tmdbID, \.mediaTypeRawValue], [\.searchKey], [\.alternateSearchKey]
    )

    public var tmdbID: Int = 0
    /// Gespeicherte Roh-Form der Medienart (`"movie"`/`"tv"`) — wie bei `CachedChannel
    /// .kindRawValue`: `#Predicate` kann keine Enums vergleichen, daher der `rawValue` hier und
    /// eine typisierte Fassade im Aufrufer (`IPTVMetadata.TitleMediaType`).
    public var mediaTypeRawValue: String = ""
    public var posterURL: String?
    public var backdropURL: String?
    public var plot: String?
    public var genre: String?
    public var rating: String?
    public var year: Int?
    /// Normalisierter Suchschlüssel (`"movie|titel|2019"`), unter dem dieser Treffer per
    /// Titel-Suche gefunden wurde — macht den Cache auch OHNE Panel-tmdbID auffindbar
    /// (sonst liefe die Titel-Suche bei jedem Detail-Öffnen ins Netz).
    /// nil bei Treffern, die direkt über die tmdbID kamen.
    public var searchKey: String?
    /// **Der zweite Name desselben Films** (B-753 Schritt ②).
    ///
    /// Raster und Detailseite fragen mit verschiedenen Schluesseln nach demselben Titel: Das
    /// Raster kennt nur den rohen Katalognamen, die Detailseite nimmt den Panel-Titel und das
    /// Jahr aus `releasedate`.
    ///
    /// **Praezise zum Jahr**, weil daran schon ein Missverstaendnis hing: Der Raster-Schluessel
    /// entsteht ohne **Panel-Jahr**, nicht ohne Jahr. `TitleSearchKey.make(year: nil)` zieht
    /// weiterhin ein Klammer-Jahr aus dem Rohtitel (`TitleSanitizer.yearHint`). Auseinander
    /// laufen die beiden also genau dann, wenn Rohtitel und Panel verschiedene Jahre kennen —
    /// der Rohtitel keines und das Panel eines (Filme) oder umgekehrt (Serien, wo die Detailseite
    /// gar kein Panel-Jahr uebergibt). Dann heisst der eine Schluessel `movie|titel|-` und der
    /// andere `movie|titel|2010` — zwei Namen fuer eine Zeile.
    ///
    /// **Der Schaden war nicht die leere Kachel**, die entsteht seit B-753 Schritt ① nicht mehr:
    /// Das Raster sucht dann eben selbst. Es sucht aber **ohne Jahr**, und TMDB liefert dann alle
    /// Verfilmungen desselben Titels. Bei einer Neuverfilmung landete so das falsche Plakat auf
    /// der Kachel, waehrend die Detailseite mit dem Jahr die richtige fand.
    ///
    /// Ein zweites Feld statt einer Alias-Tabelle: Es gibt genau zwei Quellen fuer den Namen, und
    /// zwei indizierte Spalten sind billiger als ein zweiter Seek ueber eine eigene Tabelle.
    /// `nil` bei Zeilen, die nur unter einem Namen bekannt sind — der Normalfall.
    public var alternateSearchKey: String?
    public var fetchedAt: Date = Date()
    /// `true`, wenn diese Zeile aus einem VOLLEN Detail-Abruf (`/movie|tv/{id}`) stammt — dann
    /// trägt sie Genre/Plot. `false` für such-basierte Zeilen (Karten-Poster-Pfad):
    /// die TMDB-Suche liefert kein Genre/Plot, deshalb dürfen solche Teil-Zeilen einen
    /// Detail-Lookup per tmdbID NICHT befriedigen — sonst bliebe die Detailseite ohne Genre.
    /// Default `false`: Bestands-Cachezeilen (vor diesem Feld) gelten als Teil und werden beim
    /// nächsten Detail-Öffnen einmal frisch geladen.
    public var hasFullDetails: Bool = false
    /// Sprache der textuellen TMDB-Anreicherung. `nil` kennzeichnet Bestandszeilen vor B-518;
    /// sie werden beim nächsten Zugriff einmalig in der aktuellen Systemsprache erneuert.
    public var contentLanguageRawValue: String?
    /// TMDB-Titel des gespeicherten Treffers (B-809) — nur für die Match-Prüfung in
    /// dem früheren `TMDBSearchMatch.accepts`. Die UI zeigt weiterhin den Katalogtitel. `nil` bei
    /// Bestandszeilen vor diesem Feld: solche Zeilen gelten als untrusted und werden neu
    /// aufgelöst.
    public var matchedTitle: String?
    /// Originaltitel parallel zu `matchedTitle` — sonst scheitern Cache-Hits, wenn der
    /// Katalog nur über `originalTitle` gematcht hat (lokalisiert vs. Original).
    public var matchedOriginalTitle: String?

    public init(
        tmdbID: Int = 0,
        mediaTypeRawValue: String = "",
        posterURL: String? = nil,
        backdropURL: String? = nil,
        plot: String? = nil,
        genre: String? = nil,
        rating: String? = nil,
        year: Int? = nil,
        searchKey: String? = nil,
        alternateSearchKey: String? = nil,
        fetchedAt: Date = Date(),
        hasFullDetails: Bool = false,
        contentLanguageRawValue: String? = nil,
        matchedTitle: String? = nil,
        matchedOriginalTitle: String? = nil
    ) {
        self.tmdbID = tmdbID
        self.mediaTypeRawValue = mediaTypeRawValue
        self.posterURL = posterURL
        self.backdropURL = backdropURL
        self.plot = plot
        self.genre = genre
        self.rating = rating
        self.year = year
        self.searchKey = searchKey
        self.alternateSearchKey = alternateSearchKey
        self.fetchedAt = fetchedAt
        self.hasFullDetails = hasFullDetails
        self.contentLanguageRawValue = contentLanguageRawValue
        self.matchedTitle = matchedTitle
        self.matchedOriginalTitle = matchedOriginalTitle
    }
}

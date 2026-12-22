import Foundation
import SwiftData

/// Lokaler TMDB-Anreicherungs-Cache für 2.0 (B-902, Plan 6.1) — **nicht verdrahtet** bis PR 4a.
/// Dieselben Regeln wie die Vorgänger: nie über CloudKit synchronisiert (Regel 3), reiner
/// Lesecache, jederzeit neu befüllbar, 30 Tage Haltbarkeit, nur erfolgreiche Abrufe landen hier.
///
/// **Warum eine neue Tabelle statt `CachedEnrichment` (TMDB 1.1):** Die Builds 1.2 bis 1.4 leeren
/// jene Tabelle bei jedem Start (`LegacyEnrichmentPurge`); ein Wechsel zwischen 1.4- und
/// 2.0-Build auf demselben Gerät träfe sonst den neuen Bestand. `CachedTitleEnrichment` umzuwidmen
/// verbietet Invariante I1 — eine TheTVDB-Nummer landet nie in einem TMDB-Feld.
///
/// **Die Zeile ist ein TMDB-Werk**, genau eine je (`tmdbID`, `mediaTypeRawValue`). Eine eigene
/// Spalte für die Anbieter-Kennung gibt es nicht: Bei TMDB *ist* die Kennung des Anbieters die
/// Zeilennummer. Die Namen (`searchKey`, `alternateSearchKey`) sind die Adresse für Katalogzeilen
/// ohne Kennung.
///
/// **Keine Güte-Spalte:** Ob die Zuordnung eines Katalogeintrags zu dieser Zeile vertrauenswürdig
/// ist, gehört zur Verbindung und nicht zum Werk; sie wird bei jedem Lesen berechnet
/// (`TMDBMatchQuality`, Plan 5.2).
///
/// Texte stehen in beiden Fassungen nebeneinander (`plotDeu`, `plotEng`); welche gilt, entscheidet
/// `PlotSelection`. Die Bilder dagegen liefert TMDB je Sprache: `artworkLanguage` hält fest, in
/// welcher Inhaltssprache Poster und Szenenbild gewählt wurden.
@Model
public final class CachedTMDBTitle {
    // Film 42 und Serie 42 sind getrennte Nummernräume, daher der zusammengesetzte Schlüssel.
    #Index<CachedTMDBTitle>([\.tmdbID, \.mediaTypeRawValue], [\.searchKey], [\.alternateSearchKey])

    public var tmdbID: Int = 0
    /// `"movie"` / `"tv"` (`TitleMediaType.rawValue`) — `#Predicate` kann keine Enums vergleichen.
    public var mediaTypeRawValue: String = ""
    /// IMDb-Nummer (`tt…`) aus `external_ids`; erst nach dem Detailabruf gefüllt. Leser sind die
    /// Folgefunktionen 2.0-6 und 2.0-8 (bewusste, im ADR vermerkte Ausnahme von „nichts auf Vorrat").
    public var imdbID: String?
    /// Normalisierter Suchschlüssel, unter dem dieser Treffer per Titel gefunden wurde.
    public var searchKey: String?
    /// Zweiter Name derselben Zeile (Raster-Name gegen Detail-Name).
    public var alternateSearchKey: String?
    public var posterURL: String?
    public var backdropURL: String?
    public var plotDeu: String?
    public var plotEng: String?
    public var genre: String?
    public var year: Int?
    /// `vote_average`, schon auf eine Nachkommastelle formatiert („7.4").
    public var rating: String?
    /// `vote_count` — die Wertung gilt erst ab einer Mindestzahl an Stimmen (Plan 5.3, F7).
    public var voteCount: Int?
    /// Titel in der Inhaltssprache des Abrufs (`title`/`name`).
    public var matchedTitle: String?
    /// `original_title`/`original_name`.
    public var matchedOriginalTitle: String?
    /// `true` nur nach dem Detailabruf (Genres, beide Texte, IMDb-Nummer).
    public var hasFullDetails: Bool = false
    /// Versionierte reiche Detailangaben samt eigenem Abrufzeitpunkt; ausschließlich lokal.
    public var richPayload: Data?
    /// Nach welcher Regel die Bilder gewählt wurden. Eine Zeile mit kleinerer Fassung zählt nicht
    /// als Volldetail und wird neu geholt.
    public var artworkVersion: Int = 0
    /// In welcher Inhaltssprache (`MetadataContentLanguage.rawValue`) Poster und Szenenbild
    /// abgerufen wurden. Leer, solange die Zeile keine Bilder aus einem Abruf trägt.
    public var artworkLanguage: String = ""
    public var fetchedAt: Date = Date()

    public init(
        tmdbID: Int = 0,
        mediaTypeRawValue: String = "",
        searchKey: String? = nil,
        alternateSearchKey: String? = nil,
        fetchedAt: Date = Date()
    ) {
        self.tmdbID = tmdbID
        self.mediaTypeRawValue = mediaTypeRawValue
        self.searchKey = searchKey
        self.alternateSearchKey = alternateSearchKey
        self.fetchedAt = fetchedAt
    }
}

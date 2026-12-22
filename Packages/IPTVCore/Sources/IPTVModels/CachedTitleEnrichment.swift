import Foundation
import SwiftData

/// Lokaler TheTVDB-Anreicherungs-Cache der Versionen 1.2 bis 1.4 (B-822, Plan 3.7). **Seit B-902
/// PR 8 ohne Schreiber und Leser:** Der Typ bleibt im Schema (Regel 5), den Inhalt räumt
/// `LegacyEnrichmentPurge`; 2.0 nutzt `CachedTMDBTitle`. Die Regeln waren: nie über CloudKit synchronisiert (Regel 3), reiner
/// Lesecache, jederzeit neu befüllbar, 30 Tage Haltbarkeit, und nur erfolgreiche Abrufe landen hier.
///
/// **Die Zeile ist ein TheTVDB-Titel**, genau eine je (`tvdbID`, `mediaTypeRawValue`). Die
/// Anbieter-Kennung (`providerTMDBID`) ist nur die Adresse, unter der die Katalogzeile ihn
/// wiederfindet; die Namen (`searchKey`, `alternateSearchKey`) sind die Adresse für Zeilen ohne
/// Kennung. Beides ist eine Spalte der Zeile und kein Schlüssel von ihr.
///
/// **Texte ohne Sprachspalte:** Anders als bei `CachedEnrichment` trägt eine Zeile beide Fassungen
/// des Textes (`plotDeu`, `plotEng`); welche gezeigt wird, entscheidet beim Lesen `PlotSelection`.
/// Für die Texte braucht ein Wechsel der Inhaltssprache deshalb keinen Neuabruf.
///
/// **Die Bildwahl dagegen ist sprachabhängig:** `TVDBBackdropChoice` wählt das Szenenbild auch nach
/// Sprache. `artworkVersion` und `artworkLanguage` halten fest, nach welcher Regel und in welcher
/// Sprache gewählt wurde; weicht eins davon ab, gilt die volle Zeile nur noch als Teiltreffer und
/// wird bei Bedarf über die bekannte TheTVDB-Kennung erneuert.
///
/// **Keine Wertungsspalte:** TheTVDB liefert keine Nutzerwertung (Spike 2026-10-14); ob und woher
/// eine kommt, ist Plan-Entscheidung 3.9 — keine Spalte auf Vorrat.
@Model
public final class CachedTitleEnrichment {
    // Film 42 und Serie 42 sind getrennte Nummernräume, daher der zusammengesetzte Schlüssel.
    // Die Kennung hat einen eigenen Index: Der Lesepfad mit Kennung sucht nur über sie.
    #Index<CachedTitleEnrichment>(
        [\.tvdbID, \.mediaTypeRawValue], [\.providerTMDBID], [\.searchKey], [\.alternateSearchKey]
    )

    public var tvdbID: Int = 0
    /// `"movie"` / `"series"` (`TVDBMediaType.rawValue`) — `#Predicate` kann keine Enums vergleichen.
    public var mediaTypeRawValue: String = ""
    /// TMDB-Kennung laut Anbieter, unter der `search/remoteid` diesen Titel geliefert hat.
    public var providerTMDBID: Int?
    /// Normalisierter Suchschlüssel, unter dem dieser Treffer per Titel gefunden wurde.
    public var searchKey: String?
    /// Zweiter Name derselben Zeile (Raster-Name gegen Detail-Name, siehe
    /// `CachedEnrichment.alternateSearchKey`).
    public var alternateSearchKey: String?
    public var posterURL: String?
    public var backdropURL: String?
    public var plotDeu: String?
    public var plotEng: String?
    public var genre: String?
    public var year: Int?
    /// Primärname des Treffers bei TheTVDB.
    public var matchedName: String?
    /// Deutscher Name des Treffers, falls TheTVDB einen führt.
    public var matchedTranslatedName: String?
    /// `true`, wenn die Zeile aus dem vollen Abruf stammt (Übersetzungen, Genres, Hintergrund).
    /// Such- und `remoteid`-Zeilen tragen nur Poster, Jahr und Namen und befriedigen die
    /// Detailseite nicht.
    public var hasFullDetails: Bool = false
    /// Versionierte reiche Detailangaben samt eigenem Abrufzeitpunkt; ausschließlich lokal.
    public var richPayload: Data?
    /// Nach welcher Regel das Szenenbild (`backdropURL`) gewählt wurde (`TitleEnrichmentStore
    /// .artworkVersion`). Zeilen aus älteren Fassungen tragen 0 und werden neu geholt. Lokal,
    /// additiv, mit Standardwert.
    public var artworkVersion: Int = 0
    /// In welcher Inhaltssprache (`MetadataContentLanguage.rawValue`) das Szenenbild gewählt wurde —
    /// die Wahl bevorzugt neutrale oder sprachpassende Bilder. Leer bei älteren Zeilen; eine
    /// Volldetail-Zeile mit anderer Sprache als der aktuellen wird neu geholt. Lokal, additiv.
    public var artworkLanguage: String = ""
    public var fetchedAt: Date = Date()

    public init(
        tvdbID: Int = 0,
        mediaTypeRawValue: String = "",
        providerTMDBID: Int? = nil,
        searchKey: String? = nil,
        alternateSearchKey: String? = nil,
        posterURL: String? = nil,
        backdropURL: String? = nil,
        plotDeu: String? = nil,
        plotEng: String? = nil,
        genre: String? = nil,
        year: Int? = nil,
        matchedName: String? = nil,
        matchedTranslatedName: String? = nil,
        hasFullDetails: Bool = false,
        fetchedAt: Date = Date()
    ) {
        self.tvdbID = tvdbID
        self.mediaTypeRawValue = mediaTypeRawValue
        self.providerTMDBID = providerTMDBID
        self.searchKey = searchKey
        self.alternateSearchKey = alternateSearchKey
        self.posterURL = posterURL
        self.backdropURL = backdropURL
        self.plotDeu = plotDeu
        self.plotEng = plotEng
        self.genre = genre
        self.year = year
        self.matchedName = matchedName
        self.matchedTranslatedName = matchedTranslatedName
        self.hasFullDetails = hasFullDetails
        self.fetchedAt = fetchedAt
    }
}

import Foundation
import SwiftData

/// Lokaler Cache für die Film-Beschreibung des Xtream-Anbieters (`get_vod_info`), eine Zeile je
/// (Quelle, Stream) — B-822, Plan 3.5.
///
/// **Je Quelle und Stream, nicht je Film:** Der Text gehört der Fassung des Anbieters, nicht dem
/// Film an sich. Dieselbe Film-Kennung kann bei zwei Anbietern verschiedene Texte tragen.
///
/// **Rein lokal, nie über CloudKit** (Regel 3): Ein Lesecache, jederzeit neu befüllbar. Es landen
/// ausschließlich erfolgreiche Antworten hier — ein Fehler (inkl. 429/Timeout) wird nie als „keine
/// Beschreibung" gespeichert. Die Zeile folgt der Quelle: `removeAll(sourceID:)` räumt sie mit.
///
/// Kein `@Attribute(.unique)`: Der Schreibpfad (`ProviderDetailCache`) hält die Eindeutigkeit je
/// (Quelle, Stream) selbst.
@Model
public final class CachedProviderDetail {
    #Index<CachedProviderDetail>([\.sourceID, \.streamID])

    public var sourceID: UUID = UUID()
    /// `CachedChannel.streamID` der VOD-Zeile als Text (wie `MetadataProvider.metadata(for:)`).
    public var streamID: String = ""
    public var title: String?
    public var posterURL: String?
    public var plot: String?
    public var rating: String?
    public var genre: String?
    public var year: Int?
    public var durationSeconds: Int?
    /// TMDB-Nummer, die der Anbieter selbst mitliefert.
    public var providerTMDBID: Int?
    /// B-856: Besetzung und Regie, roh wie vom Panel.
    public var cast: String?
    public var director: String?
    /// B-856: Wurde die Zeile schon mit Besetzung und Regie geschrieben? `false` trennt ältere
    /// Zeilen von solchen, bei denen der Anbieter schlicht nichts liefert. Lokal und additiv.
    public var hasCredits: Bool = false
    /// B-889: Querbild-Adresse des Anbieters (`backdrop_path`), erste brauchbare.
    public var backdropURL: String?
    /// B-889: Wurde die Zeile schon auf das Querbild geprüft? `false` trennt ältere Zeilen von
    /// solchen, bei denen der Anbieter schlicht kein Bild liefert. Lokal und additiv.
    public var backdropChecked: Bool = false
    public var fetchedAt: Date = Date()

    public init(
        sourceID: UUID = UUID(),
        streamID: String = "",
        title: String? = nil,
        posterURL: String? = nil,
        plot: String? = nil,
        rating: String? = nil,
        genre: String? = nil,
        year: Int? = nil,
        durationSeconds: Int? = nil,
        providerTMDBID: Int? = nil,
        cast: String? = nil,
        director: String? = nil,
        hasCredits: Bool = false,
        backdropURL: String? = nil,
        backdropChecked: Bool = false,
        fetchedAt: Date = Date()
    ) {
        self.sourceID = sourceID
        self.streamID = streamID
        self.title = title
        self.posterURL = posterURL
        self.plot = plot
        self.rating = rating
        self.genre = genre
        self.year = year
        self.durationSeconds = durationSeconds
        self.providerTMDBID = providerTMDBID
        self.cast = cast
        self.director = director
        self.hasCredits = hasCredits
        self.backdropURL = backdropURL
        self.backdropChecked = backdropChecked
        self.fetchedAt = fetchedAt
    }
}

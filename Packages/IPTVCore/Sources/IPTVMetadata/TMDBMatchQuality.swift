import Foundation

/// Wie sehr eine TMDB-Zeile zu **einem bestimmten** Katalogeintrag passt (B-902, Plan 5.2).
///
/// Solange der Anbieter Vorrang hatte, konnte eine falsche Zuordnung nur Lücken falsch füllen. Mit
/// TMDB-Vorrang überschriebe sie richtige Anbieterdaten — Plakat, Text und Besetzung eines anderen
/// gleichnamigen Werks. Deshalb gewinnt TMDB nur bei vertrauenswürdiger Zuordnung.
///
/// **Eine reine Funktion aus Katalogeintrag und Zeile, bei jedem Lesen berechnet.** Sie steht nicht
/// in der Werkzeile: Dieselbe Serie kann von einer Playlist über die Kennung und von einer anderen
/// nur über den Namen gefunden werden, und ein gespeicherter Wert an der gemeinsamen Zeile vererbte
/// sich falsch. Verglichen werden nur zwei vorhandene Werte exakt — unabhängig von
/// Besuchsreihenfolge und Cache-Zustand.
public enum TMDBMatchQuality: Sendable, Equatable {
    /// TMDB gewinnt gegen Anbieterdaten.
    case trusted
    /// TMDB füllt nur Lücken; der Anbieter behält Vorrang.
    case weak

    /// Größter Jahresabstand, der noch als „passt" gilt (vorläufig bis zur Messung in PR 4a, F6).
    public static let yearTolerance = 1

    /// - Parameters:
    ///   - identity: die Katalogzeile, **so wie gelesen** — eine für die Sitzung zurückgewiesene
    ///     Kennung ist hier schon entfernt (`droppingProviderID`) und zählt nicht.
    ///   - catalogYear: das Jahr des Katalogeintrags (Panel-Jahr oder Jahr im Titel), sonst `nil`.
    ///   - details: die gelesene TMDB-Zeile.
    public static func evaluate(identity: EnrichmentIdentity, catalogYear: Int?, details: TMDBTitleDetails) -> Self {
        if let providerID = identity.providerTMDBID,
           providerID == details.tmdbID, identity.mediaType == details.mediaType {
            return .trusted
        }
        if let catalogYear, let rowYear = details.year, abs(catalogYear - rowYear) <= yearTolerance {
            return .trusted
        }
        return .weak
    }
}

/// Eine gelesene Zeile samt der Güte ihrer Verbindung zum Katalogeintrag.
public struct TMDBMatch: Sendable, Equatable {
    public let details: TMDBTitleDetails
    public let quality: TMDBMatchQuality

    public init(details: TMDBTitleDetails, quality: TMDBMatchQuality) {
        self.details = details
        self.quality = quality
    }
}

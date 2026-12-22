import Foundation

/// Reihenfolge der Senderliste einer Live-Kategorie (B-903).
///
/// Ein eigener Typ statt `CatalogSortOrder`: Filme und Serien kennen „Anbieter-Reihenfolge"
/// nicht als Menüpunkt, und „zuletzt hinzugefügt" ergibt für Sender keinen Sinn. Die Wahl gilt
/// gerätelokal für den ganzen Live-Bereich (ein Schlüssel, wie `sortOrder.vod` und
/// `sortOrder.series`) und fällt mit dem Quellen-Reset (`SourceScopedDefaultsReset`).
public enum LiveChannelSortOrder: String, Sendable, CaseIterable {
    /// Anbieter-Reihenfolge: die Position in Playlist bzw. API-Antwort (`importOrder`); bei einer
    /// Quelle mit Sendernummern (`tvg-chno`) stehen die Nummern vorn. Ab Werk.
    case playlist
    case nameAsc
    case nameDesc

    /// Der Schlüssel der gerätelokalen Wahl.
    public static let storageKey = "sortOrder.live"

    /// Die Wahl aus dem gespeicherten Rohwert. Fehlender oder unbekannter Wert → `.playlist`.
    public init(storedValue: String?) {
        self = storedValue.flatMap(LiveChannelSortOrder.init(rawValue:)) ?? .playlist
    }
}

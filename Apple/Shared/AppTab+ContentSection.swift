import IPTVDesignSystem
import IPTVSync

/// B-877: Kleber zwischen dem Tab der Oberfläche (`AppTab`, `IPTVDesignSystem`) und dem
/// Inhaltsbereich des Pakets (`ContentSection`, `IPTVSync`). Suche, Mehr und Einstellungen sind
/// keine ausblendbaren Bereiche und haben deshalb kein Gegenstück.
extension AppTab {
    var contentSection: ContentSection? {
        switch self {
        case .home: .home
        case .films: .films
        case .series: .series
        case .liveTV: .liveTV
        case .search, .more, .settings: nil
        }
    }

    init(_ section: ContentSection) {
        switch section {
        case .home: self = .home
        case .films: self = .films
        case .series: self = .series
        case .liveTV: self = .liveTV
        }
    }
}

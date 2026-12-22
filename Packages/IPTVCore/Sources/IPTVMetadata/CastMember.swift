import Foundation

/// Ein Besetzungs-Eintrag für die Detailseite. `profileURL` ist bereits die volle Anzeige-URL —
/// Aufrufer müssen nie zwischen rohem Pfad und URL unterscheiden. Der Typ ist `Codable`, weil
/// `CachedTitleEnrichment` die Liste als JSON ablegt.
public struct CastMember: Sendable, Equatable, Codable {
    public let name: String
    public let character: String?
    public let profileURL: String?

    public init(name: String, character: String?, profileURL: String?) {
        self.name = name
        self.character = character
        self.profileURL = profileURL
    }
}

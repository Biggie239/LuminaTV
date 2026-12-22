import Foundation

/// Staffel und Folge — beide zählen ab 1 (B-907). Ungültige Zahlen ergeben `nil`.
public struct EpisodeNumbering: Sendable, Equatable, Hashable {
    public let season: Int
    public let episode: Int

    public init?(season: Int, episode: Int) {
        guard season >= 1, episode >= 1 else { return nil }
        self.season = season
        self.episode = episode
    }
}

/// Vollständige Adresse einer Folge beim Abschnittsdienst: IMDb-Kennung der SERIE plus
/// Staffel/Folge. Marken dürfen nur bei identischer Referenz gelten (Plan 11, A5).
public struct EpisodeSegmentReference: Sendable, Equatable, Hashable {
    public let imdbID: String
    public let numbering: EpisodeNumbering

    /// `imdbID` muss `^tt[0-9]{7,8}$` entsprechen (nur ASCII-Ziffern, kein Zeilenumbruch).
    public init?(imdbID: String, numbering: EpisodeNumbering) {
        guard Self.isValid(imdbID: imdbID) else { return nil }
        self.imdbID = imdbID
        self.numbering = numbering
    }

    public init?(imdbID: String, season: Int, episode: Int) {
        guard let numbering = EpisodeNumbering(season: season, episode: episode) else { return nil }
        self.init(imdbID: imdbID, numbering: numbering)
    }

    private static func isValid(imdbID: String) -> Bool {
        let bytes = Array(imdbID.utf8)
        guard (9...10).contains(bytes.count), bytes[0] == 0x74, bytes[1] == 0x74 else { return false }
        return bytes.dropFirst(2).allSatisfy { (0x30...0x39).contains($0) }
    }
}

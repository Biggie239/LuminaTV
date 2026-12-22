import SwiftUI
import IPTVSync

/// Gemeinsame Präsentationsdaten einer Folge. Auswahl und Fortschrittszustand stammen bereits
/// aus `SeriesEpisodeProgressResolver`; diese Struktur ergänzt nur darstellbare Providerdaten.
struct SeriesEpisodePresentation: Identifiable {
    let episode: SeriesEpisodeProgressResolver.Episode
    let title: String
    let imageURL: String?
    let durationText: String?
    let plot: String?
    let isFinished: Bool
    let progressFraction: Double?
    let remainingText: String?
    let isLatest: Bool

    var id: String { episode.id }
}

extension SeriesEpisodePresentation {
    /// DES-0013: Überzeile der Folgenzeile. Ist der Titel nur der Rückfallwert „Folge N" (B-781),
    /// würde die Überzeile ihn wörtlich wiederholen. Dann zeigt sie „S01 E01"; ohne Staffelnummer
    /// entfällt sie ganz, weil der Titel dieselbe Auskunft schon gibt. Mit echtem Titel bleibt
    /// die Überzeile unverändert.
    var eyebrowText: String? {
        guard title == episode.episodeLabel else { return episode.episodeLabel }
        guard let season = episode.seasonNumber, let number = episode.episodeNumber else { return nil }
        return "S\(Self.twoDigit(season)) E\(Self.twoDigit(number))"
    }

    private static func twoDigit(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }
}

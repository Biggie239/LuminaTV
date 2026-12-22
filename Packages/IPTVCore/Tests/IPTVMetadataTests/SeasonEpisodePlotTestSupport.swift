import Foundation
@testable import IPTVMetadata

/// B-781: Cache und Lade-Ablauf liefern seit dem Folgentitel eine Liste von Folgen statt einer
/// Zuordnung „Nummer → Text". Die Zusagen der bestehenden Prüfungen (welcher Text hängt an
/// welcher Nummer, was zählt als Treffer) sind davon unberührt — diese Helfer stellen die alte
/// Sicht wieder her, damit die Prüfungen weiter das prüfen, was sie prüfen sollen.
extension Optional where Wrapped == [SeasonEpisodePlot] {
    /// Die Beschreibungen nach Folgennummer. `nil` bleibt `nil` — der Unterschied zwischen
    /// „nicht abgerufen" und „abgerufen, aber ohne Texte" ist der Kern dieser Prüfungen.
    var plotsByNumber: [Int: String]? {
        map { episodes in
            var result: [Int: String] = [:]
            for episode in episodes {
                guard let plot = episode.plot, !plot.isEmpty else { continue }
                result[episode.episodeNumber] = plot
            }
            return result
        }
    }

    /// Die Folgentitel nach Folgennummer.
    var titlesByNumber: [Int: String]? {
        map { episodes in
            var result: [Int: String] = [:]
            for episode in episodes {
                guard let title = episode.title, !title.isEmpty else { continue }
                result[episode.episodeNumber] = title
            }
            return result
        }
    }
}

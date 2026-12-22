import Foundation
import IPTVModels

/// **Die Abbildung des Titelstands auf die Folgen der eigenen Fassung** (B-908 P5d, Plan §29.29.2 A) — eine reine Funktion
/// ohne Speicher, Uhr und Oberfläche. Sie nimmt den eigenen Stand der Seite (`own`, je eigener Stream-Kennung) und die
/// Lesung fremder Stände (`reading`) und liefert den Stand, den die Seite zeigt: wieder **nur unter eigenen
/// Stream-Kennungen**, nie mit Titel, Serientitel oder Endung der fremden Zeile (Regel 5).
///
/// Je eigener Folge, in dieser Reihenfolge:
/// - **Regel 0:** Steht die eigene Kennung in `reading.withheld` (einzeln gesperrte Folge), gilt der eigene Stand.
/// - **Regel 1:** Ohne beide Nummern, mit ungültigem Paar (`EpisodeNumbering` verlangt ≥ 1), mit einem Paar, das in der
///   eigenen Liste auf mehrere Streams fällt, oder mit einem Stream, der in der Liste zu verschiedenen Paaren gehört:
///   eigener Stand.
/// - **Regel 2:** Kein fremder Stand zum Paar, oder er ist nicht **echt** jünger (`updatedAt`; Gleichstand heißt eigener):
///   eigener Stand. Ohne eigenen Stand zählt jeder fremde Stand als jünger.
/// - **Regel 3:** Fremd jünger und fertig: ein Stand „fertig“ unter der eigenen Kennung.
/// - **Regel 4:** Fremd jünger und nicht fertig: genau `TitleStandResolution.shown` (§25.12) — der fremde Stand (unter
///   der eigenen Kennung), der eigene Stand oder gar keiner.
public enum TitleEpisodeMapping {
    public static func shown(
        episodes: [SeriesEpisodeProgressResolver.Episode], own: [String: WatchProgressSnapshot],
        reading: TitleEpisodeStandReading, sourceID: UUID
    ) -> [String: WatchProgressSnapshot] {
        guard !reading.foreign.isEmpty else { return own }

        // Regel 1: Welche eigenen Streams haben ein eindeutiges Paar, das nur sie tragen?
        var numberingsByStream: [String: Set<EpisodeNumbering?>] = [:]
        for episode in episodes {
            numberingsByStream[episode.streamID, default: []].insert(numbering(of: episode))
        }
        var streamsByPair: [EpisodeNumbering: Set<String>] = [:]
        for (streamID, numberings) in numberingsByStream where numberings.count == 1 {
            if let pair = numberings.first ?? nil { streamsByPair[pair, default: []].insert(streamID) }
        }

        var result = own
        for (pair, streams) in streamsByPair where streams.count == 1 {
            guard let streamID = streams.first, !reading.withheld.contains(streamID),
                  let foreign = reading.foreign[pair],
                  numberingsByStream[foreign.streamID] == nil   // ein „fremder“ Stand mit eigener Kennung ist ein Fehler des Lesers
            else { continue }
            let ownSnapshot = own[streamID]
            if let ownSnapshot, foreign.updatedAt <= ownSnapshot.updatedAt { continue }
            if foreign.finished {
                result[streamID] = snapshot(from: foreign, streamID: streamID, sourceID: sourceID, finished: true)
                continue
            }
            let foreignSnapshot = snapshot(from: foreign, streamID: foreign.streamID, sourceID: sourceID, finished: false)
            let shown = TitleStandResolution.shown(
                TitleStandReading(title: .foreign(foreignSnapshot), ownSnapshot: ownSnapshot), own: ownSnapshot
            )
            if let shown, shown.streamID == foreign.streamID {
                result[streamID] = snapshot(from: foreign, streamID: streamID, sourceID: sourceID, finished: false)
            } else {
                result[streamID] = shown   // der eigene Stand oder `nil` (kein Fortsetzpunkt)
            }
        }
        return result
    }

    private static func numbering(of episode: SeriesEpisodeProgressResolver.Episode) -> EpisodeNumbering? {
        guard let season = episode.seasonNumber, let number = episode.episodeNumber else { return nil }
        return EpisodeNumbering(season: season, episode: number)
    }

    /// Ein Stand **ohne** Titel, Serientitel und Endung der fremden Zeile (Regel 5).
    private static func snapshot(
        from stand: TitleEpisodeStand, streamID: String, sourceID: UUID, finished: Bool
    ) -> WatchProgressSnapshot {
        WatchProgressSnapshot(
            streamID: streamID, sourceID: sourceID, kind: .series, positionSeconds: stand.positionSeconds,
            durationSeconds: stand.durationSeconds, updatedAt: stand.updatedAt, finished: finished,
            displayTitle: nil, episodeSeriesTitle: nil, containerExtension: nil
        )
    }
}

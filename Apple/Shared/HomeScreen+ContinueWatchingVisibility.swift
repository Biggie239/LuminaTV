import Foundation
import SwiftData
import IPTVModels
import IPTVSync

/// Sichtbarkeits-Join für Serienfortschritt. Von `HomeScreen+ContinueWatching.swift` getrennt,
/// damit die Anzeige-Logik nicht zur zweiten Datenbank-Schicht der Datei wird.
extension HomeContent {
    struct SeriesProgressTitleKey: Hashable {
        let sourceID: UUID
        let title: String
    }

    /// Xtream-Episoden tragen ihre Episoden-ID im Fortschritt, während der Cache nur die
    /// Seriencontainer-Zeile kennt. Deshalb kann der reguläre `streamID`-Join die Gruppe nicht
    /// sehen. Diese gebündelte Titel-Abfrage ergänzt ihn ohne Punkt-Lookups: Ein Titel gilt nur
    /// dann als quellen-ausgeblendet, wenn alle passenden Seriencontainer ausgeblendet sind.
    func sourceHiddenEpisodeSeriesTitles(for rows: [WatchProgress]) -> Set<SeriesProgressTitleKey> {
        var titlesBySource: [UUID: Set<String>] = [:]
        for row in rows {
            guard row.kind == .series,
                  let sourceID = row.sourceID,
                  sourcesByID[sourceID]?.kind == .xtream,
                  let title = row.episodeSeriesTitle,
                  !title.isEmpty
            else {
                continue
            }
            titlesBySource[sourceID, default: []].insert(title)
        }

        var visible = Set<SeriesProgressTitleKey>()
        var sourceHidden = Set<SeriesProgressTitleKey>()
        for (sourceID, titles) in titlesBySource {
            // B-612: Ohne Generationsfilter hielte eine Alt-Zeile eine aus dem Katalog entfernte
            // Serie weiter als sichtbar — die Weiterschauen-Karte bliebe stehen und liefe ins Leere.
            let channels = (try? ChannelFetch.readConsistently(
                sourceID: sourceID, kind: .series, in: modelContext
            ) { activeGeneration in
                try modelContext.fetch(ChannelFetch.seriesByTitles(
                    scope: ChannelFetch.Scope(
                        sourceID: sourceID, kind: .series, activeGeneration: activeGeneration
                    ),
                    titles: Array(titles)
                ))
            }) ?? []
            for channel in channels {
                let key = SeriesProgressTitleKey(sourceID: sourceID, title: channel.name)
                if ChannelGroupVisibility.isVisibleGroupTitle(channel.groupTitle) {
                    visible.insert(key)
                    sourceHidden.remove(key)
                } else if !visible.contains(key) {
                    sourceHidden.insert(key)
                }
            }
        }
        return sourceHidden
    }
}

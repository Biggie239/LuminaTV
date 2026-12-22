import Foundation
import SwiftUI
import IPTVMetadata
import IPTVProviders

/// B-628 (Schritt 3) — Folgen-Beschreibungen der **Xtream**-Seriendetailseite, seit B-902 PR 5c von TMDB.
///
/// Anders als bei M3U gibt es hier bereits Anbietertexte. Es gilt dieselbe Regel wie für die
/// Serienbeschreibung — vertrauenswürdig Deutsch → Anbieter → Englisch (`PlotSelection`), bei **schwacher**
/// Serienzuordnung der Anbietertext zuerst —, angewendet auf die Folgenebene.
///
/// Eigener Dateischnitt (T-007-Muster): `SeriesDetailScreen.swift` und `+Layout.swift` liegen
/// beide an ihren SwiftLint-Schwellen.
extension SeriesDetailScreen {
    func loadedView(_ info: XtreamSeriesInfo) -> some View {
        // B-628: Der Auslöser für die Folgentexte hängt hier, an dem Punkt, den beide
        // Plattform-Zweige teilen — am iOS-Episodenbrowser allein hätte die Apple TV nie welche
        // bekommen (Lehre aus der M3U-Seite).
        let season = visibleSeasonNumber(for: info)
        return platformLoadedView(info)
            .task(id: SeriesEpisodePlotRequest(
                seriesKey: seriesStreamID,
                tmdbID: SeriesEpisodePlotRequest.tmdbID(for: tmdbState, isBinding: tmdbIsBinding), season: season,
                language: contentLanguage
            )) {
                await loadEpisodePlots(season: season)
            }
    }

    /// Nummer der gerade gezeigten Staffel — der Schlüssel für den Abruf. Sie kommt aus den
    /// sichtbaren Folgen selbst; fehlt sie (Folgen ohne erkennbare Nummerierung), wird nichts
    /// abgerufen.
    func visibleSeasonNumber(for info: XtreamSeriesInfo) -> Int? {
        let entries = episodeEntries(for: info)
        let labels = orderedSeasonLabels(from: entries)
        // Dieselbe Menge wie die Zeilenwerte (Zeile mit geladener Folge), ohne sie aufzubauen (B-1001).
        let loadedIDs = Set(entries.map(\.resolverEpisode.id))
        return progressResult.rows.lazy.map(\.episode)
            .first { loadedIDs.contains($0.id) && (labels.count <= 1 || $0.seasonLabel == selectedSeasonLabel) }?
            .seasonNumber
    }

    /// Beschreibungen der gewählten Staffel laden — der Ablauf selbst liegt geteilt im Paket
    /// (`TMDBEpisodePlotLoader`), damit die Auslegungsfragen („zählt das als Treffer?", „ist das ein
    /// Fehler oder eine Antwort?") nicht ein zweites Mal von Hand beantwortet werden.
    ///
    /// Jede Zuweisung prüft vorher auf Abbruch: Beim Staffelwechsel cancelt SwiftUI den alten
    /// Lauf, und dessen später eintreffendes Ergebnis darf den Stand des neuen nicht überschreiben. Der Stand
    /// trägt die **Werknummer**, für die er geladen wurde (`SeriesEpisodePlots`).
    func loadEpisodePlots(season: Int?) async {
        guard let tmdbID = SeriesEpisodePlotRequest.tmdbID(for: tmdbState, isBinding: tmdbIsBinding), let season else {
            clearPlots()
            return
        }
        // Der Zugang wird erst verlangt, wenn wirklich ins Netz gegangen werden muss: Bereits gespeicherte
        // Texte erscheinen auch ohne Schlüssel und offline.
        let loader = EpisodePlotFlow(
            store: TMDBTitleStore.make(modelContainer: modelContext.container),
            makeAccess: makeTMDBAccess, contentLanguage: contentLanguage
        )
        // Ein Abbruch bleibt ein Abbruch (Staffelwechsel): Der alte Lauf fasst den Stand nicht an.
        guard let plots = try? await loader.plots(tmdbID: tmdbID, season: season) else {
            clearPlots()
            return
        }
        guard !Task.isCancelled else { return }
        episodePlots = SeriesEpisodePlots(tmdbID: tmdbID, index: EpisodePlotIndex(plots, season: season))
    }

    private func clearPlots() {
        guard !Task.isCancelled else { return }
        episodePlots = .empty
    }
}

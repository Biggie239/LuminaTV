import Foundation
import SwiftUI
import IPTVDesignSystem
import IPTVMetadata
import IPTVSync

extension M3USeriesDetailScreen {
    func episodeBrowser(bleedInset: CGFloat, artworkSize: CGSize) -> some View {
        let labels = orderedSeasonLabels
        let visible = presentations.filter {
            labels.count <= 1 || $0.episode.seasonLabel == selectedSeasonLabel
        }

        // Einmal je Auswertung gelesen und an Staffelmenü und Episodenzeilen weitergereicht.
        let snapshots = downloadSupport.snapshots()
        return VStack(alignment: .leading, spacing: Spacing.s16) {
            SeriesSeasonSegmentRow(
                labels: labels,
                selection: seasonSelectionBinding,
                downloadMenu: seasonDownloadMenu(for: visible, snapshots: snapshots),
                bleedInset: bleedInset
            )
            LazyVStack(alignment: .leading, spacing: Spacing.s8) {
                ForEach(visible) { item in
                    let downloadSnapshot = snapshots.snapshot(
                        forStreamID: item.episode.streamID
                    )
                    SeriesEpisodeRow(
                        item: item,
                        artworkSize: artworkSize,
                        isExpanded: expandedEpisodeID == item.id,
                        requiresStartChoice: PlaybackStartDecision.requiresChoice(
                            for: progressSnapshots[item.episode.streamID]
                        ),
                        onPlay: { resumePolicy in
                            playEpisode(episodeID: item.id, resumePolicy: resumePolicy)
                        },
                        onToggleDescription: { toggleDescription(item.id) },
                        downloadSnapshot: downloadSnapshot,
                        downloadNetworkClass: downloadNetworkClass,
                        downloadAllowsNewAttempt: allowsNewEpisodeDownloadAttempt,
                        onDownloadAction: episodeDownloadAction(
                            for: item, existing: downloadSnapshot
                        ),
                        onImageUnavailable: { artworkLoaderProvider.sharedArtworkStore.markPosterUnavailable($0, kind: $1) },
                        startChoice: startChoice(forRow: item.id)
                    )
                }
            }
        }
    }

    var presentations: [SeriesEpisodePresentation] {
        var episodeByID: [String: CachedChannelSnapshot] = [:]
        for entry in episodeEntries {
            episodeByID[entry.resolverEpisode.id] = entry.snapshot
        }
        return progressResult.rows.compactMap { row in
            guard let episode = episodeByID[row.episode.id] else {
                return nil
            }
            let snapshot = progressSnapshots[row.episode.streamID]
            return SeriesEpisodePresentation(
                episode: row.episode,
                title: episodeTitle(row.episode),
                imageURL: episodeImageURL(providerImage: episode.logoURL, episode: row.episode),
                durationText: nil,
                // B-809 / B-902 PR 5c: Episodenbeschreibung nach Güte der Serienzuordnung — vertrauenswürdig
                // Deutsch → Playlist → Englisch (B-628, `PlotSelection`), schwach die Playlist zuerst.
                plot: episodeIndex.displayPlot(
                    forEpisode: row.episode.episodeNumber, inSeason: row.episode.seasonNumber,
                    providerText: episode.plot, contentLanguage: contentLanguage, quality: episodePlotQuality
                ),
                isFinished: row.isFinished,
                progressFraction: row.progressFraction,
                remainingText: remainingText(row: row, snapshot: snapshot),
                isLatest: progressResult.cta?.action == .resume
                    && progressResult.cta?.episode.id == row.episode.id
            )
        }
    }

    /// **Das Folgenbild nach Güte** (B-902 PR 5b): TMDB-Standbild (nur aus dem Index des verbindlichen Werks) und
    /// Playlist-Bild in Gütereihenfolge, das erste **verfügbare** (tote Adressen fallen aus, B-753).
    func episodeImageURL(providerImage: String?, episode: SeriesEpisodeProgressResolver.Episode) -> String? {
        let store = artworkLoaderProvider.sharedArtworkStore
        return EpisodeImageChoice.firstAvailable(
            EpisodeImageChoice.candidates(
                tmdbStill: episodeIndex.still(forEpisode: episode.episodeNumber, inSeason: episode.seasonNumber),
                providerImage: providerImage, quality: tmdbState?.match.quality
            ),
            isUnavailable: { store.isPosterUnavailable($0) }
        )
    }

    var orderedSeasonLabels: [String] {
        var seen = Set<String>()
        return episodeEntries.compactMap { entry in
            let label = entry.resolverEpisode.seasonLabel
            return seen.insert(label).inserted ? label : nil
        }
    }

    func makeEpisodeEntries(_ loaded: [CachedChannelSnapshot]) -> [LoadedEpisode] {
        let hasNumberedSeasons = loaded.contains { $0.seasonNumber != nil }
        return loaded.enumerated().map { index, episode in
            let seasonLabel: String
            if let season = episode.seasonNumber {
                seasonLabel = String(localized: "Staffel \(season.formatted())")
            } else if hasNumberedSeasons {
                seasonLabel = String(localized: "Weitere Folgen")
            } else {
                seasonLabel = String(localized: "Folgen")
            }
            let stableID = [
                series.id,
                String(index),
                episode.seasonNumber.map(String.init) ?? "-",
                episode.episodeNumber.map(String.init) ?? "-",
                episode.streamID
            ].joined(separator: "/")
            return LoadedEpisode(
                snapshot: episode,
                resolverEpisode: .init(
                    id: stableID,
                    streamID: episode.streamID,
                    seasonLabel: seasonLabel,
                    seasonNumber: episode.seasonNumber,
                    episodeLabel: episode.episodeNumber.map { String(localized: "Folge \($0.formatted())") }
                        ?? String(localized: "Folge"),
                    episodeNumber: episode.episodeNumber
                )
            )
        }
    }

    func expandPlot() {
        if reduceMotion {
            isPlotExpanded = true
        } else {
            withAnimation(.easeInOut(duration: 0.2)) { isPlotExpanded = true }
        }
    }

    /// B-586: identisch zur Xtream-Fassung — s. `SeriesDetailScreen+Layout.callToActionLabel`.
    /// Die Übersetzung teilt sich beide Bildschirme über `SeriesCTALabelText.text(for:)`; nur die
    /// Folgen-Rückfallwerte (`episodePrefix`) unterscheiden sich und bleiben deshalb hier.
    var callToActionLabel: String? {
        guard let cta = progressResult.cta else { return nil }
        return SeriesCTALabelText.text(for: SeriesCTALabelPlan.visible(
            action: cta.action,
            remainingSeconds: cta.remainingSeconds,
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
        ))
    }

    var callToActionRequiresChoice: Bool {
        guard let cta = progressResult.cta, cta.action == .resume else { return false }
        return PlaybackStartDecision.requiresChoice(
            for: progressSnapshots[cta.episode.streamID]
        )
    }

    func playCallToAction(resumePolicy: PlaybackResumePolicy) {
        // Der direkte Weg (Apple-TV-Hauptknopf): Die Gültigkeit jetzt steht vor der Wahl von Folge und Startart. Scheitert der
        // Abruf, gilt nur der eigene Stand.
        let fresh = freshHiddenGroups()
        guard let cta = (fresh ? progressResult : ownProgressResult).cta else { return }
        playEpisode(
            episodeID: cta.episode.id,
            resumePolicy: cta.action == .resume
                ? resumePolicy
                : cta.action.playbackResumePolicy,
            fromButton: true, ownOnly: !fresh
        )
    }

    /// Startet eine Folge. `fromButton` heißt: Der Start kommt vom Hauptknopf; dann wird die **Herkunft** seines Ziels beim
    /// angenommenen Start festgehalten (B-908 P5d-3b, F3/N2) und über das Fehlerticket weitergegeben.
    func playEpisode(episodeID: String, resumePolicy: PlaybackResumePolicy, fromButton: Bool = false, ownOnly: Bool = false) {
        guard let entry = episodeEntries.first(where: {
            $0.resolverEpisode.id == episodeID
        }) else { return }
        let onlineItem = PlayableItem(
            channelSnapshot: entry.snapshot,
            title: entry.snapshot.name,
            seriesTitle: series.displayTitle,
            directoryTitleKey: series.titleKey
        )
        // S4 (B-908 P4c-2): Ein Start gilt nur unter dem Besuch seiner Entstehung — unmittelbar vor dem Schreiben.
        guard isCurrentVisit else { return }
        var selection = PlaybackSelection(
            id: entry.resolverEpisode.id,
            item: PlayableItem.preferredPlaybackItem(
                onlineItem: onlineItem,
                download: downloadSupport.snapshot(forStreamID: entry.snapshot.streamID)
            ),
            resumePolicy: resumePolicy,
            targetOrigin: ownOnly ? .own : targetOrigin(forButtonStart: fromButton),
            targetCapture: ownOnly ? nil : targetCapture(forButtonStart: fromButton)
        )
        if recordsPlayback(selection) { return }
        selection.memoID = makeMemoClaim(startItemID: selection.item.id)
        selectedPlayback = selection
    }

    func toggleDescription(_ episodeID: String) {
        expandedEpisodeID = expandedEpisodeID == episodeID ? nil : episodeID
    }

    /// B-781: Wie auf der Xtream-Seite — der Name aus der Playlist („DE - The Pitt (2025) (US)
    /// S01 E01") wird nicht mehr gezeigt. Echter Folgentitel von TMDB, sonst „Folge N".
    func episodeTitle(_ episode: SeriesEpisodeProgressResolver.Episode) -> String {
        normalized(episodeIndex.title(
            forEpisode: episode.episodeNumber, inSeason: episode.seasonNumber
        ))
            ?? episode.episodeNumber.map { String(localized: "Folge \($0.formatted())") }
            ?? String(localized: "Folge")
    }

    func episodePrefix(_ episode: SeriesEpisodeProgressResolver.Episode) -> String {
        if let season = episode.seasonNumber, let number = episode.episodeNumber {
            return "S\(twoDigit(season)) E\(twoDigit(number))"
        }
        if let number = episode.episodeNumber {
            return String(localized: "Folge \(number.formatted())")
        }
        return ""
    }

    func twoDigit(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }

    func remainingText(
        row: SeriesEpisodeProgressResolver.RowState,
        snapshot: WatchProgressSnapshot?
    ) -> String? {
        guard row.progressFraction != nil,
              let snapshot,
              snapshot.durationSeconds > 0,
              snapshot.positionSeconds > 0 else { return nil }
        let seconds = max(snapshot.durationSeconds - snapshot.positionSeconds, 0)
        return String(localized: "Noch \(minutes(seconds).formatted()) Min")
    }

    func minutes(_ seconds: Double) -> Int {
        max(Int(ceil(seconds / 60)), 1)
    }

    func normalized(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }

}

// MARK: - tvOS (B-533③ Task 3, Handoff 8g — B-464-Parität mit `SeriesDetailScreen`)

#if os(tvOS)
extension M3USeriesDetailScreen {
    /// Baut `TVSeriesDetailLayout` aus denselben Zulieferern wie `SeriesDetailScreen.tvLoadedView`
    /// (Task 2) — dasselbe Layout für beide Serien-Quellen, kein Fork. M3U liefert dieselben
    /// `SeriesEpisodePresentation`s, nur mit dünneren Feldern (kein `durationText`/`imageURL` bei
    /// vielen Playlists) — das degradiert bereits in `TVSeriesEpisodeRow` (Task 2), hier ist keine
    /// Sonderbehandlung nötig.
    var tvLoadedView: some View {
        let labels = orderedSeasonLabels
        let episodePresentations = presentations
        // Derselbe Kopf wie auf iOS — eine Stelle für alle sichtbaren Werte.
        let frame = headFrame
        let store = artworkLoaderProvider.sharedArtworkStore
        return TVSeriesDetailLayout(
            // Derselbe bereinigte Titel wie im iOS-Hero (B-841); auf iOS läuft er durch dieselbe Funktion.
            title: frame.content.heroTitle,
            isTitleHeld: frame.isHeld,
            contextTitle: nil,
            // Szenenbild und Plakat getrennt (Plan R6, Befund 6): Ein Plakat steht scharf, nie beschnitten.
            sceneURL: frame.images.sceneURL,
            posterURL: frame.images.posterURL,
            meta: frame.tvMeta(seasonCount: labels.isEmpty ? nil : labels.count),
            ratings: frame.content.ratings,
            description: frame.content.plot,
            // M3U kennt kein Anbieter-Besetzungsfeld; wie auf iOS (`seriesInformation`) zählt nur TMDB.
            cast: frame.content.cast,
            director: frame.content.director,
            writers: frame.content.writers,
            callToActionLabel: tvCallToActionLabel,
            onPlayCallToAction: { playCallToAction(resumePolicy: .automatic) },
            favoriteIdentity: favoriteIdentity,
            onDetails: { isShowingSeriesInfo = true },
            seasonLabels: labels,
            selectedSeasonLabel: seasonSelectionBinding,
            presentations: episodePresentations,
            // Weiterschauen (B-495): Fokus auf der Folge, sonst der normale Einstieg.
            entry: TVSeriesDetailLayout.entry(
                preferredEpisodeID: tvInitialScrollEpisodeID, presentations: episodePresentations,
                seasonLabels: labels, selectedSeasonLabel: selectedSeasonLabel
            ),
            onPlayEpisode: { episodeID, resumePolicy in
                playEpisode(episodeID: episodeID, resumePolicy: resumePolicy)
            },
            arrangement: TVDetailStageMetrics.arrangement(presentationRaw: artworkPresentationRaw),
            reservation: reservation(for: frame),
            onImageUnavailable: { store.markPosterUnavailable($0, kind: $1) },
            // Fassungswahl (B-908 P4d-2): Darstellung und Auswahl der Seite; ohne Hülle mit Wahl `nil` und kein Knopf.
            version: versionSwitch == nil ? nil : versionPresentation,
            onSelectVersion: chooseVersion,
            titleFavorite: tvTitleFavorite,
            requiresStartChoice: { streamID in
                PlaybackStartDecision.requiresChoice(for: progressSnapshots[streamID])
            },
            startChoice: { episodeID in startChoice(forRow: episodeID) }
        )
    }

    /// M3U-Serien haben KEINE stabile Serien-Stream-ID (nur Episoden haben eine) — Favoriten
    /// laufen über `(sourceID, Gruppe, seriesKey)` wie im Serien-Grid und im iOS-Toolbar-Stern
    /// (`body`s `if let sourceID = series.sourceID`). `nil`, wenn die Quelle der Serie entfernt
    /// wurde (`series.sourceID == nil`) — dieselbe Bedingung, der Rundbutton entfällt dann
    /// ersatzlos statt mit einer ungültigen Identität zu favorisieren.
    var favoriteIdentity: TVSeriesDetailLayout.FavoriteIdentity? {
        guard let sourceID = series.sourceID else { return nil }
        return .series(sourceID: sourceID, groupTitle: series.groupTitle, seriesKey: series.seriesKey)
    }

    /// Kompaktes Hero-CTA-Label „Weiter: S<xx> E<yy>" (Handoff 8g) — dieselben Bausteine wie
    /// `callToActionLabel` (`episodePrefix`, `progressResult.cta`), nur ohne dessen
    /// „fortsetzen/starten · noch X Min"-Suffix (Muster
    /// `SeriesDetailScreen+Layout.tvCallToActionLabel`, Task 2). M3U-`episodePrefix` kann leer
    /// sein (dünnere Daten ohne Staffel-/Folgennummer) — dann bleibt nur „Weiter" ohne S/E-Suffix.
    var tvCallToActionLabel: String? {
        guard let cta = progressResult.cta else { return nil }
        switch cta.action {
        case .resume, .play:
            let prefix = episodePrefix(cta.episode)
            return prefix.isEmpty
                ? String(localized: "Weiter")
                : String(localized: "Weiter: \(String(prefix))")
        case .restart:
            return String(localized: "Von vorn beginnen")
        }
    }

    /// Initiales Scroll-Ziel (B-495): nur wenn die — beim Weiterschauen-Einstieg auf
    /// den bevorzugten Eintrag umgebaute — CTA WIRKLICH auf `preferredEpisodeStreamID` zeigt. Deckt
    /// beide Nicht-Scroll-Fälle ab: frischer Aufruf (nil → kein Match, Hero bleibt) und veralteter
    /// Continue-Watching-Eintrag (Episode nicht mehr geliefert → CTA nicht umgebaut → kein Match).
    var tvInitialScrollEpisodeID: String? {
        progressResult.cta?.episode.streamID == preferredEpisodeStreamID
            ? progressResult.cta?.episode.id : nil
    }

    /// Baut `TVSeriesInfoModel` (10a) rein aus bereits geladenen Werten — kein zusätzlicher
    /// Provider-/TMDB-Zugriff (Muster `SeriesDetailScreen+Layout.buildInfoModel`). M3U-Serien haben KEIN
    /// Provider-`cast`-Feld — dieselbe TMDB-Quelle gilt hier für die Besetzung wie auf iOS.
    func buildInfoModel() -> TVSeriesInfoModel {
        let labels = orderedSeasonLabels
        let head = headFrame.content
        return TVSeriesInfoModel(
            title: head.heroTitle,
            description: head.plot,
            rating: head.ratingText,
            startYear: head.meta.year,
            seasonCount: labels.isEmpty ? nil : labels.count,
            episodeCount: episodeEntries.isEmpty ? nil : episodeEntries.count,
            ageRating: head.meta.ageRating,
            genre: head.meta.genre,
            cast: head.cast.map {
                TVSeriesInfoModel.CastEntry(name: $0.name, role: $0.character, imageURL: $0.profileURL)
            },
            director: head.director,
            writers: head.writers
        )
    }
}
#endif

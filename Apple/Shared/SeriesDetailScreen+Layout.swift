import Foundation
import SwiftUI
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVProviders
import IPTVSync

extension SeriesDetailScreen {
    /// Das Ziel der harten Grenze (B-876 PR 6): die Serie über ihre Katalogzeile.
    var lockTarget: ContentLockTarget {
        .channel(LockedChannelKey(sourceID: source.id, kind: .series, streamID: seriesStreamID))
    }

    @ViewBuilder
    func platformLoadedView(_ info: XtreamSeriesInfo) -> some View {
        #if os(tvOS)
        // B-533③ Task 2 (Handoff 8g): eigenes tvOS-Layout statt `DetailStageView` + Info-/
        // Episoden-Block — Hero-Bühne + Glass-Chips + Weiter-CTA/Merken, darunter Staffel-Chips
        // und Episodenliste. Reine Werte-/Closure-Übergabe (Muster `MovieDetailScreen.content`s
        // tvOS-Zweig, Task 1): sämtliche Lade-/Fortschritts-Logik bleibt hier im Screen.
        tvLoadedView(info)
        #else
        let frame = headFrame
        GeometryReader { proxy in
            let metrics = DetailStageMetrics.forDetail(
                style: ArtworkPresentation.style(raw: artworkPresentationRaw, context: artworkContext), proxy: proxy, dynamicTypeSize: dynamicTypeSize,
                content: frame.content, reservation: reservation(for: frame)
            )

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    seriesHead(frame, metrics: metrics).detailScrollHint(metrics)

                    VStack(alignment: .leading, spacing: Spacing.s16) {
                        // Beschreibung, Besetzung und Folgen erscheinen mit dem Kopf: Käme der Text danach, schöbe er die
                        // schon sichtbare Folgenliste nach unten (B-972).
                        if frame.isHeld {
                            DetailLoadingIndicator()
                        } else {
                            seriesInformation(frame.content, metrics: metrics)
                            storedAwareEpisodeBrowser(
                                info, bleedInset: SeriesSeasonSegmentRow.bleedInset(margin: metrics.contentLeading),
                                artworkSize: metrics.episodeArtworkSize
                            )
                        }
                    }
                    .padding(.leading, metrics.contentLeading)
                    .padding(.trailing, metrics.contentTrailing)
                    .detailFirstSection(metrics)
                    .padding(.bottom, Spacing.s32)
                }
            }
            .ignoresSafeArea(edges: .top)
            .detailStageBars(metrics)
        }
        #endif
    }

    #if !os(tvOS)
    /// Beschreibung, Besetzung und Stab unter dem Kopf. Die Beschreibung steht immer unter
    /// dem Kopf, auch zweigeteilt (Nutzerentscheid 2026-11-23). Quellenhinweis und Folgen folgen im Screen.
    func seriesInformation(_ content: DetailHeadContent, metrics: DetailStageMetrics) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s16) {
            DetailPlotText(plot: content.plot, metrics: metrics, isExpanded: isPlotExpanded, onExpand: expandPlot)
            DetailCastRail(cast: content.cast, metrics: metrics)
            CrewLine(director: content.director, writers: content.writers)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    #endif

    /// B-823: Der Hinweis „Folgenliste vom …“ steht über dem Episodenbrowser, solange die Liste
    /// aus dem lokalen Speicher kommt.
    func storedAwareEpisodeBrowser(_ info: XtreamSeriesInfo, bleedInset: CGFloat, artworkSize: CGSize) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s16) {
            if let storedListDate {
                StoredEpisodeListNotice(date: storedListDate) { loadAttempt += 1 }
            }
            episodeBrowser(info, bleedInset: bleedInset, artworkSize: artworkSize)
        }
    }

    func episodeBrowser(_ info: XtreamSeriesInfo, bleedInset: CGFloat, artworkSize: CGSize) -> some View {
        let entries = episodeEntries(for: info)
        let labels = orderedSeasonLabels(from: entries)
        let visible = presentations(entries: entries) {
            labels.count <= 1 || $0.seasonLabel == selectedSeasonLabel
        }

        // Einmal je Auswertung gelesen und an Staffelmenü und Episodenzeilen weitergereicht.
        let snapshots = downloadSupport.snapshots()
        return VStack(alignment: .leading, spacing: Spacing.s16) {
            SeriesSeasonSegmentRow(
                labels: labels,
                selection: seasonSelectionBinding,
                downloadMenu: seasonDownloadMenu(
                    for: visible, entries: entries, snapshots: snapshots
                ),
                bleedInset: bleedInset
            )
            if visible.isEmpty {
                ContentUnavailableView {
                    Label("Keine Episoden", systemImage: "list.bullet")
                } description: {
                    Text("Für diese Staffel wurden keine Episoden gefunden.")
                }
            } else {
                LazyVStack(alignment: .leading, spacing: Spacing.s8) {
                    ForEach(visible) { item in
                        episodeRow(item, entries: entries, snapshots: snapshots, artworkSize: artworkSize)
                    }
                }
            }
        }
    }

    /// Die Zeilenwerte der Folgen, auf Wunsch nur die von `including` gewählten (B-1001): Der Aufbau übersetzt je Folge
    /// Titel und Dauer; bei Serien mit über tausend Folgen baut die Seite deshalb nur, was sie zeigt.
    func presentations(
        entries: [LoadedEpisode],
        including: (SeriesEpisodeProgressResolver.Episode) -> Bool = { _ in true }
    ) -> [SeriesEpisodePresentation] {
        var providerByEpisodeID: [String: XtreamEpisode] = [:]
        for entry in entries {
            providerByEpisodeID[entry.resolverEpisode.id] = entry.providerEpisode
        }
        return progressResult.rows.compactMap { row in
            guard including(row.episode), let provider = providerByEpisodeID[row.episode.id] else { return nil }
            let snapshot = progressSnapshots[row.episode.streamID]
            return SeriesEpisodePresentation(
                episode: row.episode,
                title: episodeTitle(row.episode),
                imageURL: episodeImageURL(providerImage: provider.info?.image, episode: row.episode),
                durationText: durationText(provider.info),
                // B-628 / B-902 PR 5c: Anbietertext gegen TMDB-Folgentext nach Güte der Serienzuordnung —
                // vertrauenswürdig Deutsch → Anbieter → Englisch (`PlotSelection`), schwach der Anbieter zuerst.
                plot: episodeIndex.displayPlot(
                    forEpisode: row.episode.episodeNumber, inSeason: row.episode.seasonNumber,
                    providerText: provider.info?.plot, contentLanguage: contentLanguage, quality: episodePlotQuality
                ),
                isFinished: row.isFinished,
                progressFraction: row.progressFraction,
                remainingText: remainingText(row: row, snapshot: snapshot),
                isLatest: progressResult.cta?.action == .resume
                    && progressResult.cta?.episode.id == row.episode.id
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

    /// B-586 (Produktentscheid des Users nach dem Gerätetest): OHNE Staffel-/Folgenangabe. Die
    /// stand vorher im Knopf („S01 E08 fortsetzen · noch 50 Min"), sprengte die Kapsel und brach
    /// um — welche Folge gemeint ist, zeigt die Episodenliste direkt darunter ohnehin
    /// hervorgehoben. Welche Bausteine bleiben, entscheidet `SeriesCTALabelPlan` (getestet); hier
    /// steht nur die Übersetzung.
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
        guard case .loaded(let info) = phase else { return }
        // Der direkte Weg (Apple-TV-Hauptknopf): Die Gültigkeit jetzt steht vor der Wahl von Folge und Startart. Scheitert der
        // Abruf, gilt nur der eigene Stand.
        let fresh = freshHiddenGroups()
        guard let cta = (fresh ? progressResult : ownProgressResult).cta else { return }
        playEpisode(
            episodeID: cta.episode.id,
            in: episodeEntries(for: info),
            resumePolicy: cta.action == .resume
                ? resumePolicy
                : cta.action.playbackResumePolicy,
            fromButton: true, ownOnly: !fresh
        )
    }

    /// Startet eine Folge. `fromButton` heißt: Der Start kommt vom Hauptknopf; dann wird die **Herkunft** seines Ziels beim
    /// angenommenen Start festgehalten (B-908 P5d-4, F3/N2) und über das Fehlerticket weitergegeben.
    func playEpisode(
        episodeID: String,
        in entries: [LoadedEpisode],
        resumePolicy: PlaybackResumePolicy,
        fromButton: Bool = false,
        ownOnly: Bool = false
    ) {
        guard let episode = entries.first(where: {
            $0.resolverEpisode.id == episodeID
        })?.providerEpisode else { return }
        guard let item = PlayableItem(
            episode: episode, seriesTitle: seriesTitle, sourceID: source.id,
                parentSeriesStreamID: seriesStreamID, titleKey: titleKey
        ) else { return }
        // S4 (B-908 P4c-1): Ein Start gilt nur unter dem Besuch seiner Entstehung — unmittelbar vor dem Schreiben.
        guard isCurrentVisit else { return }
        var selection = PlaybackSelection(
            item: PlayableItem.preferredPlaybackItem(
                onlineItem: item,
                download: downloadSupport.snapshot(forStreamID: item.streamID)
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

    func orderedSeasonLabels(from entries: [LoadedEpisode]) -> [String] {
        var seen = Set<String>()
        return entries.compactMap { entry in
            seen.insert(entry.resolverEpisode.seasonLabel).inserted
                ? entry.resolverEpisode.seasonLabel
                : nil
        }
    }

    func episodePrefix(_ episode: SeriesEpisodeProgressResolver.Episode) -> String {
        guard let season = episode.seasonNumber, let number = episode.episodeNumber else {
            return episode.episodeLabel
        }
        return "S\(twoDigit(season)) E\(twoDigit(number))"
    }

    func twoDigit(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }

    /// B-781 (Produktentscheid 2026-09-03): **Der Anbietertitel wird nicht mehr angezeigt.**
    /// Er trug regelmäßig dreimal dieselbe Information und davon zweimal unbrauchbar — etwa
    /// „DE - The Pitt (2025) (US) S01 E01", während Serienname und Folgennummer ohnehin schon
    /// über der Zeile stehen. Es gilt: echter Folgentitel von TMDB (englisch, wenn der deutsche fehlt), sonst schlicht „Folge N".
    ///
    /// Ein **exakter Vergleich** über die Folgennummer, keine Heuristik: Den Rohtitel auf
    /// „hässlich" zu prüfen war ausdrücklich nicht gewollt und hätte je Anbieter anders geraten.
    /// Solange TMDB nichts liefert (kein Schlüssel, unbekannte Staffel, Abruf läuft noch), steht
    /// dort „Folge N" — knapp, aber nie falsch.
    func episodeTitle(_ episode: SeriesEpisodeProgressResolver.Episode) -> String {
        normalized(episodeIndex.title(
            forEpisode: episode.episodeNumber, inSeason: episode.seasonNumber
        ))
            ?? episode.episodeNumber.map { String(localized: "Folge \($0.formatted())") }
            ?? String(localized: "Folge")
    }

    func durationText(_ info: XtreamEpisodeInfo?) -> String? {
        if let seconds = info?.durationSeconds, seconds > 0 {
            return String(localized: "\(minutes(Double(seconds)).formatted()) Min")
        }
        return normalized(info?.duration)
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

// MARK: - tvOS (B-533③ Task 2, Handoff 8g)

#if os(tvOS)
extension SeriesDetailScreen {
    /// Baut `TVSeriesDetailLayout` aus bereits vorhandenen Werten/Closures — keine neue Lade-
    /// oder Fortschrittslogik, nur die Werte-Übersetzung fürs tvOS-Layout (Muster
    /// `MovieDetailScreen.content`s tvOS-Zweig, Task 1).
    func tvLoadedView(_ info: XtreamSeriesInfo) -> some View {
        let entries = episodeEntries(for: info)
        let labels = orderedSeasonLabels(from: entries)
        // Nur die gezeigte Staffel (B-1001); dieselbe Regel wie `TVSeriesDetailLayout.visiblePresentations`.
        let episodePresentations = presentations(entries: entries) {
            labels.count <= 1 || $0.seasonLabel == selectedSeasonLabel
        }
        // Derselbe Kopf wie auf iOS — eine Stelle für alle sichtbaren Werte.
        let frame = headFrame
        let store = artworkLoaderProvider.sharedArtworkStore
        return TVSeriesDetailLayout(
            // Derselbe bereinigte Titel wie im iOS-Kopf (`DetailHeroTitle.display`): ohne
            // Sprachpräfix wie „DE - “, Qualitäts- und Herkunftsmarken (B-841).
            title: frame.content.heroTitle,
            isTitleHeld: frame.isHeld,
            contextTitle: storedListDate.map { StoredEpisodeListNotice.message(for: $0) },
            // Szenenbild und Plakat getrennt (Plan R6, Befund 6): Ein Plakat steht scharf, nie beschnitten.
            sceneURL: frame.images.sceneURL,
            posterURL: frame.images.posterURL,
            meta: frame.tvMeta(seasonCount: labels.isEmpty ? nil : labels.count),
            ratings: frame.content.ratings,
            description: frame.content.plot,
            cast: frame.content.cast,
            director: frame.content.director,
            writers: frame.content.writers,
            callToActionLabel: tvCallToActionLabel,
            onPlayCallToAction: { playCallToAction(resumePolicy: .automatic) },
            favoriteIdentity: .channel(streamID: seriesStreamID, sourceID: source.id, kind: .series),
            onDetails: { isShowingSeriesInfo = true },
            seasonLabels: labels,
            selectedSeasonLabel: seasonSelectionBinding,
            presentations: episodePresentations,
            // Weiterschauen (B-495): Fokus auf der Folge, sonst der normale Einstieg (Top Shelf: ohne bevorzugte Folge).
            entry: TVSeriesDetailLayout.entry(
                preferredEpisodeID: tvInitialScrollEpisodeID, presentations: episodePresentations,
                seasonLabels: labels, selectedSeasonLabel: selectedSeasonLabel
            ),
            onPlayEpisode: { episodeID, resumePolicy in
                playEpisode(episodeID: episodeID, in: entries, resumePolicy: resumePolicy)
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

    /// Initiales Scroll-Ziel (B-495): nur wenn die — beim Weiterschauen-Einstieg auf
    /// den bevorzugten Eintrag umgebaute — CTA WIRKLICH auf `preferredEpisodeStreamID` zeigt. Deckt
    /// beide Nicht-Scroll-Fälle ab: frischer Aufruf (nil → kein Match, Hero bleibt) und veralteter
    /// Continue-Watching-Eintrag (Episode nicht mehr geliefert → CTA nicht umgebaut → kein Match).
    var tvInitialScrollEpisodeID: String? {
        progressResult.cta?.episode.streamID == preferredEpisodeStreamID
            ? progressResult.cta?.episode.id : nil
    }

    /// Kompaktes Hero-CTA-Label „Weiter: S<xx> E<yy>" (Handoff 8g) — dieselben Bausteine wie
    /// `callToActionLabel` (`episodePrefix`, `progressResult.cta`), nur ohne dessen
    /// „fortsetzen/starten · noch X Min"-Suffix (das bleibt dem iOS-Layout vorbehalten). Der Hero
    /// bietet auf tvOS KEINE Start-Wahl (s. `TVSeriesDetailLayout`-Typ-Doku) — „Von vorn beginnen"
    /// bleibt deshalb ohne S/E-Präfix, ganz wie im iOS-Pendant.
    var tvCallToActionLabel: String? {
        guard let cta = progressResult.cta else { return nil }
        switch cta.action {
        case .resume, .play:
            return String(localized: "Weiter: \(String(episodePrefix(cta.episode)))")
        case .restart:
            return String(localized: "Von vorn beginnen")
        }
    }

    /// Ziel-Inhalt des „Details"-Push (10a): baut das Modell bei JEDER Auswertung
    /// neu aus dem aktuellen Zustand (`phase`, `tmdbState`) — so aktualisiert sich der gepushte
    /// `TVSeriesInfoScreen`, wenn der TMDB-Stand erst nach dem Öffnen eintrifft.
    @ViewBuilder
    var seriesInfoDestination: some View {
        if case .loaded(let info) = phase {
            let entries = episodeEntries(for: info)
            let labels = orderedSeasonLabels(from: entries)
            TVSeriesInfoScreen(model: buildInfoModel(for: info, entries: entries, labels: labels))
        }
    }

    /// Baut `TVSeriesInfoModel` (10a) rein aus bereits geladenen Werten — kein zusätzlicher
    /// Provider-/TMDB-Zugriff (Muster `tvLoadedView`). `entries`/`labels` kommen vom Aufrufer
    /// (`tvLoadedView` hat sie bereits berechnet), damit sie hier nicht doppelt gezählt werden.
    func buildInfoModel(
        for info: XtreamSeriesInfo, entries: [LoadedEpisode], labels: [String]
    ) -> TVSeriesInfoModel {
        let head = headFrame.content
        return TVSeriesInfoModel(
            title: head.heroTitle,
            description: head.plot,
            rating: head.ratingText,
            startYear: head.meta.year,
            seasonCount: labels.isEmpty ? nil : labels.count,
            episodeCount: entries.isEmpty ? nil : entries.count,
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

// MARK: - B-823: Hinweis „Folgenliste aus dem Speicher“

/// B-823: Hinweis über der Folgenliste, wenn sie ohne Verbindung aus dem lokalen Speicher kommt.
/// iPhone/iPad: Hinweis mit „Erneut versuchen“ über dem Episodenbrowser; auf dem Apple TV trägt
/// dieselbe Meldung die Kontextzeile des Layouts (`message(for:)`).
///
/// VoiceOver: Symbol ist dekorativ; der Text ist ein eigenes Element, der Knopf ein zweites
/// (Standardbeschriftung „Erneut versuchen“). Der Zustand steht im Text, nicht in der Farbe.
struct StoredEpisodeListNotice: View {
    let date: Date
    let onRetry: () -> Void

    /// Der Hinweistext mit Datum in der Gerätesprache.
    static func message(for date: Date) -> String {
        String(localized: "Keine Verbindung — Folgenliste vom \(String(date.formatted(date: .long, time: .omitted)))")
    }

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s12) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s8) {
                Image(systemName: "wifi.slash")
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .accessibilityHidden(true)
                Text(Self.message(for: date))
                    .font(TextRole.description.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Erneut versuchen", action: onRetry)
                .buttonStyle(.leinwandSecondary)
        }
        .detailNoticeCard()
    }
}

extension SeriesDetailScreen {
    #if !os(tvOS)
    /// **Der Detailkopf der Xtream-Serie** (B-898 R5a): `DetailStageView` mit dem, was der Kopf jetzt zeigt
    /// (`headFrame`, B-972). Szenenbild und Plakat getrennt (`sceneURL`/`posterURL`): Ein Plakat
    /// steht sonst eingepasst, nie beschnitten. Der Abspielen-Knopf erscheint, sobald es eine Folge zum
    /// Abspielen gibt; die Knopfreihe behält ihre Höhe auch ohne Knopf.
    func seriesHead(_ frame: DetailHeadReveal.Frame, metrics: DetailStageMetrics) -> some View {
        let store = artworkLoaderProvider.sharedArtworkStore
        return DetailStageView(
            metrics: metrics,
            kind: .series,
            title: frame.content.heroTitle,
            isTitleHeld: frame.isHeld,
            meta: frame.content.meta,
            ratings: frame.content.ratings,
            sceneURL: frame.images.sceneURL,
            posterURL: frame.images.posterURL,
            onImageUnavailable: { store.markPosterUnavailable($0, kind: $1) },
            warmsCounterpart: ArtworkPresentation.choice(raw: artworkPresentationRaw, context: artworkContext) == .automatic,
            actions: {
                playButton(metrics: metrics)
            }
        )
    }

    /// „Abspielen“ — unverändert und allein in der Knopfreihe; der Fassungsknopf steht in der Werkzeugleiste.
    @ViewBuilder
    func playButton(metrics: DetailStageMetrics) -> some View {
        if let label = callToActionLabel {
            DetailPlayButton(
                title: label,
                accessibilityLabel: callToActionAccessibilityLabel,
                hint: "Spielt die vorgeschlagene Folge ab",
                isEnabled: true,
                requiresStartChoice: callToActionRequiresChoice,
                controls: metrics.controls,
                onPlay: playCallToAction,
                startChoice: startChoiceForButton
            )
        }
    }
    #endif

    /// Plakat der Serie nach Güte (TMDB oder Anbieter-Cover) — nie das Szenenbild; tote Adressen fallen aus.
    var programmheftPosterURL: String? {
        let store = artworkLoaderProvider.sharedArtworkStore
        return seriesDisplay.posterURL(isUnavailable: { store.isPosterUnavailable($0) })
    }

    /// **Das Folgenbild nach Güte** (B-902 PR 5b): TMDB-Standbild (nur aus dem Index des verbindlichen Werks) und
    /// Anbieterbild in Gütereihenfolge, das erste **verfügbare** (tote Adressen fallen aus, B-753).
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

    /// Die Folgentexte — nur für das Werk, für das sie geladen wurden (nie die eines vorigen Treffers).
    var episodeIndex: EpisodePlotIndex {
        episodePlots.index(for: tmdbState?.match.details.tmdbID)
    }

    /// Güte der Serienzuordnung für die Folgentexte (ohne Treffer gibt es keine; Regel 5.2 gilt dann nicht).
    var episodePlotQuality: TMDBMatchQuality {
        tmdbState?.match.quality ?? .trusted
    }

    /// B-604: die geordnete Folgenliste für Autoplay — dieselbe Reihenfolge und dieselben
    /// `PlayableItem`s wie ein Episoden-Tap, dieselbe Beschriftung wie die Folgenliste
    /// (`episodePrefix`). `nil` vor dem Laden — dann gibt es schlicht kein Autoplay.
    func currentAutoplayQueue() -> EpisodeAutoplayQueue? {
        guard case .loaded(let info) = phase else { return nil }
        let entries = episodeEntries(for: info).compactMap { entry -> EpisodeAutoplayQueue.Entry? in
            guard let item = PlayableItem(
                episode: entry.providerEpisode, seriesTitle: seriesTitle, sourceID: source.id,
                parentSeriesStreamID: seriesStreamID, titleKey: titleKey
            ) else { return nil }
            let episode = entry.resolverEpisode
            let title = entry.providerEpisode.title
            let label = title.flatMap { $0.isEmpty ? nil : "\(episodePrefix(episode)) · \($0)" }
                ?? episodePrefix(episode)
            return EpisodeAutoplayQueue.Entry(
                onlineItem: item,
                preferredDownload: downloadSupport.snapshot(forStreamID: item.streamID),
                seasonNumber: episode.seasonNumber,
                episodeNumber: episode.episodeNumber, displayLabel: label
            )
        }
        return EpisodeAutoplayQueue(entries: entries)
    }
}

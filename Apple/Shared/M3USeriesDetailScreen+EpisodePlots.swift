import Foundation
import SwiftUI
import IPTVMetadata
import IPTVDesignSystem
import IPTVSync

/// B-628 — die Folgen-Beschreibungen der M3U-Seriendetailseite. Eigener Dateischnitt
/// (T-007-Muster): `M3USeriesDetailScreen.swift` und `+Episodes.swift` lagen beide an ihren
/// SwiftLint-Schwellen, der Anbau hätte sie gerissen.
extension M3USeriesDetailScreen {
    /// Die Inhaltssprache der Seite. Titel und Genre gelten nur, wenn die gespeicherte Zeile in dieser Sprache
    /// geholt wurde; sie steckt deshalb im Ladeauslöser.
    var contentLanguage: MetadataContentLanguage { .current }

    /// **Der Abdruck der Anreicherung ist Schlüssel-Generation und Inhaltssprache** (B-902 PR 5c). Trifft ein
    /// frischer TMDB-Schlüssel ein oder wechselt die Sprache, beendet SwiftUI den vorigen Lauf; die einzelnen
    /// Lader prüfen bereits `Task.isCancelled`, sodass nur der aktuelle Lauf schreibt.
    var enrichmentFingerprint: String {
        DetailSessionIdentity.tmdbEnrichmentFingerprint(keyGeneration: tmdbKeyGeneration, contentLanguage: contentLanguage)
    }

    /// **Alle sichtbaren Werte in einem Zug** (`SeriesDetailDisplay`) — iOS, tvOS und die Info-Seite lesen
    /// dieselbe Auswertung. Der TMDB-Titel ist nur Anzeige; Wiedergabe, Downloads und Favoriten behalten den
    /// Verzeichnis-Titel.
    var seriesDisplay: SeriesDetailDisplay {
        SeriesDetailDisplay.m3u(
            series: series, tmdb: currentTMDB, contentLanguage: contentLanguage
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

    /// B-628: Der Auslöser hängt an **beiden** Plattform-Zweigen, nicht am
    /// iOS-Episodenbrowser — auf der Apple TV rendert `tvLoadedView` und der Browser wird nie
    /// gebaut, die Folgentexte wären dort also nie erschienen (und die Abnahmeliste versprach
    /// sie). Ausgelöst durch Serie, **TMDB-Nummer**, Staffel und Inhaltssprache, nicht durch einen Ladezustand:
    /// Wechselt der Nutzer die Staffel, läuft der Abruf für die neue; kommt der TMDB-Treffer erst später an,
    /// läuft er erneut. Ohne Merker, weil der Cache-Schreibvorgang wiederholbar ist.
    var loadedView: some View {
        platformLoadedView
            .task(id: SeriesEpisodePlotRequest(
                seriesKey: series.id,
                tmdbID: SeriesEpisodePlotRequest.tmdbID(for: tmdbState, isBinding: tmdbIsBinding),
                season: visibleSeasonNumber,
                language: contentLanguage
            )) {
                await loadEpisodePlots(season: visibleSeasonNumber)
            }
    }

    @ViewBuilder
    private var platformLoadedView: some View {
        #if os(tvOS)
        // B-533③ Task 3 (Handoff 8g, B-464-Parität): dasselbe `TVSeriesDetailLayout` wie
        // `SeriesDetailScreen` (Task 2) — Hero-Bühne + Glass-Chips + Weiter-CTA/Merken, darunter
        // Staffel-Chips und Episodenliste. Reine Werte-/Closure-Übergabe, kein Layout-Fork.
        tvLoadedView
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
                        if showsOfflineNotice {
                            DetailOfflineNotice(
                                title: String(localized: "Keine Internetverbindung."),
                                message: String(localized: """
                                    Nicht gespeicherte Bilder und Online-Informationen benötigen \
                                    Internet. Die gespeicherte Folgenliste bleibt sichtbar; fertige \
                                    Downloads findest du unter Mehr → Downloads.
                                    """),
                                onRetry: retryOnlineEnrichment
                            )
                        }

                        // Beschreibung, Besetzung und Folgen erscheinen mit dem Kopf: Käme der Text danach, schöbe er die
                        // schon sichtbare Folgenliste nach unten (B-972).
                        if frame.isHeld {
                            DetailLoadingIndicator()
                        } else {
                            seriesInformation(frame.content, metrics: metrics)

                            episodeBrowser(
                                bleedInset: SeriesSeasonSegmentRow.bleedInset(margin: metrics.contentLeading),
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

    /// **Der Hinweis wird abgeleitet, nicht gemerkt** (B-653). Er gilt, wenn
    /// gerade kein Weg ins Netz besteht **und** die Anreicherung dieser Serie noch nicht
    /// angekommen ist. Die Folgenliste selbst ist lokal und bleibt darunter sichtbar — deshalb
    /// spricht der Text nur von Bildern und Online-Informationen.
    ///
    /// Dass hier kein `@State`-Merker mehr steht, ist der eigentliche Punkt: Diese View wird über
    /// `navigationDestination` wiederverwendet (dieselbe Instanz, dasselbe `@State`, siehe der
    /// B-608-Hinweis in `load()`). Ein gemerktes Ja/Nein überlebte die Serie und zeigte der
    /// nächsten „Keine Internetverbindung", obwohl längst wieder Netz da war. `tmdbState` wird in
    /// `load()` je Serie zurückgesetzt und kann deshalb strukturell nichts übertragen — es gibt
    /// keine Stelle mehr, an der ein Zurücksetzen vergessen werden könnte.
    var showsOfflineNotice: Bool {
        downloadNetworkClass == .offline && tmdbState?.rich == nil
    }

    func retryOnlineEnrichment() {
        loadAttempt += 1
    }
}

extension M3USeriesDetailScreen {
    /// B-628: Nummer der gerade gezeigten Staffel — der Schlüssel für den Abruf. Sie kommt
    /// aus den sichtbaren Folgen selbst, nicht aus der Beschriftung: Bei M3U stammt sie aus dem
    /// `SxxExx`-Marker (B-425) und fehlt dort, wo keiner erkennbar ist. Genau dann bleibt sie
    /// `nil` und es wird nichts abgerufen.
    var visibleSeasonNumber: Int? {
        let labels = orderedSeasonLabels
        return presentations
            .first { labels.count <= 1 || $0.episode.seasonLabel == selectedSeasonLabel }?
            .episode.seasonNumber
    }

    /// B-628: Beschreibungen der gewählten Staffel laden — **cache-first, ein Abruf je Staffel**.
    ///
    /// Kein „lädt gerade"-Merker: Der Auslöser ist die Kombination aus Serie, TMDB-Nummer, Staffel und
    /// Sprache (`.task(id:)`), und der Schreibvorgang im Cache ist wiederholbar. Zwei Läufe für
    /// dieselbe Staffel wären also harmlos statt verboten — es gibt nichts zu koordinieren.
    ///
    /// Fehlt die TMDB-Nummer (kein Treffer zur Serie) oder fehlt die Staffelnummer (Folgen ohne
    /// erkennbaren `SxxExx`-Marker), passiert nichts: keine Anfrage, keine Texte.
    /// **Jede** Zuweisung prüft vorher auf Abbruch: Beim Staffelwechsel
    /// cancelt SwiftUI den alten Lauf, dessen Netzanfrage wirft daraufhin — und der Fehlerzweig
    /// des ALTEN Laufs hätte die inzwischen geladenen Texte der NEUEN Staffel gelöscht. Der
    /// Zustand gehört dem jüngsten Lauf; ein abgebrochener fasst ihn nicht mehr an. Der Stand trägt die
    /// **Werknummer**, für die er geladen wurde (`SeriesEpisodePlots`).
    func loadEpisodePlots(season: Int?) async {
        versionSwitch?.probe?.begin(.plotsRun)
        defer { versionSwitch?.probe?.ack(.plotsRun) }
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

    /// Leeren — aber nur, wenn dieser Lauf noch der aktuelle ist. Ein abgebrochener Lauf darf
    /// den Stand seines Nachfolgers nicht mitreißen.
    private func clearPlots() {
        guard !Task.isCancelled else { return }
        episodePlots = .empty
    }
}

extension M3USeriesDetailScreen {
    /// Plakat der Serie: TMDB, sonst Serien-/Episodenbild der Playlist — nie das Szenenbild.
    var programmheftPosterURL: String? {
        let store = artworkLoaderProvider.sharedArtworkStore
        return seriesDisplay.posterURL(isUnavailable: { store.isPosterUnavailable($0) })
    }

    #if !os(tvOS)
    /// **Der Detailkopf der M3U-Serie** (B-898 R5a): derselbe Kopf wie bei der Xtream-Serie. M3U kennt keine
    /// Anbieterangaben, sie kommen von TMDB.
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
        )
    }
    #endif
}

extension M3USeriesDetailScreen {
    /// Ladezustand: iPhone und iPad zeigen den neutralen Kopf, der Apple TV den Boden mit Titel und Ladeanzeige
    /// (B-898 R6b, mit Fokusziel).
    @ViewBuilder
    var loadingView: some View {
        #if os(iOS)
        loadingSeriesView
        #else
        TVSeriesLoadingView(
            title: headFrame.content.heroTitle, isTitleHeld: headFrame.isHeld,
            arrangement: TVDetailStageMetrics.arrangement(presentationRaw: artworkPresentationRaw)
        )
        #endif
    }

    #if os(iOS)
    /// Ladezustand (B-898 R5b): der neutrale Kopf mit Titel und reservierten Zeilen statt des Vollbild-Spinners —
    /// ohne Bild, damit nichts ersetzt wird —, die Ladeanzeige im Folgenbereich. Der Ladeablauf ist unverändert.
    var loadingSeriesView: some View {
        let frame = headFrame
        return DetailNeutralPage(
            title: frame.content.heroTitle, artwork: nil,
            presentationRaw: artworkPresentationRaw, reservation: reservation(for: frame), isTitleHeld: frame.isHeld
        ) {
            DetailLoadingIndicator()
        }
    }
    #endif
}

extension M3USeriesDetailScreen {
    /// Treffer und reiche Angaben des Laufs (aus `M3USeriesDetailScreen.swift` hierher gezogen: Längengrenze).
    /// - Parameters:
    ///   - entry: der Katalogeintrag dieses Ladelaufs.
    ///   - generation: der Katalogstand beim **Start** des Ladelaufs.
    func enrich(entry: CatalogEntryKey, generation: Int) async {
        versionSwitch?.probe?.begin(.tmdbRun)
        defer { versionSwitch?.probe?.ack(.tmdbRun) }
        guard let outcome = try? await enrichmentFlow.run(held: nil) else { return }
        guard !Task.isCancelled else { return }
        // Ein bestätigter Fehltreffer leert den Stand (eine verworfene Nummer erscheint nie wieder).
        tmdbState = SeriesTMDBState.resolved(match: outcome.match, rich: outcome.rich)
        rebindRatings()
        tmdbIsBinding = true
        // B-975: Die Bühne übernimmt den Titel, den diese Seite jetzt zeigt.
        artworkLoaderProvider.sharedArtworkStore
            .noteDetailTitle(seriesDisplay.heroTitle, showing: tmdbState, for: entry, generation: generation)
    }
}

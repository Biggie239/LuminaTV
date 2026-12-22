import SwiftUI
import IPTVModels
import IPTVSync

/// **„Abspielen“ auf einer Serien-Folie** (B-979 PR 3): Die Startseite übersetzt den Tipp in einen Auftrag an den
/// `StageSeriesPlayCoordinator` und setzt dessen Ergebnis — die Folge oder das Seriendetail — an **einer** Schreibstelle um.
extension StageSeriesPlayCoordinator.Request {
    /// Der Auftrag einer Folie; `source` ist die aufgelöste Quelle der Folie (`nil` für die reine Beschriftung).
    init(content: HomeContent.HeroContent, sourceID: UUID, source: SourceSnapshot?) {
        switch content {
        case .movie(let channel), .xtreamSeries(let channel):
            self.init(series: .xtream(CachedChannelSnapshot(copying: channel)), sourceID: sourceID, source: source)
        case .m3uSeries(let series):
            self.init(series: .directory(series), sourceID: sourceID, source: source)
        }
    }
}

#if DEBUG
/// Prüfnaht (nur Debug): ersetzt die Lesewege der Serien-Auflösung je Szene. Ohne Eintrag gelten die der App.
@MainActor enum StageSeriesPlayProbe {
    static var dependencies: [UUID: StageSeriesPlayCoordinator.Dependencies] = [:]
    /// Fängt den **direkten** Start einer Folge ab (statt den Player zu zeigen): Folgen-Kennung und Startart.
    static var started: [UUID: @MainActor (String, PlaybackResumePolicy) -> Void] = [:]
}
#endif

extension HomeContent {
    /// Die Lesewege der Serien-Auflösung.
    var stageSeriesDependencies: StageSeriesPlayCoordinator.Dependencies {
        #if DEBUG
        if let probe = StageSeriesPlayProbe.dependencies[sceneID] { return probe }
        #endif
        return .live(container: modelContext.container)
    }

    /// Der Tipp auf „Abspielen“ bei einer Serie. `hold` hält die Rotation der Bühne, solange der Auftrag lebt (Auflösung und
    /// offene Startwahl) — die Folie bleibt also stehen, bis die Folge startet oder das Detail aufgeht.
    func playStageSeries(_ slide: HeroSlide, hold: @escaping (UUID, Bool) -> Void) {
        // Ohne auflösbare Quelle gibt es weder Folge noch Detail (wie `HeroNavigation.open`).
        guard let sourceID = slide.content.sourceID, let source = sourcesByID[sourceID] else { return }
        let snapshot = SourceSnapshot(copying: source)
        let request = StageSeriesPlayCoordinator.Request(content: slide.content, sourceID: sourceID, source: snapshot)
        let capture = StageSeriesPlayCapture(slideID: slide.id, sourceID: sourceID, lockEpoch: currentLockEpoch)
        stageSeriesPlayer.start(
            request, capture: capture, dependencies: stageSeriesDependencies,
            callbacks: StageSeriesPlayCoordinator.Callbacks(
                permits: { stageSeriesPlayPermitted($0, ownsPending: false) },
                hold: hold,
                discardChoice: {
                    // Beides gehört zur Instanz des Auftrags: Ziel verwerfen **und** den Dialog schließen.
                    pendingEpisodeStartChoice = nil
                    isShowingEpisodeStartChoice = false
                },
                adopt: { outcome in
                    switch outcome {
                    case .play(let target): presentStageEpisode(target, source: snapshot)
                    case .openDetail: open(slide.content.detailsRoute)
                    }
                }
            )
        )
    }

    /// **Die Schreibstellen:** Die Lage von jetzt, nicht die beim Tipp — Folie noch auf der Bühne (sie entfällt auch bei
    /// einer neuen Sperr-Epoche, denn dann zeigt `shownRailData` die neutrale Fläche), dieselbe Quelle, dieselbe Sperr-Epoche,
    /// kein Player offen und keine fremde Startwahl. `ownsPending`: bei der Antwort der Startwahl ist das offene Ziel das eigene.
    func stageSeriesPlayPermitted(_ capture: StageSeriesPlayCapture, ownsPending: Bool) -> Bool {
        capture.permits(
            slideIsActive: shownRailData.heroSlides.contains { $0.id == capture.slideID },
            activeSourceID: activeSourceID, lockEpoch: currentLockEpoch,
            isPlayerClosed: !isOtherTargetOpen
                && (ownsPending || (pendingEpisodeStartChoice == nil && !isShowingEpisodeStartChoice))
        )
    }

    /// **Zweite Schreibstelle:** die Antwort der Startwahl. Gehört das offene Ziel einer Serien-Folie der Bühne, gilt der Start
    /// nur, wenn derselbe Auftrag noch aktuell ist und sein Kontext (`stageSeriesPlayPermitted`) noch gilt.
    /// - Returns: `nil`, wenn das Ziel nicht von der Bühne stammt (Weiterschauen: wie bisher); sonst, ob gestartet werden darf.
    func settleStageChoice() -> Bool? {
        stageSeriesPlayer.settleChoice(targetID: pendingEpisodeStartChoice?.id) {
            stageSeriesPlayPermitted($0, ownsPending: true)
        }
    }

    /// Startet die Folge — bei einem offenen Fortschritt erst nach der Startwahl („Fortsetzen“/„Neu beginnen“), wie beim Film
    /// und beim Weiterschauen (`pendingEpisodeStartChoice`).
    func presentStageEpisode(_ target: StageSeriesPlayCoordinator.Target, source: SourceSnapshot) {
        let resume = EpisodeResumeTarget(item: target.item, source: source, resumePolicy: target.resumePolicy)
        if PlaybackStartDecision.requiresChoice(for: target.progress) {
            pendingEpisodeStartChoice = resume
            isShowingEpisodeStartChoice = true
        } else {
            #if DEBUG
            if let started = StageSeriesPlayProbe.started[sceneID] {
                started(resume.item.streamID, resume.resumePolicy)
                return
            }
            #endif
            episodeResumeTarget = resume
        }
    }

    /// **Die eine Fremdzielprüfung** (synchron): Ist irgendein Ziel der Startseite gesetzt — Player (Kanal oder Folge), Film-,
    /// Serien- oder Verzeichnis-Detail, Übersicht, Gruppen-Raster, Trend-Auswahl —, gilt ein Auftrag der Bühne nicht mehr. Sie steht
    /// an beiden Schreibstellen (Übernahme und Dialogantwort) und im Beobachter; die Startwahl-Zustände prüft der Aufrufer selbst.
    var isOtherTargetOpen: Bool {
        selectedChannel != nil || seriesTarget != nil || movieTarget != nil || m3uSeriesTarget != nil
            || episodeResumeTarget != nil || overviewTarget != nil || discoverGroupTarget != nil || trendingChoice != nil
            || isShowingCustomize
    }

    /// Der Zustand des Blatts „Startseite anpassen“. Das **Öffnen beendet synchron** einen laufenden Serien-Auftrag der Bühne
    /// (Rotation frei); danach sieht `isOtherTargetOpen` das Blatt an beiden Schreibstellen.
    var customizeSheetBinding: Binding<Bool> {
        Binding(
            get: { isShowingCustomize },
            set: { shown in
                if shown { stageSeriesPlayer.cancel() }
                isShowingCustomize = shown
            }
        )
    }

    /// **Die Startwahl wurde geschlossen** (Antwort, „Abbrechen“, Wegwischen) — gleich, wer sie geöffnet hat: Das Ziel der
    /// geschlossenen Instanz wird verbraucht (sonst blockierte ein Rest jeden späteren Start), und gehört sie der Bühne, endet
    /// ihr Auftrag mit. Nach einer Antwort ist das Ziel schon verbraucht (`startPendingEpisode`); dann tut dies nichts.
    func startChoiceClosed() {
        stageSeriesPlayer.choiceClosed()
        pendingEpisodeStartChoice = nil
    }
}

/// **Kontextwechsel** eines Serien-Auftrags der Bühne (B-979 PR 3): Sperr-Epoche, ein fremdes Ziel, Verlassen der Startseite
/// und das Schließen der Startwahl beenden den Auftrag sofort — und mit ihm seine Rotationssperre.
struct StageSeriesContextWatch: ViewModifier {
    let player: StageSeriesPlayCoordinator
    let lockEpoch: ContentLockEpoch
    let isOtherTargetOpen: Bool
    let isShowingChoice: Bool
    let onChoiceClosed: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: lockEpoch) { _, _ in player.cancel() }
            .onChange(of: isOtherTargetOpen) { _, open in if open { player.cancel() } }
            .onChange(of: isShowingChoice) { _, shown in if !shown { onChoiceClosed() } }
            .onDisappear { player.cancel() }
    }
}

extension HomeContent {
    var stageSeriesContextWatch: StageSeriesContextWatch {
        StageSeriesContextWatch(
            player: stageSeriesPlayer, lockEpoch: currentLockEpoch, isOtherTargetOpen: isOtherTargetOpen,
            isShowingChoice: isShowingEpisodeStartChoice, onChoiceClosed: { startChoiceClosed() }
        )
    }
}

import SwiftUI
import IPTVModels
import IPTVSync

// B-908 P6-3c (Plan §30.o, F-2): Prüfnaht der Startseite für die Titel-Listen, nur Debug-Builds. Eigene Datei, damit
// `HomeRebuildProbe` (`HomeScreen+SourceSwitch.swift`) ohne Diff bleibt. Sie liefert den gehosteten Tests, was die Seite
// veröffentlicht und tut: die Quittung je Reihenbau (veröffentlicht oder verworfen) mit den Karten der Favoriten-Reihe,
// die Karten der Übersicht je Auswertung, die Ankeraufrufe der Faltung, die Karten-Aktion und die gesetzten Ziele. Sie
// trägt weder Protokollzeilen noch Signposts, und ohne Eintrag ändert sie nichts.

#if DEBUG
/// **Prüfnaht der Startseite** (nur Debug), je Szene (`sceneID`) wie `HomeRebuildProbe`: Parallel gehostete Startseiten
/// anderer Tests zählen nicht mit; ohne eingetragene Szene sind alle Aufrufe leer.
@MainActor enum HomeTitleListProbe {
    /// Die gesetzten Ziele der Startseite (Stream-Kennung bzw. Serien-Schlüssel).
    struct Targets: Equatable {
        var movie: String?
        var series: String?
        var directory: String?
        var channel: String?
        /// Die Folge, die der Tipp auf eine Karte vorbereitet hat (Startauswahl oder Start; B-908 P6-4b).
        var episode: String?
    }

    /// Die Quittung eines Reihenbaus: ob er veröffentlicht oder verworfen wurde, ob er in Betriebsart lief und welche Karten
    /// die Favoriten-Reihe trägt (Kennungen, nur bei „veröffentlicht“). Dazu die Hände, mit denen ein Test die Seite bedient.
    struct Rebuild {
        let published: Bool
        let isGrouping: Bool
        let favoriteCards: [String]
        /// Der Sperrzähler der Erfassung, unter der dieser Aufbau seine Übersicht gefaltet hat (nur bei „veröffentlicht“ und
        /// in Betriebsart): Ein Test erkennt daran, ob der Aufbau **nach** einer Änderung des Zählers entstand.
        let stampRevision: Int?
        /// Die Karten der Weiterschauen-Reihe (Kennungen, nur bei „veröffentlicht“; B-908 P6-4a).
        let continueCards: [String]
        /// Die Karten-Aktion aus der Test-Task (`select(_ card:)`) auf die Karte der Reihe mit dieser Kennung.
        let tap: @MainActor (String) -> Void
        let targets: @MainActor () -> Targets
        /// Öffnet die Favoriten-Übersicht (nur sinnvoll in einem `NavigationStack`).
        let openOverview: @MainActor () -> Void
        /// Öffnet die Weiterschauen-Übersicht (nur sinnvoll in einem `NavigationStack`).
        let openContinueOverview: @MainActor () -> Void
        /// „Aus Weiterschauen entfernen“ aus der Test-Task auf die Karte der Reihe mit dieser Kennung.
        let hide: @MainActor (String) -> Void
        /// Der Tipp auf die Folge mit dieser Stream-Kennung (`openSeriesDetailFromContinueWatching`) aus der Test-Task, auch für
        /// eine Folge, deren Karte der Reihenbau gefaltet hat (B-908 P6-4b).
        let tipEpisode: @MainActor (String) -> Void
        /// „Aus Weiterschauen entfernen“ für die Serie hinter der Folge mit dieser Stream-Kennung (`hideSeriesFromContinueWatching`).
        let hideEpisode: @MainActor (String) -> Void
        /// Der Auftrag der Top-Shelf-Bühne von jetzt (`topShelfOrder()`, synchron), aus der Test-Task (B-908 P6-5-2a).
        let topShelfOrder: @MainActor () -> TopShelfStageMapping.Order
        /// Die Karten der Favoriten-Reihe, **wie die Ansicht sie jetzt zeigt** (`shownRailData`, B-908 P6-7c-2b).
        let shownFavoriteCards: @MainActor () -> [String]
        /// Die Erfassung der Favoriten von jetzt (`currentFavoriteOverviewStamp`), der Schlüssel des Auslösers (`homeDataChangeID`) und ob ein
        /// Aufbau, der unter `key` begann, jetzt noch schreiben darf (`isRailBuildCurrent(_:key:)` mit der Epoche dieser Reihen).
        let currentStamp: @MainActor () -> FavoriteOverviewStamp?
        let changeIDKey: @MainActor () -> FavoriteOverviewStamp?
        let isCurrent: @MainActor (FavoriteOverviewStamp?) -> Bool
        /// Die Hände für „Abspielen“ auf Serien-Folien (B-979 PR 3).
        let stage: StageHands
    }

    /// Die Hände der Bühne: „Abspielen“ auf der Folie, deren Kennung auf `short` endet (`false`, wenn sie nicht auf der Bühne steht;
    /// `hold` meldet die Sperre der Rotation), Startwahl schließen bzw. beantworten, Kontextwechsel (andere Folie, Startseite
    /// verlassen) und der Grund, warum der jüngste Auftrag endete.
    struct StageHands {
        let play: @MainActor (String, @escaping (UUID, Bool) -> Void) -> Bool
        let closeChoice: @MainActor () -> Void
        let answerChoice: @MainActor (PlaybackResumePolicy) -> Void
        let showSlide: @MainActor (String) -> Void
        let leaveHome: @MainActor () -> Void
        let lastEnd: @MainActor () -> StageSeriesPlayCoordinator.EndReason?
        /// Öffnet die Startwahl so, wie „Weiterschauen“ es tut (`presentEpisodeStart`, Folge mit dieser Kennung, offener Stand).
        let openContinueChoice: @MainActor (String) -> Void
        /// Setzt ein fremdes Detail-Ziel (Serie `other`), ohne den Beobachter abzuwarten.
        let setForeignDetail: @MainActor () -> Void
        /// Das Urteil der ersten Schreibstelle für die Folie `short`, synchron, mit der Lage von jetzt.
        let permitsNow: @MainActor (String) -> Bool
        /// Öffnet „Startseite anpassen“ über denselben Weg wie der Knopf.
        let openCustomize: @MainActor () -> Void
        /// Ob die Startwahl der Startseite sichtbar offen ist.
        let isChoiceShown: @MainActor () -> Bool
    }

    /// Ein Ankeraufruf der Faltung (an ihrer Stelle gezählt: Das TaskLocal `TitleListAnchors.Probe` erreicht die `.task`
    /// einer gehosteten Ansicht nicht).
    enum AnchorCall: Equatable { case channels, directories }

    struct Hooks {
        var rebuilt: ((Rebuild) -> Void)?
        /// Die Übersicht der Favoriten wurde ausgewertet (jede `body`-Auswertung): Kennungen ihrer Karten.
        var overview: (([String]) -> Void)?
        /// Die Übersicht von Weiterschauen wurde ausgewertet (jede `body`-Auswertung): Kennungen ihrer Karten.
        var continueOverview: (([String]) -> Void)?
        var anchorCall: ((AnchorCall) -> Void)?
        /// Ein Blocklauf der Weiterschauen-Reihe hat begonnen (F-16: Zählwert „Blocklauf je Auswertung der Übersicht“).
        var continueBlockRun: (() -> Void)?
        /// Eine Karte wurde ausgewählt: Kennung und die danach gesetzten Ziele.
        var selected: ((String, Targets) -> Void)?
        /// B-908 P6-7c-2b: Ersetzt die Lesung des Schreib-Tors (Grundsatz 5): Die Umgebung des Tests öffnet das echte Tor nicht.
        var writeGate: (() -> TitleGroupingReleaseGate.Snapshot)?
        /// B-908 P6-7c-2b: Ersetzt die Gruppenlesung der entfernten Fassungen (`nil` = die echte Lesung); jeder Aufruf geht hier vorbei.
        var groupRead: ((TitleFavoriteGroupRequest) async throws -> TitleFavoriteGroupReading?)?
        /// B-908 P6-7c-2b: Läuft **vor** der Prüfung an einer Wirkstelle des Aufbaus (`"publish"`, `"posters"`): Ein Test ändert dort den Auftrag.
        var atSite: ((String) async -> Void)?
        /// B-908 P6-7c-2b: Läuft nach dem Warten auf das Hintergrund-Repository, vor der ersten Gruppenabfrage.
        var afterBackground: (() async -> Void)?
        /// Eine Wirkstelle hat ihre Prüfung bestanden und schreibt (`"posters"`).
        var wrote: ((String) -> Void)?
    }

    static var hooks: [UUID: Hooks] = [:]
}

extension HomeContent {
    private var probeHooks: HomeTitleListProbe.Hooks? { HomeTitleListProbe.hooks[sceneID] }

    var probeTargets: HomeTitleListProbe.Targets {
        HomeTitleListProbe.Targets(
            movie: movieTarget?.channel.streamID, series: seriesTarget?.channel.streamID,
            directory: m3uSeriesTarget?.series.seriesKey, channel: selectedChannel?.streamID,
            episode: (pendingEpisodeStartChoice ?? episodeResumeTarget)?.item.streamID
        )
    }

    /// Quittung eines Reihenbaus, am Ende der Veröffentlichung (`published`) bzw. an jedem Rückweg, der sie verwirft.
    func notifyProbeRebuilt(published: Bool, titleMode: TitleListMode?) {
        guard let rebuilt = probeHooks?.rebuilt else { return }
        let cards = published ? (railData.homeRails.first { $0.id == HomeRail.favoritesRailID }?.cards.map(\.id) ?? []) : []
        let continueCards = published ? (railData.homeRails.first { $0.id == HomeRail.continueRailID }?.cards.map(\.id) ?? []) : []
        rebuilt(HomeTitleListProbe.Rebuild(
            published: published, isGrouping: titleMode != nil, favoriteCards: cards,
            stampRevision: published ? railData.favoriteOverview?.stamp.capture.lockRevision : nil,
            continueCards: continueCards,
            tap: { id in
                guard let card = shownRailData.allRails.lazy.flatMap(\.cards).first(where: { $0.id == id }) else { return }
                select(card)
            },
            targets: { probeTargets },
            openOverview: { overviewTarget = .favorites },
            openContinueOverview: { overviewTarget = .continueWatching },
            hide: { id in
                guard let card = shownRailData.allRails.lazy.flatMap(\.cards).first(where: { $0.id == id }) else { return }
                hideFromContinueWatching(card)
            },
            tipEpisode: { id in
                guard let row = watchProgressRows.first(where: { $0.streamID == id }) else { return }
                openSeriesDetailFromContinueWatching(row)
                notifyProbeSelected(id)
            },
            hideEpisode: { id in
                guard let row = watchProgressRows.first(where: { $0.streamID == id }) else { return }
                hideSeriesFromContinueWatching(row)
            },
            topShelfOrder: { topShelfOrder() },
            shownFavoriteCards: { shownRailData.homeRails.first { $0.id == HomeRail.favoritesRailID }?.cards.map(\.id) ?? [] },
            currentStamp: { currentFavoriteOverviewStamp },
            changeIDKey: { homeDataChangeID.favoritesKey },
            isCurrent: { isRailBuildCurrent(RailBuildRun(epoch: railData.epoch ?? currentLockEpoch, key: $0)) },
            stage: stageHands
        ))
    }

    /// Siehe `HomeTitleListProbe.StageHands`.
    var stageHands: HomeTitleListProbe.StageHands {
        HomeTitleListProbe.StageHands(
            play: { short, hold in
                guard let slide = stageSlide(short) else { return false }
                playHeroSlide(slide, resumePolicy: .automatic, hold: hold)
                return true
            },
            closeChoice: { isShowingEpisodeStartChoice = false },
            answerChoice: { policy in
                isShowingEpisodeStartChoice = false
                startPendingEpisode(resumePolicy: policy)
            },
            showSlide: { short in if let slide = stageSlide(short) { stageSeriesPlayer.slideShown(slide.id) } },
            leaveHome: { stageSeriesPlayer.cancel() },
            lastEnd: { stageSeriesPlayer.lastEnd },
            openContinueChoice: { id in
                guard let source = sources.first else { return }
                let item = PlayableItem(streamID: id, title: id, kind: .series, sourceID: source.id)
                presentEpisodeStart(
                    EpisodeResumeTarget(item: item, source: SourceSnapshot(copying: source), resumePolicy: .automatic),
                    progress: WatchProgress(streamID: id, sourceID: source.id, kind: .series, positionSeconds: 300, durationSeconds: 1_200)
                )
            },
            setForeignDetail: {
                seriesTarget = ChannelDetailTarget(
                    channel: CachedChannelSnapshot(copying: CachedChannel(streamID: "other", name: "Fremd", kind: .series)), source: nil
                )
            },
            permitsNow: { short in
                guard let slide = stageSlide(short), let sourceID = slide.content.sourceID else { return false }
                return stageSeriesPlayPermitted(
                    StageSeriesPlayCapture(slideID: slide.id, sourceID: sourceID, lockEpoch: currentLockEpoch), ownsPending: false
                )
            },
            openCustomize: { customizeSheetBinding.wrappedValue = true },
            isChoiceShown: { isShowingEpisodeStartChoice }
        )
    }

    private func stageSlide(_ short: String) -> HeroSlide? {
        shownRailData.heroSlides.first { $0.id.hasSuffix("|\(short)") || $0.id.hasSuffix("\u{1F}\(short)") }
    }

    func notifyProbeOverview(_ cards: [HomeCard]) { probeHooks?.overview?(cards.map(\.id)) }
    func notifyProbeContinueOverview(_ cards: [HomeCard]) { probeHooks?.continueOverview?(cards.map(\.id)) }
    /// Meldet einen Ankeraufruf der Faltung (die einzige Stelle, die `anchorCall` bedient).
    func notifyProbeAnchorCall(isChannels: Bool) { probeHooks?.anchorCall?(isChannels ? .channels : .directories) }
    func notifyProbeSelected(_ cardID: String) { probeHooks?.selected?(cardID, probeTargets) }
    func notifyProbeContinueBlockRun() { probeHooks?.continueBlockRun?() }
    /// Das Schreib-Tor, wie die Startseite es liest: in Debug-Builds über die Prüfnaht ersetzbar. Der Wecker (beobachtbare Generation des
    /// Debug-Öffners) steht im `body` über `homeDataChangeID`; im Release-Build ist das Tor konstant, es gibt nichts zu wecken.
    var homeWriteGate: TitleGroupingReleaseGate.Snapshot {
        _ = TitleGroupingReleaseGate.debugWriteWake.generation
        return probeHooks?.writeGate?() ?? TitleGroupingReleaseGate.snapshot
    }
    func probeSite(_ name: String) async { await probeHooks?.atSite?(name) }
    func probeAfterBackground() async { await probeHooks?.afterBackground?() }
    func probeWrote(_ name: String) { probeHooks?.wrote?(name) }
    var probeGroupReadHook: ((TitleFavoriteGroupRequest) async throws -> TitleFavoriteGroupReading?)? { probeHooks?.groupRead }
}
#else
extension HomeContent {
    func notifyProbeRebuilt(published: Bool, titleMode: TitleListMode?) {}
    func notifyProbeOverview(_ cards: [HomeCard]) {}
    func notifyProbeContinueOverview(_ cards: [HomeCard]) {}
    func notifyProbeSelected(_ cardID: String) {}
    func notifyProbeAnchorCall(isChannels: Bool) {}
    func notifyProbeContinueBlockRun() {}
    var homeWriteGate: TitleGroupingReleaseGate.Snapshot { TitleGroupingReleaseGate.snapshot }
    func probeSite(_ name: String) async {}
    func probeAfterBackground() async {}
    func probeWrote(_ name: String) {}
}
#endif

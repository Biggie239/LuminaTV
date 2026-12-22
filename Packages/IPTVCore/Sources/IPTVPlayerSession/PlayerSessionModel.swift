import Foundation
import SwiftData
import Observation
import OSLog
import IPTVModels
import IPTVPlayback
import IPTVSync
import IPTVDownloads
/// Diagnostik für die Lebensdauer eines Player-Ladeversuchs, ohne Adressen oder Zugangsdaten.
/// B-555-Diagnosespur des Live-Starts — dieselbe Kategorie wie auf der App-Seite, siehe `Log`.
let watchdogLogger = Log.startupWatchdog
/// Besitzt den langlebigen Wiedergabezustand einer Player-Präsentation.
@MainActor
@Observable
public final class PlayerSessionModel {
    public let item: PlayableItem
    public let source: SourceSnapshot?
    public let autoplayQueue: EpisodeAutoplayQueue?
    public let context: PlayerOverlayContext?
    public internal(set) var phase: Phase = .resolving
    public internal(set) var engine: (any PlaybackEngine)?
    public internal(set) var playbackState: PlaybackState = .idle
    public internal(set) var resolveAttempt = 0
    private(set) var pendingResolvedZapMediaItem: MediaItem?
    public private(set) var currentItem: PlayableItem
    public private(set) var overlayContext: PlayerOverlayContext?
    public private(set) var videoGravity: VideoGravity = .fit
    /// B-891 „von vorn" (`PlayerSessionModel+Archive.swift`): `nil` = Live; Angebot nur fürs Live-Bild.
    public internal(set) var archivePlayback: ArchivePlayback?
    public internal(set) var archiveOffer: ArchiveOffer?
    public internal(set) var archiveAnnouncement: ArchiveAnnouncement? // B-891 PR 4: VoiceOver (`+ArchiveControls`)
    @ObservationIgnored var archiveRuntime = ArchiveRuntime()
    /// B-891 PR 3b: Wiedergabeabsicht und Abdeckung (`PlayerSessionModel+ArchiveSeamless.swift`).
    @ObservationIgnored var intentState = PlaybackIntentState()
    var progressTask: Task<Void, Never>?
    /// Nur für Tests (G1): läuft nach dem Lesen der Fortsetzposition und macht eine langsame Antwort steuerbar.
    @ObservationIgnored var resumeLookupObserver: (@MainActor () async -> Void)?
    /// Nur für Tests: läuft vor der Übergabe der Reaktivierung an den Repository-Aktor.
    @ObservationIgnored var reactivationEntryObserver: (@MainActor () async -> Void)?
    /// Wie viele Reaktivierungen an den Repository-Aktor übergeben wurden (Tests).
    @ObservationIgnored var handedOverReactivations = 0
    /// Die aktuelle Film-Runde dieser Sitzung (B-908 P5a): alle Fortschritts-Schreiber des Films lesen sie.
    @ObservationIgnored let filmRounds = FilmRoundHolder()
    private(set) var liveStreamStartupTask: Task<Void, Never>?
    private(set) var liveStreamStartupToken = UUID()
    private(set) var timedOutLiveStreamAttempt: Int?
    private(set) var playbackAttemptID = 0
    private(set) var currentMediaURL: URL?
    /// Anfrage-Header des laufenden Senders (B-893). Nur Laufzeit, nie gespeichert. Gehört zu
    /// `currentMediaURL` und wird nur zusammen mit ihr über `setCurrentMedia` gesetzt.
    private(set) var currentRequestHints: StreamRequestHints?
    private(set) var refusalProbeAttemptID: Int?
    private(set) var didPlaySinceLastLoad = false
    var refusalProbeTask: Task<Void, Never>?
    var didBeginPlayback = false
    /// Die Speicherfreigabe für Fortschrittsmesswerte (`PlayerSessionModel+FirstPlayback`).
    @ObservationIgnored var progressRelease: ProgressRelease?
    /// **Der gemeldete Wiedergabebeginn** (B-908 P4e-1, Plan §28.17 A2): steigt je Erststart genau einmal, und zwar dort,
    /// wo die Speicherfreigabe erteilt wird (`grantProgressRelease`) — nach der Entscheidung über den Fortsetzsprung, im
    /// selben synchronen Zug wie Sprung und Takt. Nur steigend, nur lesbar, beobachtbar; es ist kein Bildnachweis.
    /// Ein verworfener oder gescheiterter Start, eine abgedeckte oder geschlossene Sitzung und die Rückkehr aus
    /// Bild-in-Bild (die Freigabe kommt dort mit der übernommenen Engine) erteilen sie nie und zählen nicht. Ein Retry
    /// oder Folgenwechsel baut einen neuen Versuch mit neuem Erststart und zählt deshalb erneut; wer „einmal je
    /// Präsentation“ braucht, verbraucht den ersten Zählerstand selbst. Es wird nichts protokolliert.
    public private(set) var playbackBeganGeneration = 0
    func notePlaybackBegan() { playbackBeganGeneration += 1 }
    public internal(set) var autoplayPrompt: EpisodeAutoplayQueue.Entry?
    /// B-907: Was der Player gerade anbietet („Überspringen“, „Nächste Folge“); `PlayerSessionModel+Segments`.
    public internal(set) var presentedSkipOffer: PresentedSkipOffer?
    /// B-908 P5e: Film-Fortsetzangebot („Bei 40:00 fortsetzen“); `PlayerSessionModel+TitleResumeOffer`.
    public internal(set) var presentedTitleResumeOffer: TitleResumeOffer?
    @ObservationIgnored var titleResumeOfferRuntime = TitleResumeOfferRuntime()
    /// B-898 R9-7: Die geprüften Abschnitte der laufenden Folge als Anteile (Lesezugang für die Spulleiste). Nur für die
    /// lebende, freigegebene, nicht abgedeckte Folge mit bekannter Dauer; sonst leer. Geschrieben nur von
    /// `PlayerSessionModel+Segments` und nur bei Wertänderung.
    public internal(set) var episodeSegmentMarks = EpisodeSegmentMarks.none
    @ObservationIgnored var segmentRuntime = EpisodeSegmentRuntime()
    /// Widerrufbare Startfreigabe-Quelle für ungebundene Starts (Film, Live; B-931). Serien tragen ihre Quelle in
    /// `EpisodeAttempt.startPermitSource`. Angelegt in `makeAttemptStartContext()`, nach der Übernahme abgegeben (`releaseUnboundStart`), vorher widerrufen in
    /// `revokeUnboundStart()`.
    @ObservationIgnored var unboundStartPermitSource: PlaybackStartPermitSource?
    public internal(set) var activeResumeSession: RestoreSession?
    public internal(set) var activePlaybackLease: DownloadLeaseHandle?
    /// Die offene Rückfrage „Download pausieren?" (B-859), solange sie auf die Nutzerin wartet.
    public internal(set) var pauseDownloadRequest: PauseDownloadRequest?
    @ObservationIgnored
    var pauseAnswerContinuation: CheckedContinuation<Bool, Never>?
    /// Der offene Hinweis „Läuft gerade auf einem anderen Gerät" (B-860 PR 3a), solange er auf die Nutzerin wartet.
    public internal(set) var foreignStartRequest: ForeignStartRequest?
    @ObservationIgnored
    var foreignAnswerContinuation: CheckedContinuation<Bool, Never>?
    /// Der Versuch (`resolveAttempt`), der den Hinweis überspringt, weil „Hier weiterschauen" ihn schon
    /// beantwortet hat. Gilt genau einmal und wird am Gate verbraucht.
    @ObservationIgnored var suppressForeignHintForAttempt: Int?
    var activeResumePolicy: PlaybackResumePolicy
    /// Beobachtung der Verdrängung für den laufenden Versuch (`PlayerSessionModel+Displacement.swift`).
    @ObservationIgnored var displacementTask: Task<Void, Never>?
    /// Wechselt mit jeder Beobachtung und beim Abbau: Eine Meldung einer früheren Beobachtung wirkt nie.
    @ObservationIgnored var displacementObservationID = 0
    /// Der Versuch, dessen Fortschritt `applyDisplacement` schon gesichert hat.
    @ObservationIgnored var displacedAttemptID: Int?
    /// Der beim Verdrängen eingefrorene Fortschritt: „Hier weiterschauen“ springt genau hierhin, ohne auf
    /// die noch ausstehende Sicherung zu warten.
    @ObservationIgnored var displacedResume: DisplacedResume?
    public private(set) var controlsRevealRequest = 0
    private(set) var sceneActivity: PlayerSceneActivity = .active
    /// Warten auf den Anbieter (B-863), siehe `PlayerSessionModel+ProviderWait.swift`.
    @ObservationIgnored var providerWaitTask: Task<Void, Never>?
    @ObservationIgnored var providerWaitToken = UUID()
    /// Wie viele Engines dieser Versuch für den Start gebaut hat (0: Wache nicht scharf).
    @ObservationIgnored var providerWaitStarts = 0
    @ObservationIgnored var providerWaitUsed = false
    /// Ein früher Fehler hat ins Warten geführt; die Schleife fragt den Anbieter einmal nach dem Titel (B-966).
    @ObservationIgnored var providerWaitTitleCheckPending = false
    /// Beginn der laufenden Runde — nur für die Anzeige des Countdowns, nie für Ablaufentscheidungen.
    @ObservationIgnored var providerWaitRoundStart = Date()
    /// Die Grenze, die die Auskunft des Versuchs gemeldet hat; eine übernommene Sperre erbt sie.
    @ObservationIgnored var attemptConnectionLimit: ConnectionLimit = .unknown
    @ObservationIgnored
    public private(set) lazy var zap = PlayerZapCoordinator(session: self)

    /// Lesbar im ganzen Modul, setzbar nur hier über `attach` (SE-0169): Der Abbau in
    /// `PlayerSessionModel+PiP.swift` muss unterscheiden können, ob überhaupt schon angehängt
    /// wurde — über `attachedDependencies` wäre das ein Programmabbruch statt einer Antwort.
    private(set) var dependencies: Dependencies?

    /// Anwesenheitsbuchführung (B-777); Pflicht im Initializer, siehe `PlayerPresencePort`.
    let presence: PlayerPresencePort
    /// B-876 PR 6, Besitzmarke: Das Modell schuldet genau einen Abschluss (Engine, Download-Schutz,
    /// Anwesenheit). Wahr ab `init` beim Restore, sonst ab dem ersten `handleAppear`. Nur
    /// `finishOwnership` löscht sie; eine Übergabe an den Holder nimmt sie mit.
    @ObservationIgnored var holdsOwnership = false
    /// Der noch nicht übernommene Restore-Kandidat; `loadEngine` leert ihn beim Übernehmen.
    /// Getrennt von `activeResumeSession`, das nach der Übernahme „dieser Versuch läuft auf der
    /// übernommenen Engine" heißt und dann gelesen wird.
    @ObservationIgnored var unadoptedRestore: RestoreSession?

    public struct RestoreSession {
        public let engine: any PlaybackEngine
        public let downloadLease: DownloadLeaseHandle?
        public init(engine: any PlaybackEngine, downloadLease: DownloadLeaseHandle?) {
            self.engine = engine
            self.downloadLease = downloadLease
        }
    }
    public init(
        item: PlayableItem,
        source: SourceSnapshot?,
        resumePolicy: PlaybackResumePolicy,
        resumeSession: RestoreSession?,
        context: PlayerOverlayContext?,
        autoplayQueue: EpisodeAutoplayQueue?,
        presence: PlayerPresencePort
    ) {
        self.presence = presence
        self.holdsOwnership = resumeSession != nil
        self.unadoptedRestore = resumeSession
        self.item = item
        self.source = source
        self.autoplayQueue = autoplayQueue
        self.context = context
        self.currentItem = item
        self.overlayContext = context
        self.activeResumeSession = resumeSession
        self.activeResumePolicy = resumePolicy
    }
    public func attach(_ dependencies: Dependencies) {
        guard self.dependencies == nil else { return }
        self.dependencies = dependencies
    }

    public func scenePhaseChanged(_ newPhase: PlayerSceneActivity) {
        sceneActivity = newPhase
        if newPhase == .background, let engine, !engine.allowsPiP {
            setPlaybackIntent(.paused)
            engine.pause()
        }
    }
    public func handleAppear() {
        if !holdsOwnership {
            holdsOwnership = true
            presence.began()
        }
        zap.markActive()
    }
    public func setVideoGravity(_ gravity: VideoGravity) {
        videoGravity = gravity
    }

    func tearDownEngine() {
        engine?.teardown()
    }
    /// Der EINZIGE Setzer für Adresse und Header des laufenden Senders — beide wechseln immer
    /// gemeinsam, sonst liefe die Wiederaufbau- oder Probe-Logik mit den Headern des Vorgängers.
    private func setCurrentMedia(url: URL, requestHints: StreamRequestHints?) {
        currentMediaURL = url
        currentRequestHints = requestHints
    }

    func prepareCommittedZap(
        targetItem: PlayableItem,
        snapshot: CachedChannelSnapshot,
        stream: ResolvedStream
    ) {
        // Ein Wechsel der Folge entwertet eine Bindung (ohne Bindung wirkungslos), samt ihrer Startfreigabe.
        endEpisodeAttempt()
        endArchivePlayback()
        setCurrentMedia(url: stream.url, requestHints: stream.requestHints)
        currentItem = targetItem
        overlayContext?.posterURL = snapshot.logoURL
        overlayContext?.categoryLabel = snapshot.groupTitle
        scheduleArchiveOfferRefresh()
    }
    public func requestControlsReveal() {
        controlsRevealRequest += 1
    }
    func announceZapTitle(_ title: String) { attachedDependencies.onZapAnnouncement(title) }

    func scheduleZapRebuild(_ mediaItem: MediaItem) {
        guard !isDisplaced else { return }
        pendingResolvedZapMediaItem = mediaItem
        resolveAttempt += 1
    }
    func beginInPlaceZap(
        with currentEngine: any PlaybackEngine,
        mediaItem: MediaItem
    ) -> Int {
        // Ein neuer Versuch entwertet eine Bindung (ohne Bindung wirkungslos), samt ihrer Startfreigabe.
        endEpisodeAttempt()
        revokeTitleResumeOffer()
        playbackAttemptID += 1
        playbackIntent = .playing
        currentEngine.load(mediaItem)
        playHoldingUnderCover(currentEngine, adoptsIntent: true)
        videoGravity = currentEngine.videoGravity
        startLiveStreamStartupWatch()
        return playbackAttemptID
    }
    /// B-891 PR 3b: Der Anschluss auf derselben Engine wechselt die Adresse im laufenden Versuch.
    func noteSeamlessArchiveMedia(_ media: MediaItem) {
        setCurrentMedia(url: media.url, requestHints: media.requestHints)
    }
    func setDidPlaySinceLastLoad(_ value: Bool) {
        didPlaySinceLastLoad = value
    }

    func publishPlaybackState(_ state: PlaybackState) {
        playbackState = state
    }
    func applyZapEngineFailure(didPlay: Bool, error: PlaybackError) {
        guard !isDisplaced, !handleArchiveEngineFailure(error) else { return }
        didPlaySinceLastLoad = didPlay
        playbackState = .failed(error)
        phase = .failed(.playbackFailed(error))
    }
    func applyLiveStartupTimeout() {
        guard !isDisplaced else { return }
        timedOutLiveStreamAttempt = resolveAttempt
        if !handleArchiveStartupTimeout() { phase = .failed(.liveStreamUnavailable) }
        engine?.teardown()
    }

    var isRestoringFromPiP: Bool { activeResumeSession != nil }
    public enum Phase {
        case resolving
        case playing
        case failed(PlayerFailure)
        /// Ein anderes Gerät spielt das Konto mit Vorfahrt (B-860 PR 2c): Engine abgebaut, Sperre frei,
        /// Dialog über schwarzer Fläche. Nur eine Nutzerhandlung verlässt diesen Zustand.
        case displaced(PlaybackDisplacement)
        /// Der Anbieter gibt den einzigen Zugang noch nicht frei (B-863): keine Engine, Sperre bleibt.
        case waitingForProvider(ProviderWait)
    }
    func scheduleZapEPGRefresh() {
        zap.scheduleEPGRefresh()
    }

    func cancelZapEPGRefresh() {
        zap.cancelEPGRefresh()
    }
    func stopZapLifecycleRefreshes() {
        zap.cancelAllWork()
    }
}

extension PlayerSessionModel {
    /// Hält den Resolver-Cache über einzelne Player-Präsentationen hinweg warm.
    public static let sharedResolver = StreamURLResolver(
        transport: .live,
        store: SourceCredentialStore.live()
    )
    func loadEngine(
        probe: PlaybackStartupProbe?, adoptedHold: DownloadLeaseHandle?, start: PlaybackStartMark
    ) async -> (engine: (any PlaybackEngine)?, lease: DownloadLeaseHandle?) {
        probe?.describeItem(
            mediaKind: String(describing: currentItem.kind),
            sourceKind: source.map { String(describing: $0.kind) } ?? "offline"
        )
        if let resumeSession = activeResumeSession {
            unadoptedRestore = nil
            if let heldLease = resumeSession.downloadLease {
                // **Kein Leck, obwohl hier nichts freigegeben wird**:
                // `transfer()` liefert laut eigener Doku genau dann `nil`, wenn eine gleichzeitige
                // Freigabe gewonnen hat — der alte Handle ist dann bereits verbraucht, und ein
                // `release()` darauf wäre wirkungslos. Der Coordinator-Zähler steht schon auf null.
                guard let transferredLease = heldLease.transfer() else {
                    resumeSession.engine.teardown()
                    phase = .failed(.playbackFailed(nil))
                    return (nil, nil)
                }
                return (resumeSession.engine, transferredLease)
            }
            return (resumeSession.engine, nil)
        }

        // Eine übernommene Sperre derselben Quelle gehört diesem Versuch; jeder Ausstieg unten
        // reicht sie als `lease` zurück, damit der Freigabepunkt sie schließt.
        var lease: DownloadLeaseHandle? = adoptedHold
        let mediaItem: MediaItem
        if let pendingResolvedZapMediaItem,
           pendingResolvedZapMediaItem.id == currentItem.streamID {
            self.pendingResolvedZapMediaItem = nil
            mediaItem = pendingResolvedZapMediaItem
        } else {
            let resolved = await resolvePlaybackURL(start: start)
            // Eine lokale Datei gibt es nur ohne übernommene Sperre (siehe `adoptPlaybackHold…`).
            lease = resolved.lease ?? lease
            // B-907/B-931: Ein Start, dessen Bindung oder Freigabe inzwischen entwertet ist, setzt nichts mehr.
            guard let stream = resolved.stream, isCurrentStart(start) else { return (nil, lease) }
            probe?.markResolved()
            mediaItem = playbackMediaItem(for: stream.url, requestHints: stream.requestHints)
        }
        setCurrentMedia(url: mediaItem.url, requestHints: mediaItem.requestHints)
        guard !Task.isCancelled else { return (nil, lease) }

        let held = await holdSourceIfPlayingOverTheNetwork(keeping: lease, start: start)
        lease = held.lease
        // Die erworbene Sperre geht mit `lease` an den Freigabepunkt zurück, auch beim verworfenen Start.
        guard held.proceed, !Task.isCancelled, isCurrentStart(start) else { return (nil, lease) }

        probe?.describeEngine(
            engineKind: String(describing: engineFactory.engineKind(for: mediaItem)),
            streamType: String(describing: mediaItem.streamType)
        )
        let builtEngine = engineFactory.makeEngine(for: mediaItem)
        probe?.markEngineBuilt()
        bindInitialLiveZapAttemptIfNeeded()
        builtEngine.load(mediaItem)
        builtEngine.play()
        return (builtEngine, lease)
    }
    public func resolveAndLoad(isAutoplayEnabled: Bool) async {
        segmentRuntime.autoplayEnabled = isAutoplayEnabled
        let lease = await runPlaybackAttempt(isAutoplayEnabled: isAutoplayEnabled)
        if let lease, activePlaybackLease === lease {
            activePlaybackLease = nil
        }
        await lease?.release()
    }
    /// Reicht den versuchsgebundenen Datei-Lease an den einzigen Freigabepunkt zurück.
    private func runPlaybackAttempt(isAutoplayEnabled: Bool) async -> DownloadLeaseHandle? {
        // **Vor jedem `await` und vor dem Abbau der alten Engine:** Die alte Sperre endet erst, wenn
        // der alte Versuch ausläuft — nach dem Abbau, den `prepareForNewPlaybackAttempt` auslöst.
        // Wer sie vorher übernimmt, lässt die Quelle beim Umschalten nie frei (Live-Zapping mit
        // Neuaufbau, nächste Folge).
        let adoptedHold = adoptPlaybackHoldForNewAttempt()
        prepareForNewPlaybackAttempt()
        let attemptID = playbackAttemptID
        let attemptItem = currentItem
        let startContext = makeAttemptStartContext()
        let start = startContext.mark
        let isRestoringFromPiP = activeResumeSession != nil
        let probe = PlaybackStartupProbe.forRealStart(isResume: isRestoringFromPiP)

        let (candidateEngine, lease) = await loadEngineRevokingOnCancel(
            probe: probe, adoptedHold: adoptedHold, start: start, permitSource: startContext.permitSource
        )
        guard let newEngine = candidateEngine else {
            probe?.finishBeforeEngine(cancelled: Task.isCancelled)
            return lease
        }
        // B-907/B-931: Die Engine eines entwerteten Starts übernimmt nie Engine, Phase oder Sperre.
        guard isCurrentStart(start) else {
            newEngine.teardown()
            return lease
        }
        let ownObservationID = installStartedEngine(
            newEngine, lease: lease, attemptID: attemptID, isRestoringFromPiP: isRestoringFromPiP
        )
        releaseUnboundStart(startContext.permitSource)
        if isRestoringFromPiP, newEngine.state != .ended {
            progressTask = startProgressTrackingIfNeeded(engine: newEngine)
            // B-907 PR 5a (G1): Die Rückkehr zeigt gespeicherte Marken. `referenceSpent` ist ab Anlage gesetzt,
            // der Start liest nur den Speicher — nie Netz.
            startSegmentWork(engine: newEngine)
        }

        if PlaybackRestoreEndPolicy.shouldHandleEndedState(
            isRestoring: isRestoringFromPiP, state: newEngine.state
        ) {
            handlePlaybackEnded(start.episode, isAutoplayEnabled: isAutoplayEnabled, endedEngine: newEngine)
        }
        let end = await observeWithProviderWait(
            engine: newEngine, start: start, probe: probe, isAutoplayEnabled: isAutoplayEnabled
        )
        let (finalEngine, engineFailed, startDiscarded) = (end.engine, end.outcome.engineFailed, end.outcome.startDiscarded)
        // Der Versuch ist zu Ende: Seine Sperre wird gleich freigegeben, eine Verdrängung hätte nichts mehr zu
        // beenden. Nur die eigene Beobachtung: Ein Neuaufbau (Zappen) hat schon eine neue gestartet.
        if displacementObservationID == ownObservationID { stopDisplacementObservation() }
        probe?.finishAfterStream(
            timedOut: timedOutLiveStreamAttempt == resolveAttempt,
            engineFailed: engineFailed
        )
        await finishAttemptProgress(
            context: startContext, attemptItem: attemptItem, finalEngine: finalEngine, startDiscarded: startDiscarded
        )

        let heldByPiPHolder = finalEngine.map { pipHolder.isHolding($0) } ?? false
        if (engineFailed || Task.isCancelled || timedOutLiveStreamAttempt == resolveAttempt) && !heldByPiPHolder {
            finalEngine?.teardown()
        }
        return lease
    }
    /// Übernimmt die frische Engine des Versuchs; liefert die Kennung der eigenen Verdrängungsbeobachtung.
    private func installStartedEngine(
        _ newEngine: any PlaybackEngine, lease: DownloadLeaseHandle?, attemptID: Int, isRestoringFromPiP: Bool
    ) -> Int {
        revokeTitleResumeOffer()
        titleResumeOfferRuntime.isInPiP = false
        if let avEngine = newEngine as? AVKitPlaybackEngine {
            avEngine.onExternalUserSeek = { [weak self, weak avEngine] in
                guard let self, let avEngine, self.engine === avEngine else { return }
                self.noteUserSeek()
            }
        }
        activePlaybackLease = lease
        engine = newEngine
        videoGravity = newEngine.videoGravity
        bindArchiveAttempt(attemptID, engine: newEngine)
        phase = .playing
        // Eine übernommene PiP-Engine spielt schon und hat ihren Stand: Ihr Takt startet gleich, ihr Messwert gilt.
        if isRestoringFromPiP { progressRelease = ProgressRelease(attemptID: attemptID, engine: newEngine) }
        startDisplacementObservation(for: lease)
        let ownObservationID = displacementObservationID
        if !isRestoringFromPiP { startLiveStreamStartupWatch() }
        armProviderWaitWatchForFirstStart()
        scheduleZapEPGRefresh()
        pauseNewEngineIfNotAudible(newEngine)
        return ownObservationID
    }
    private func bindInitialLiveZapAttemptIfNeeded() {
        guard currentItem.kind == .live else { return }
        zap.bindInitialAttempt(playbackAttemptID: playbackAttemptID)
    }
    /// Die Adresse für die **eine** Nachfrage dieses Versuchs (B-662), oder `nil`, wenn nicht gefragt
    /// werden darf. Verbraucht die Nachfrage: Ein zweiter Aufruf im selben Versuch liefert `nil`.
    func claimRefusalProbeURL() -> URL? {
        guard !didPlaySinceLastLoad, archivePlayback == nil, !isArchiveFailure else { return nil }
        guard let url = currentMediaURL, refusalProbeAttemptID != playbackAttemptID else { return nil }
        // Die Nachfrage ruft die Adresse ohne Anfrage-Header ab. Bei einem Sender, der seine
        // Header braucht, wäre die Antwort (typisch 403) kein Urteil über den Titel, sondern über
        // die fehlenden Header — und würde eine falsche Fehlermeldung erzeugen. Also keine Probe.
        guard currentRequestHints == nil else { return nil }
        refusalProbeAttemptID = playbackAttemptID
        return url
    }

    func refineFailureMessageIfProviderRefusesTitle() {
        guard let url = claimRefusalProbeURL() else { return }
        let versuch = playbackAttemptID
        refusalProbeTask?.cancel()
        refusalProbeTask = Task {
            guard await attachedDependencies.refusalProbe(url) == .providerRefusesTitle else { return }
            guard !Task.isCancelled, versuch == playbackAttemptID, case .failed = phase else { return }
            phase = .failed(.providerRefusesTitle)
        }
    }

    public func toggleFitFillGravity() {
        guard let engine else { return }
        let next = videoGravity.fitFillToggled
        videoGravity = next
        engine.setVideoGravity(next)
    }

    func prepareForNewPlaybackAttempt() {
        cancelLiveStreamStartupWatch()
        cancelZapEPGRefresh()
        zap.resetForNewPlaybackAttempt()
        stopDisplacementObservation()
        endEpisodeAttempt()
        revokeTitleResumeOffer()
        playbackAttemptID += 1
        watchdogLogger.info(
            "playback-attempt attempt=\(self.playbackAttemptID, privacy: .public) reason=resolve"
        )
        timedOutLiveStreamAttempt = nil
        cancelProviderWaitWatch()
        providerWaitStarts = 0
        providerWaitUsed = false
        providerWaitTitleCheckPending = false
        phase = .resolving
        playbackState = .idle
        didBeginPlayback = activeResumeSession != nil
        progressRelease = nil
        engine?.teardown()
        engine = nil
        beginEpisodeAttemptIfNeeded()
    }
    func startLiveStreamStartupWatch() {
        guard currentItem.kind == .live else {
            watchdogLogger.info(
                "watchdog-skipped kind=\(self.currentItem.kind.rawValue, privacy: .public)"
            )
            return
        }
        cancelLiveStreamStartupWatch()
        let token = UUID()
        liveStreamStartupToken = token
        let attemptID = playbackAttemptID
        watchdogLogger.info("watchdog-armed attempt=\(attemptID, privacy: .public)")
        liveStreamStartupTask = Task {
            do {
                try await attachedDependencies.sleep(LiveStreamStartupFailurePolicy.timeout)
            } catch {
                return
            }

            let wokeCancelled = Task.isCancelled
            let wokeTokenValid = liveStreamStartupToken == token
            let wokePhase = phase
            let wokeState = playbackState
            watchdogLogger.info(
                """
                watchdog-woke attempt=\(attemptID, privacy: .public) \
                cancelled=\(wokeCancelled, privacy: .public) \
                tokenValid=\(wokeTokenValid, privacy: .public) \
                phase=\(wokePhase.logToken, privacy: .public) \
                state=\(wokeState.logToken, privacy: .public)
                """
            )
            guard !Task.isCancelled,
                  liveStreamStartupToken == token,
                  case .playing = phase,
                  LiveStreamStartupFailurePolicy.shouldShowUnreachableStreamError(for: playbackState)
            else {
                return
            }
            watchdogLogger.info("watchdog-fired attempt=\(attemptID, privacy: .public)")
            zap.handleStartupTimedOut(attemptID: attemptID)
        }
    }

    func cancelLiveStreamStartupWatch() {
        liveStreamStartupTask?.cancel()
        liveStreamStartupTask = nil
        liveStreamStartupToken = UUID()
    }
    /// Verarbeitet den geordneten Zustandsstrom bis zum Fehler oder Abbruch.
    /// `episode`: die Bindung, unter der der Versuch begann — nie neu gelesen (B-907).
    func observePlayback(
        engine newEngine: any PlaybackEngine,
        probe: PlaybackStartupProbe?,
        isAutoplayEnabled: Bool,
        episode: EpisodeAttemptToken?
    ) async -> ObservationOutcome {
        var (engineFailed, startDiscarded) = (false, false)
        var didHandleInitialPlayback = activeResumeSession != nil
        var filmRound = FilmRoundTracker(engineState: newEngine.state)
        if activeResumeSession != nil { didPlaySinceLastLoad = true }
        for await newState in newEngine.statePublisher {
            // Negativguard: Eine Verdrängung hat die Engine schon abgebaut. Ob jede Engine ihren
            // Strom beim Abbau beendet, ist nicht belegt — sie darf hier nichts mehr anstoßen.
            if endsPlaybackObservation { break }
            // B-907: Ein Ereignis einer abgelösten Engine bewirkt nichts; `.failed` beendet nur die Beobachtung.
            let decision = isStaleObservation(episode, engine: newEngine)
                ? Self.staleDecision(for: newState)
                : zap.applyIncomingPlaybackState(newState, from: newEngine)
            if decision == .stop {
                engineFailed = true
                break
            }
            if decision == .skip { continue }
            disarmProviderWaitWatch(on: newState)
            if await !handleInitialPlaying(
                newState, handled: &didHandleInitialPlayback, engine: newEngine, probe: probe, episode: episode
            ) { startDiscarded = true; break }
            if newState == .ended {
                handlePlaybackEnded(episode, isAutoplayEnabled: isAutoplayEnabled, endedEngine: newEngine)
            }
            await noteFilmRound(newState, tracker: &filmRound, engine: newEngine)
            if newState == .playing, didHandleInitialPlayback, progressTask == nil {
                // Der Countdown wird erst dort geleert, wo die Bindung geprüft ist.
                await resumePlaybackAfterEnd(episode, engine: newEngine)
            }
            if case .failed(let playbackError) = newState {
                engineFailed = applyObservedFailure(playbackError)
                break
            }
        }
        if case .failed = playbackState { engineFailed = true }
        return ObservationOutcome(engineFailed: engineFailed, startDiscarded: startDiscarded)
    }

    public func advanceToNextEpisode(_ entry: EpisodeAutoplayQueue.Entry) {
        // Ein Countdown, den eine Verdrängung entwertet hat (oder ein veralteter), startet nichts.
        guard !isDisplaced, autoplayPrompt == entry else { return }
        switchEpisode(to: entry.item)
    }
    /// **Der eine synchrone Folgenwechsel** (B-907, A4): Countdown, Fortsetzen und Item in einem Schritt.
    func switchEpisode(to item: PlayableItem) {
        // B-907: Die Bindung der alten Folge endet synchron; bis zum Neuaufbau gehört die Engine noch zu ihr
        // (Schreibbesitz, `isInSwitchWindow`).
        endEpisodeAttempt()
        autoplayPrompt = nil
        activeResumeSession = nil
        activeResumePolicy = .automatic
        currentItem = item
        resolveAttempt += 1
    }
}

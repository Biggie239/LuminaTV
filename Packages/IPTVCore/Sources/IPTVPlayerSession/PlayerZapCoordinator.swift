import Foundation
import IPTVModels
import IPTVPlayback
import IPTVSync

extension PlayerSessionModel.Phase {
    /// Kurzform für Protokollzeilen — die Meldung der Fehlerphase bleibt draußen (ADR 0002).
    var logToken: String {
        switch self {
        case .resolving: "resolving"
        case .playing: "playing"
        case .failed: "failed"
        case .displaced: "displaced"
        case .waitingForProvider: "waitingForProvider"
        }
    }
}

/// B-562: Zap-Controller, Navigationslauf und Resolve/Commit einer Player-Session.
@MainActor
@Observable
public final class PlayerZapCoordinator {
    unowned let session: PlayerSessionModel

    public private(set) var controller: PlayerZapController?
    private var navigationTask: Task<Void, Never>?
    private var resolveTask: Task<Void, Never>?
    private var epgRefreshTask: Task<Void, Never>?
    private var commandPipeline: Task<Void, Never>?
    /// Nicht `private` (SE-0169): Welcher Zaun-Ausgang den Merker `didPlaySinceLastLoad` pflegt
    /// und welcher ihn absichtlich unangetastet lässt, ist der Kern des Zaun-Fixes in diesem PR —
    /// und ohne Zugriff auf den Zaunzustand ließe sich der `.publish`-Ausgang nur beschreiben,
    /// nicht prüfen.
    var attemptFence = LiveZapAttemptFence()
    private(set) var isPlaybackScreenActive = true
    #if os(tvOS)
    public private(set) var tvControlMode = TVZapControlMode()
    public private(set) var showsTransientBanner = false
    private var bannerHideTask: Task<Void, Never>?
    #endif
    private struct PendingListSelection {
        let id: UUID
        let continuation: CheckedContinuation<Bool, Never>
    }
    private var pendingListSelection: PendingListSelection?
    private(set) var lastAnnouncedTitle: String?

    init(session: PlayerSessionModel) {
        self.session = session
    }

    func scheduleEPGRefresh() {
        cancelEPGRefresh()
        guard let controller else { return }
        epgRefreshTask = Task { await controller.refreshCurrentEPGIfNeeded() }
    }

    func cancelEPGRefresh() {
        epgRefreshTask?.cancel()
        epgRefreshTask = nil
    }

    func markActive() {
        isPlaybackScreenActive = true
    }

    func resetForNewPlaybackAttempt() {
        attemptFence.reset()
        #if os(tvOS)
        tvControlMode.reset()
        showsTransientBanner = false
        bannerHideTask?.cancel()
        #endif
    }

    func bindInitialAttempt(playbackAttemptID: Int) {
        attemptFence.bindInitialAttempt(playbackAttemptID: playbackAttemptID)
    }

    func handleStartupTimedOut(attemptID: Int) {
        applyZapFenceAction(attemptFence.handleStartupTimedOut(attemptID: attemptID))
    }

    func cancelAllWork() {
        isPlaybackScreenActive = false
        cancelEPGRefresh()
        navigationTask?.cancel()
        navigationTask = nil
        resolveTask?.cancel()
        resolveTask = nil
        pendingListSelection?.continuation.resume(returning: false)
        pendingListSelection = nil
        attemptFence.reset()
        #if os(tvOS)
        tvControlMode.reset()
        bannerHideTask?.cancel()
        showsTransientBanner = false
        #endif
        runOnZapSession { [controller] in await controller?.finishSession() }
    }

}

extension PlayerZapCoordinator {
    // MARK: - Zap-Controller-Aufbau

    /// Gruppen-Session steht — Senderliste und Live-Info.
    public var canZap: Bool { controller?.isReady == true }

    /// **Darf überhaupt gewechselt werden?** Session bereit und Schalter an, sonst nichts — trägt
    /// Wisch, VoiceOver-Aktionen und den gemeinsamen Einstieg. Senderliste bleibt bei `canZap`.
    ///
    /// **Ohne Sichtbarkeitsregel, und das ist der Punkt**: Die tvOS-Regel „nur bei
    /// ausgeblendeten Knöpfen" gibt es nur, weil Links/Rechts sonst der Fokusnavigation gehören.
    /// Eine VoiceOver-Zusatzaktion konkurriert damit nicht — hinge sie an derselben Bedingung,
    /// verschwände sie auf der Apple TV genau bei sichtbaren, fokussierbaren Knöpfen.
    public func isZapCommandAllowed(settingEnabled: Bool, controlsVisible: Bool) -> Bool {
        PlayerZapNavigationAvailability.allowsNeighborCommand(
            sessionReady: canZap,
            settingEnabled: settingEnabled,
            controlsVisible: controlsVisible,
            requiresHiddenControls: false
        )
    }

    // Die Fernbedienungs-Regel (Links/Rechts nur bei ausgeblendeten Knöpfen) steht in
    // `PlayerScreen+ZapCommands.swift` — dort, wo der Move-Command-Pfad selbst lebt, und dort
    // ohnehin schon hinter `#if os(tvOS)`.

    /// Baut den Zap-Controller einmalig aus dem Live-Start-Kontext (`context.liveZap`, Task 2/6)
    /// auf und lädt dessen initiales Fenster. Der Controller wird erst veröffentlicht, wenn
    /// Session und Outcome-Consumer stehen; ohne Session bleibt `controller` nil. No-op ohne
    /// diesen Kontext und bei wiederholtem Aufruf (`controller` bereits gesetzt).
    /// **B-533④:** `ChannelGroupScreen` befüllte `liveZap`
    /// zeitweise NUR `#if os(tvOS)` — auf iOS/iPadOS gab es damals noch KEINEN Konsumenten
    /// (Banner/Kommandos wurden dort nirgends gerendert/verdrahtet), das Gate ersparte also nur
    /// unbegründeten Mehraufwand (DB-Fensterlesen + zweiter Now/Next-Cache + EPG-Query)
    /// bei jedem Live-Start auf iOS.
    /// **B-533⑤ Task 3 hebt dieses Gate bewusst wieder auf:** ⑤ baut GENAU den iOS-Konsumenten
    /// (`PhonePlayerOverlay`s Live-Zweig, 11c) — `ChannelGroupScreen` befüllt `liveZap` seither
    /// wieder auf iOS/iPadOS UND tvOS gleich (kein Plattform-Gate mehr dort). Das war ④s
    /// PR-lokale iOS-byte-identisch-Begründung, keine dauerhafte Architekturregel; der `isVLC`-
    /// Parameter unten bleibt weiterhin das (plattformunabhängige) Gate gegen den AVKit-Pfad.
    /// Neuer Parameter `isVLC` — nur bei VLC wird der
    /// (teure) Controller-Aufbau überhaupt versucht. Zappen bleibt Produktentscheid „v1 nur
    /// VLC+Gruppenlisten" (AVKit-Pfad unangetastet); ohne dieses Gate würde der Controller
    /// (Fenster-Laden + EPG-Query) auch für AVKit-Live-Streams unnötig aufgebaut, obwohl weder
    /// Banner noch Move-Command-Ebene ihn dort je zeigen/nutzen (die Engine-Art steht erst NACH
    /// dem Resolve fest, Router-Entscheidung anhand der aufgelösten URL, s. `performZap`s
    /// `currentKind`) — der Aufrufer (`PlayerScreen.body`, `case .playing`) übergibt sie daher
    /// erst dort, am spätestmöglichen sicheren Punkt (derselbe Punkt, an dem die Hidden-Move-
    /// Command-Ebene bereits `!(engine is AVKitPlaybackEngine)` prüft).
    public func setUpZapControllerIfNeeded(isVLC: Bool) async {
        guard isVLC, controller == nil, let liveZap = session.context?.liveZap else { return }
        let controller = PlayerZapController(
            context: liveZap, modelContainer: session.modelContainer,
            contentLock: session.attachedDependencies.contentLock
        )
        await controller.loadInitialWindowIfNeeded()
        guard !Task.isCancelled, controller.isReady, controller.outcomes != nil else { return }
        startZapNavigationLoop(controller)
        self.controller = controller
        scheduleEPGRefresh()
    }

    func startZapNavigationLoop(_ controller: PlayerZapController) {
        navigationTask?.cancel()
        guard let outcomes = controller.outcomes else { return }
        navigationTask = Task {
            for await outcome in outcomes {
                guard !Task.isCancelled else { return }
                await handleZapOutcome(outcome)
            }
        }
    }

    /// **Der einzige** Zustellweg zur Zap-Session. Die Annahme eines Kommandos läuft synchron auf
    /// dem MainActor und ist damit geordnet — eigenständige Tasks erreichen den Aktor jedoch in
    /// beliebiger Reihenfolge. Dann könnte eine abgebrochene Auswahl hinter der Abbruch-Grenze
    /// landen und doch noch laden, oder ein frischer Wisch vor dem Abbruch ankommen und als
    /// verworfen mitgezählt werden. Die Kette hängt jedes Kommando an das vorige und friert damit
    /// die Bedienreihenfolge ein. Ein zusätzlicher Zustellweg an der Leitung vorbei bricht diese
    /// Zusage lautlos.
    func runOnZapSession(_ operation: @escaping @MainActor () async -> Void) {
        let previous = commandPipeline
        commandPipeline = Task { @MainActor in
            await previous?.value
            await operation()
        }
    }

    public func requestZapNeighbor(
        _ direction: LiveZapWindow<CachedChannelSnapshot>.Direction,
        settingEnabled: Bool,
        controlsVisible: Bool
    ) {
        guard isZapCommandAllowed(
            settingEnabled: settingEnabled,
            controlsVisible: controlsVisible
        ), let controller else { return }
        #if os(tvOS)
        // Wieder nötig: Seit die VoiceOver-Aktionen diesen Einstieg auch bei sichtbaren Knöpfen
        // erreichen, ist `!controlsVisible` hier keine Selbstverständlichkeit mehr. Der versteckte
        // Zappmodus gilt nur der versteckten Bedienung; sichtbare Knöpfe haben ihr eigenes Banner.
        if !controlsVisible {
            tvControlMode.beginSequence()
        }
        #endif
        attemptFence.notePendingRequest()
        runOnZapSession { [controller] in _ = await controller.enqueueNeighbor(direction) }
    }

    public func requestAbsoluteZap(rawIndex: Int, controlsVisible: Bool) async -> Bool {
        guard let controller, controller.isReady else { return false }
        #if os(tvOS)
        if !controlsVisible {
            tvControlMode.beginSequence()
        }
        #endif
        attemptFence.notePendingRequest()
        return await withCheckedContinuation { continuation in
            pendingListSelection?.continuation.resume(returning: false)
            let requestID = UUID()
            pendingListSelection = PendingListSelection(
                id: requestID, continuation: continuation
            )
            runOnZapSession { [controller] in
                let serial = await controller.enqueueAbsolute(
                    rawIndex: rawIndex, requestID: requestID
                )
                guard self.pendingListSelection?.id == requestID else { return }
                guard serial != nil else {
                    self.settleZapRequestWithoutLoad()
                    self.finishPendingListSelection(false, requestID: requestID)
                    return
                }
            }
        }
    }

    public func cancelAbsoluteZapSelection() {
        resolveTask?.cancel()
        resolveTask = nil
        pendingListSelection?.continuation.resume(returning: false)
        pendingListSelection = nil
        // Abgerechnet wird exakt, was die Session verwirft: Befehle, die deswegen nie ein Ergebnis
        // melden. Ein bereits laufender Resolve rechnet seine eigene Anfrage selbst ab — früher
        // schätzte das eine `hadResolve`-Heuristik und verlor die Anfrage, wenn der laufende
        // Resolve zu einem älteren Befehl gehörte. Über dieselbe Leitung wie die Kommandos, damit
        // die Grenze genau zwischen den richtigen beiden Eingaben liegt.
        runOnZapSession {
            let discarded = await self.controller?.cancelPending() ?? 0
            for _ in 0..<discarded {
                self.settleZapRequestWithoutLoad()
            }
        }
    }

    /// Rechnet eine angenommene Anfrage ab, die nie zu einem Ladevorgang wird, und stellt die
    /// **vollständige** Nachbedingung her: Aktion anwenden, bei einem verzögert freigegebenen
    /// Engine-Fehler die Engine abbauen und auf tvOS den Zappmodus beenden, sobald keine Arbeit
    /// mehr offen ist.
    ///
    /// Warum das Abreißen hier und nicht in `applyZapFenceAction`: Auf dem direkten Weg beendet
    /// der Fehler die Beobachtungsschleife, und der Abbau folgt erst nach dem letzten
    /// Fortschritts-Schnappschuss. Wird der Fehler dagegen verzögert freigegeben, ist die
    /// Schleife nie stehen geblieben — dieser Weg muss sie selbst beenden, genau wie es der
    /// Wachhund-Pfad seit jeher tut.
    func settleZapRequestWithoutLoad() {
        let action = attemptFence.handleRequestSettledWithoutLoad()
        applyZapFenceAction(action)
        if case .applyEngineFailure = action {
            session.tearDownEngine()
        }
        #if os(tvOS)
        tvControlMode.endIfNoOpenWork(attemptFence)
        #endif
    }

    func handleZapOutcome(
        _ outcome: LiveZapNavigationSession<CachedChannelSnapshot>.NavigationOutcome
    ) async {
        switch outcome {
        case .newSelection(let selection):
            resolveTask?.cancel()
            resolveTask = Task { await resolveZapSelection(selection) }
        case .returnToCommitted(_, let requestID):
            resolveTask?.cancel()
            resolveTask = nil
            finishPendingListSelection(false, requestID: requestID)
            // Die Rückkehr selbst lädt nicht: die Abrechnung schließt diese Anfrage und gibt einen
            // gehaltenen Vorgänger frei. Der abgebrochene Resolve rechnet seine eigene Anfrage
            // selbst ab.
            settleZapRequestWithoutLoad()
        case .noMovement(_, let requestID):
            finishPendingListSelection(false, requestID: requestID)
            // Gruppenrand oder Lesefehler: ebenfalls eine Abrechnung, die einen gehaltenen
            // Terminalausgang des Vorgängers freigeben muss — sonst bliebe ein toter Sender
            // dauerhaft in der Ladephase stehen.
            settleZapRequestWithoutLoad()
        }
    }

    /// `requestID == nil` heißt: kein Listenbefehl, also nichts fortzusetzen.
    private func finishPendingListSelection(
        _ committed: Bool,
        requestID: UUID?
    ) {
        guard let requestID, let pending = pendingListSelection else { return }
        guard pending.id == requestID else { return }
        pending.continuation.resume(returning: committed)
        pendingListSelection = nil
    }

    private func resolveZapSelection(
        _ selection: LiveZapNavigationSession<CachedChannelSnapshot>.Selection
    ) async {
        guard let source = session.source,
              let stream = try? await session.attachedDependencies.resolvePlaybackURL(
                PlayableItem(channelSnapshot: selection.element, title: selection.element.name),
                source
              ) else {
            // Reject über dieselbe Leitung; EPG nur bei angenommenem Rollback, außerhalb der Kette.
            runOnZapSession { [controller] in
                let result = await controller?.reject(selection)
                if result?.committedWindow != nil { self.scheduleEPGRefresh() }
                self.settleZapRequestWithoutLoad()
                self.finishPendingListSelection(false, requestID: selection.requestID)
            }
            return
        }
        if Task.isCancelled {
            settleZapRequestWithoutLoad()
            return
        }
        // Commit gehört auf dieselbe Leitung wie Enqueue und Reject — sonst überholt er ein schon
        // angenommenes C (Herleitung im B-562-Plan). Die Nachbereitung bleibt
        // im Block, damit ein späterer Befehl hinter ihr wartet.
        runOnZapSession { [controller] in
            let result = await controller?.commit(selection) ?? .rejected
            guard result.committedWindow != nil else {
                self.settleZapRequestWithoutLoad()
                self.finishPendingListSelection(false, requestID: selection.requestID)
                return
            }
            self.finishPendingListSelection(true, requestID: selection.requestID)
            switch self.applyCommittedZap(selection: selection, stream: stream) {
            case .loadedInPlace:
                self.scheduleEPGRefresh()
            case .scheduledRebuild:
                break
            case .notApplied:
                self.settleZapRequestWithoutLoad()
            }
        }
    }

    /// Nicht `private`: Das ist die Verzweigung, an der ein Engine-Wechsel über einen Neuaufbau
    /// entscheidet — sie gehört geprüft und nicht nur beschrieben.
    enum CommittedZapApplication: Equatable {
        case loadedInPlace
        case scheduledRebuild
        case notApplied
    }

    func applyCommittedZap(
        selection: LiveZapNavigationSession<CachedChannelSnapshot>.Selection,
        stream: ResolvedStream
    ) -> CommittedZapApplication {
        guard isPlaybackScreenActive, let currentEngine = session.engine else { return .notApplied }
        let snapshot = selection.element
        let targetItem = PlayableItem(channelSnapshot: snapshot, title: snapshot.name)
        let mediaItem = MediaItem(
            id: targetItem.streamID, title: targetItem.title, url: stream.url,
            streamType: EngineRouter().streamType(for: stream.url),
            kind: targetItem.kind.mediaKind,
            requestHints: stream.requestHints
        )
        let nextKind = session.engineFactory.engineKind(for: mediaItem)
        let currentKind = currentEngine.engineKind

        session.prepareCommittedZap(targetItem: targetItem, snapshot: snapshot, stream: stream)
        announceAppliedZap(snapshot.name)
        #if os(iOS)
        session.requestControlsReveal()
        #endif
        #if os(tvOS)
        if tvControlMode.isActive {
            bannerHideTask?.cancel()
            showsTransientBanner = true
        }
        #endif

        if PlaybackOverlayClock.engineNeedsRebuild(current: currentKind, next: nextKind) {
            attemptFence.reset()
            #if os(tvOS)
            tvControlMode.reset()
            showsTransientBanner = false
            #endif
            session.scheduleZapRebuild(mediaItem)
            return .scheduledRebuild
        }

        let playbackAttemptID = session.beginInPlaceZap(with: currentEngine, mediaItem: mediaItem)
        attemptFence.registerLoad(generation: selection.generation, playbackAttemptID: playbackAttemptID)
        watchdogLogger.info(
            "playback-attempt attempt=\(playbackAttemptID, privacy: .public) reason=zap"
        )
        return .loadedInPlace
    }

    enum IncomingPlaybackDecision: Equatable {
        case proceed
        case skip
        case stop
    }

    func applyIncomingPlaybackState(
        _ newState: PlaybackState, from engine: (any PlaybackEngine)? = nil
    ) -> IncomingPlaybackDecision {
        // B-891: Ende und Fehler eines Archiv-Abschnitts fängt die Sitzung VOR dem Zaun ab (Plan 9.4).
        if let stops = session.interceptArchiveTermination(newState, from: engine) { return stops ? .stop : .skip }
        return session.currentItem.kind == .live
            ? applyLivePlaybackState(newState)
            : applyNonLivePlaybackState(newState)
    }

    private func applyNonLivePlaybackState(_ newState: PlaybackState) -> IncomingPlaybackDecision {
        if newState == .loading { session.setDidPlaySinceLastLoad(false) }
        if newState == .playing { session.setDidPlaySinceLastLoad(true) }
        session.publishPlaybackState(newState)
        return .proceed
    }

    /// Pflegt `didPlaySinceLastLoad` an EINER Stelle statt verteilt über die Zaun-Ausgänge — der
    /// Zaun-Ausgang ist dabei Eingabe, nicht Kontext. Jeder Ausgang läuft
    /// hier durch; welche davon den Merker anfassen, entscheidet diese Funktion allein.
    ///
    /// **Die Regel:** Ein durchgereichter Zustand (`.publish`, `.markPlaying`) pflegt den Merker;
    /// ein zurückgehaltener (`hold`, `ignore`, `continueDraining`) lässt ihn unangetastet. Genau
    /// das ist der Zaun-Fix dieses PRs: Ein verspäteter Zustand darf den Merker der laufenden
    /// Sitzung nicht mehr verändern. Vor der Korrektur setzte ausgerechnet `.publish` ihn bei
    /// `.playing` nicht — dann meldete ein späterer Fehler über
    /// `refineFailureMessageIfProviderRefusesTitle` „Anbieter stellt diesen Titel nicht bereit",
    /// obwohl der Stream nachweislich lief.
    private func updateDidPlayMarker(
        for newState: PlaybackState, fenceAction: LiveZapAttemptFence.Action
    ) {
        switch fenceAction {
        case .publish, .markPlaying:
            if newState == .loading { session.setDidPlaySinceLastLoad(false) }
            if newState == .playing { session.setDidPlaySinceLastLoad(true) }
        case .hold, .ignore, .continueDraining, .applyEngineFailure, .applyStartupTimeout:
            break
        }
    }

    private func applyLivePlaybackState(_ newState: PlaybackState) -> IncomingPlaybackDecision {
        let fenceAction: LiveZapAttemptFence.Action
        switch newState {
        case .loading:
            fenceAction = attemptFence.handleLoading()
        case .playing:
            fenceAction = attemptFence.handlePlaying()
        case .failed(let playbackError):
            fenceAction = attemptFence.handleEngineFailed(playbackError)
        default:
            fenceAction = attemptFence.handleNonTerminal()
        }
        // Vor der Auswertung des Ausgangs, damit die Regel wirklich an EINER Stelle steht und
        // jeder Zaun-Ausgang sie durchläuft — nicht nur die zwei, die weiter unten publizieren.
        updateDidPlayMarker(for: newState, fenceAction: fenceAction)
        switch fenceAction {
        case .hold, .ignore, .continueDraining:
            applyZapFenceAction(fenceAction)
            return .skip
        case .publish, .markPlaying:
            session.publishPlaybackState(newState)
            applyZapFenceAction(fenceAction)
            return .proceed
        case .applyEngineFailure:
            // `playbackState` setzt die Aktion selbst — sie trägt den Fehler mit.
            applyZapFenceAction(fenceAction)
            return .stop
        case .applyStartupTimeout:
            applyZapFenceAction(fenceAction)
            return .stop
        }
    }

    func applyZapFenceAction(_ action: LiveZapAttemptFence.Action) {
        #if os(tvOS)
        applyTVZapPresentation(action)
        #endif
        switch action {
        case .ignore, .hold, .continueDraining:
            break
        case .publish:
            break
        case .markPlaying:
            if action.disarmsWatchdog {
                session.cancelLiveStreamStartupWatchIfPlaybackStarted(.playing)
            }
        case .applyEngineFailure(let didPlay, let playbackError):
            // Der Fehler kommt aus der Aktion, nicht aus `playbackState`: Wurde der Ausgang
            // zurückgehalten, steht dort noch der alte Lade-/Pufferzustand — die Fehleranzeige
            // wäre sonst bei verzögerter Freigabe stumm geblieben.
            session.applyZapEngineFailure(didPlay: didPlay, error: playbackError)
            if !didPlay {
                session.refineFailureMessageIfProviderRefusesTitle()
            }
        case .applyStartupTimeout:
            session.applyLiveStartupTimeout()
        }
    }

    func applyLiveStartupTimeout() {
        session.applyLiveStartupTimeout()
    }

    private func announceAppliedZap(_ name: String) {
        lastAnnouncedTitle = name
        session.announceZapTitle(name)
    }

    #if os(tvOS)
    public func userRevealedControls() {
        tvControlMode.revealByUser()
    }

    public func isRemoteZapCommandAllowed(settingEnabled: Bool, controlsVisible: Bool) -> Bool {
        PlayerZapNavigationAvailability.allowsNeighborCommand(
            sessionReady: canZap,
            settingEnabled: settingEnabled,
            controlsVisible: controlsVisible,
            requiresHiddenControls: true
        )
    }

    func applyTVZapPresentation(_ action: LiveZapAttemptFence.Action) {
        tvControlMode.apply(action: action)
        switch action {
        case .markPlaying(_, endZapSequence: true):
            scheduleTransientZapBannerHide()
        case .applyEngineFailure, .applyStartupTimeout:
            showsTransientBanner = false
        default:
            break
        }
    }

    func scheduleTransientZapBannerHide() {
        bannerHideTask?.cancel()
        // Über dieselbe Zeit-Naht wie Watchdog und Fortschritts-Ticker:
        // ein rohes `Task.sleep` wäre die einzige Wanduhr im ganzen Modul geblieben und hätte
        // diesen Zweig dauerhaft untestbar gemacht.
        let sleep = session.attachedDependencies.sleep
        bannerHideTask = Task {
            try? await sleep(.seconds(4))
            guard !Task.isCancelled else { return }
            showsTransientBanner = false
        }
    }
    #endif
}

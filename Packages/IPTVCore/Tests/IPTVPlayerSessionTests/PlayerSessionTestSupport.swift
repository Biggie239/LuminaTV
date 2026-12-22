import Foundation
import SwiftData
import Testing
import IPTVDownloads
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// Ein von außen öffnbares Tor für asynchrone Tests. Es ersetzt Zeitabläufe durch eine
/// überprüfbare Reihenfolge und hält die Tests unabhängig von der Rechnergeschwindigkeit.
actor SessionTestSignal {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiters.append(continuation)
        }
    }
}

/// Eine kontrollierbare Schlaf-Naht für Watchdog und Fortschritts-Ticker.
actor SessionTestSleeper {
    private(set) var calls: [Duration] = []
    private(set) var resumedCalls: [Duration] = []
    /// Das gemeinsame Tor: `release()` öffnet es für alle Schläfer, eine Abbruch-Meldung nie.
    private var isReleased = false
    private var gateWaiters: [StepWaiter] = []
    private var wakesOnCancellation = true
    private var honorsCancellation = true
    /// Weckrufe für genau eine Dauer (B-891), die noch keinen Schläfer fanden.
    private var pendingWakes: [Duration: Int] = [:]

    func setIgnoresCancellation(_ ignoresCancellation: Bool) {
        wakesOnCancellation = !ignoresCancellation
        honorsCancellation = !ignoresCancellation
    }

    // MARK: Einzelschritt-Modus (B-863)

    /// Im Einzelschritt-Modus endet jeder Schlaf erst, wenn der Test `advance()` ruft (ältester zuerst).
    /// So lässt sich die Reihenfolge „15 s → 45 s → 15 s …“ Runde für Runde steuern, ohne Wanduhr.
    private var steppingEnabled = false
    private var stepPermits = 0
    private struct StepWaiter {
        let id: UUID
        let duration: Duration
        let continuation: CheckedContinuation<Void, Never>
    }
    private var stepWaiters: [StepWaiter] = []

    /// Die Dauern der Schläfe, die gerade auf `advance()` warten (ältester zuerst).
    var pendingDurations: [Duration] { stepWaiters.map(\.duration) }

    func enableStepping() { steppingEnabled = true }

    /// Lässt den ältesten wartenden Schlaf enden — oder den nächsten, der noch kommt.
    func advance() {
        if stepWaiters.isEmpty {
            stepPermits += 1
        } else {
            stepWaiters.removeFirst().continuation.resume()
        }
    }

    private func cancelStepWaiter(_ id: UUID) {
        guard let index = stepWaiters.firstIndex(where: { $0.id == id }) else { return }
        stepWaiters.remove(at: index).continuation.resume()
    }

    private func steppedSleep(_ duration: Duration) async throws {
        try Task.checkCancellation()
        if stepPermits > 0 {
            stepPermits -= 1
        } else {
            let id = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    stepWaiters.append(StepWaiter(id: id, duration: duration, continuation: continuation))
                }
            } onCancel: {
                Task { await self.cancelStepWaiter(id) }
            }
        }
        try Task.checkCancellation()
        resumedCalls.append(duration)
    }

    func sleep(_ duration: Duration) async throws {
        calls.append(duration)
        if steppingEnabled { return try await steppedSleep(duration) }
        if honorsCancellation { try Task.checkCancellation() }
        await waitAtGate(duration)
        resumedCalls.append(duration)
        if honorsCancellation { try Task.checkCancellation() }
    }

    /// Wartet am Tor. **Ein Abbruch weckt nur den eigenen Schläfer.** Vorher öffnete er das gemeinsame
    /// Tor für alle: Der Abbruch des alten Live-Watchdogs ließ den Watchdog des neuen Versuchs sofort
    /// "ablaufen" und baute dessen Engine ab (B-865, rund 4 % der Läufe von
    /// `rebuildOfTheSameSourceKeepsTheHold`). In Produktion schläft jeder Aufruf für sich.
    private func waitAtGate(_ duration: Duration) async {
        if isReleased { return }
        if let permits = pendingWakes[duration], permits > 0 {
            pendingWakes[duration] = permits - 1
            return
        }
        let id = UUID()
        let cancellable = wakesOnCancellation
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                // Ein Abbruch, der vor dem Eintragen kam, hätte keinen Eintrag zum Wecken gefunden.
                if cancellable, Task.isCancelled {
                    continuation.resume()
                } else {
                    gateWaiters.append(StepWaiter(id: id, duration: duration, continuation: continuation))
                }
            }
        } onCancel: {
            guard cancellable else { return }
            Task { await self.cancelGateWaiter(id) }
        }
    }

    private func cancelGateWaiter(_ id: UUID) {
        guard let index = gateWaiters.firstIndex(where: { $0.id == id }) else { return }
        gateWaiters.remove(at: index).continuation.resume()
    }

    /// Weckt den ältesten Schläfer genau dieser Dauer (B-891: 700-ms-Sammeln, 2-s-Stellenmerker),
    /// ohne die übrigen Wächter zu öffnen. Schläft noch keiner, gilt der Weckruf für den nächsten.
    func wake(_ duration: Duration) {
        if let index = gateWaiters.firstIndex(where: { $0.duration == duration }) {
            gateWaiters.remove(at: index).continuation.resume()
        } else {
            pendingWakes[duration, default: 0] += 1
        }
    }

    /// Wie viele Schläfer dieser Dauer gerade am Tor warten.
    func waitingCount(_ duration: Duration) -> Int {
        gateWaiters.filter { $0.duration == duration }.count
    }

    func release() async {
        isReleased = true
        let pending = gateWaiters
        gateWaiters.removeAll()
        pending.forEach { $0.continuation.resume() }
    }
}

/// Lässt den kooperativen Executor eine feste Zahl von Runden durchlaufen, bevor eine
/// **Abwesenheit** geprüft wird.
///
/// **Ehrlich benannt**: Das ist kein Abwesenheitsbeweis. Eine
/// Arbeit, die nie eingeplant wird, ist von einer Arbeit, die erst nach der tausendsten Runde
/// eingeplant würde, nicht zu unterscheiden. Ein einzelnes `Task.yield()` — die vorherige Form —
/// ist dafür aber deutlich zu wenig: Es lässt genau eine Fortsetzung laufen, während die geprüften
/// Pfade mehrere Aktor-Sprünge weit sind. Diese Schleife macht die Zusicherung so stark, wie sie
/// ohne echte Zeitkontrolle sein kann, und sagt im Namen, dass sie nur drainiert.
@MainActor
func sessionDrain(yields: Int = 1_000) async {
    for _ in 0..<yields { await Task.yield() }
}

/// Wartet in einer begrenzten Zahl kooperativer Runden auf eine Zustandsänderung.
/// Jede Runde gibt den Executor frei; es gibt keine zeitbasierte Testbedingung.
@MainActor
func sessionWaitUntil(
    _ expectation: String,
    yields: Int = 10_000,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () async -> Bool
) async {
    for _ in 0..<yields {
        if await condition() { return }
        await Task.yield()
    }
    Issue.record(
        "\(expectation) trat innerhalb von \(yields) kooperativen Verrichtungen nicht ein",
        sourceLocation: sourceLocation
    )
}

/// Nicht `final`: `FakeStandbyPlaybackEngine` (B-891 PR 3c) ergänzt die Vorauslade-Fähigkeit.
@MainActor
class FakePlaybackEngine: PlaybackEngine {
    let allowsPiP: Bool
    /// Die Engine weiß selbst, was sie ist — dieselbe Zusage wie bei den Produktionsengines.
    let engineKind: EngineRouter.EngineKind
    private(set) var state: PlaybackState
    private(set) var statePublisher: AsyncStream<PlaybackState>
    private let continuation: AsyncStream<PlaybackState>.Continuation
    private var streamIsFinished = false
    private(set) var loadCalls: [MediaItem] = []
    private(set) var playCount = 0
    private(set) var pauseCount = 0
    private(set) var seekCalls: [TimeInterval] = []
    private(set) var teardownCount = 0
    private(set) var audioTrackCalls: [AudioTrackID] = []
    private(set) var subtitleTrackCalls: [SubtitleTrackID?] = []
    private(set) var videoGravity: VideoGravity = .fit
    var playbackTime: PlaybackTime?
    /// B-907: Die Engine wartet noch auf die Landung eines Sprungs (Vorgabe wie im Protokoll: nein).
    var isAwaitingSeekLanding = false
    /// Trennt Anzeige und Fortschrittsbeleg wie die VLC-Engine während eines unbestätigten
    /// Sprungs: `true` heißt, `progressEvidenceTime` liefert `nil`, `playbackTime` bleibt.
    var withholdsProgressEvidence = false
    var progressEvidenceTime: PlaybackTime? { withholdsProgressEvidence ? nil : playbackTime }
    /// B-891: relative Stelle 0…1 wie VLCs `position`.
    var mediaPositionFraction: Double?
    /// Sofortiges Scheitern in `load` — Test-Hilfe für Fehlerzustände.
    var failLoadWith: PlaybackError?
    /// B-891 PR 3b: Antwort auf `continueSeamlessly(with:)` (Vorgabe wie im Protokoll: `false`).
    var acceptsSeamlessContinuation = false
    private(set) var continuationCalls: [MediaItem] = []
    /// Bildnachweis des aktuellen Mediums; ein Anschluss setzt ihn zurück wie die VLC-Engine.
    var hasDisplayedPictureOfCurrentMedia = false
    /// Reihenfolge der Mutationen (B-891 PR 3c: „verwerfen" vor allem anderen).
    var callLog: [String] = []

    init(
        kind: EngineRouter.EngineKind = .vlc,
        allowsPiP: Bool = false,
        initialState: PlaybackState = .idle,
        emitInitialState: Bool = false,
        playbackTime: PlaybackTime? = PlaybackTime(position: 20, duration: 100)
    ) {
        self.engineKind = kind
        self.allowsPiP = allowsPiP
        self.state = initialState
        self.playbackTime = playbackTime
        let (stream, continuation) = AsyncStream<PlaybackState>.makeStream()
        self.statePublisher = stream
        self.continuation = continuation
        if emitInitialState {
            continuation.yield(initialState)
        }
    }

    func load(_ media: MediaItem) {
        callLog.append("load")
        loadCalls.append(media)
        videoGravity = .fit
        if let failLoadWith {
            state = .failed(failLoadWith)
            continuation.yield(state)
            return
        }
        state = .loading
        continuation.yield(.loading)
    }

    func play() {
        callLog.append("play")
        playCount += 1
    }

    /// Wie die VLC-Engine: verlässt `.ended` mit `.buffering`, nie `.loading`; Stelle und
    /// Bildnachweis gehören danach dem neuen Medium.
    func continueSeamlessly(with media: MediaItem) -> Bool {
        callLog.append("continue")
        continuationCalls.append(media)
        guard acceptsSeamlessContinuation else { return false }
        hasDisplayedPictureOfCurrentMedia = false
        mediaPositionFraction = nil
        state = .buffering
        continuation.yield(.buffering)
        return true
    }

    func pause() {
        callLog.append("pause")
        pauseCount += 1
        state = .paused
        continuation.yield(.paused)
    }

    func seek(to seconds: TimeInterval) {
        callLog.append("seek")
        seekCalls.append(seconds)
    }

    func setAudioTrack(_ id: AudioTrackID) {
        audioTrackCalls.append(id)
    }

    func setSubtitleTrack(_ id: SubtitleTrackID?) {
        subtitleTrackCalls.append(id)
    }

    func setVideoGravity(_ gravity: VideoGravity) {
        videoGravity = gravity
    }

    func emit(_ newState: PlaybackState) {
        state = newState
        continuation.yield(newState)
    }

    func finishStateStream() {
        guard !streamIsFinished else { return }
        streamIsFinished = true
        continuation.finish()
    }

    func teardown() {
        callLog.append("teardown")
        teardownCount += 1
        state = .idle
        finishStateStream()
    }
}

@MainActor
final class FakeEngineFactory: PlaybackEngineFactory {
    /// Ohne Router antwortet die Fabrik pauschal `defaultKind` — das reicht für alle Fälle, in
    /// denen die Engine-Art keine Rolle spielt. Wer die Verzweigung „gleiche Art / andere Art"
    /// prüft, setzt stattdessen `router` und lässt damit die echte Produktionsentscheidung laufen.
    var router: EngineRouter?
    var defaultKind: EngineRouter.EngineKind = .vlc
    var nextAllowsPiP = false
    /// B-891 PR 3c: baut Engines mit Vorauslade-Fähigkeit (`FakeStandbyPlaybackEngine`).
    var makesStandbyEngines = false
    /// Optionale vorgefertigte Engines (z. B. echte `AVKitPlaybackEngine` für Integrations-Tests).
    var customEngines: [any PlaybackEngine] = []
    private(set) var makeCalls: [MediaItem] = []
    private(set) var engines: [FakePlaybackEngine] = []
    /// Je Aufbau: War jede schon gebaute Engine da bereits abgebaut? (Nie zwei Verbindungen.)
    private(set) var previousEnginesTornDownAtMake: [Bool] = []

    func makeEngine(for media: MediaItem) -> any PlaybackEngine {
        previousEnginesTornDownAtMake.append(engines.allSatisfy { $0.teardownCount > 0 })
        if !customEngines.isEmpty {
            makeCalls.append(media)
            return customEngines.removeFirst()
        }
        let kind = router?.preferredEngineKind(for: media) ?? defaultKind
        let engine = makesStandbyEngines
            ? FakeStandbyPlaybackEngine(kind: kind, allowsPiP: nextAllowsPiP)
            : FakePlaybackEngine(kind: kind, allowsPiP: nextAllowsPiP)
        makeCalls.append(media)
        engines.append(engine)
        return engine
    }

    func engineKind(for media: MediaItem) -> EngineRouter.EngineKind {
        router?.preferredEngineKind(for: media) ?? defaultKind
    }
}

actor FakeLeaseProvider: PlaybackFileLeasing {
    private(set) var acquireCalls: [UUID] = []
    private(set) var releaseCalls: [UUID] = []
    private var outcomes: [UUID: DownloadLeaseOutcome] = [:]
    private var defaultOutcome: DownloadLeaseOutcome = .unavailable
    private var acquireGate: SessionTestSignal?

    func setDefaultOutcome(_ outcome: DownloadLeaseOutcome) {
        defaultOutcome = outcome
    }

    func setOutcome(_ outcome: DownloadLeaseOutcome, for id: UUID) {
        outcomes[id] = outcome
    }

    func setAcquireGate(_ gate: SessionTestSignal?) {
        acquireGate = gate
    }

    func acquirePlaybackLease(_ downloadID: UUID) async -> DownloadLeaseOutcome {
        acquireCalls.append(downloadID)
        if let acquireGate { await acquireGate.wait() }
        return outcomes[downloadID] ?? defaultOutcome
    }

    func releasePlaybackLease(_ downloadID: UUID) async {
        releaseCalls.append(downloadID)
    }
}

@MainActor
final class FakePiPHolder: PiPHandoffHolding {
    var shouldDetach = true
    private(set) var detachCalls = 0
    private(set) var releaseCalls = 0
    /// B-876 PR 6: Wie oft der Holder wegen der Jugendschutz-Sperre eine übergebene Engine beendet hat.
    private(set) var terminateHeldCalls = 0
    private var heldEngineIDs: Set<ObjectIdentifier> = []

    func isHolding(_ engine: any PlaybackEngine) -> Bool {
        heldEngineIDs.contains(ObjectIdentifier(engine))
    }

    func detachForPiP(engine: any PlaybackEngine, container: ModelContainer) -> Bool {
        _ = container
        detachCalls += 1
        guard shouldDetach else { return false }
        heldEngineIDs.insert(ObjectIdentifier(engine))
        return true
    }

    func release(engine: any PlaybackEngine) {
        releaseCalls += 1
        heldEngineIDs.remove(ObjectIdentifier(engine))
    }

    func terminateHeld(engine: any PlaybackEngine) {
        guard isHolding(engine) else { return }
        terminateHeldCalls += 1
        heldEngineIDs.remove(ObjectIdentifier(engine))
        engine.teardown()
    }
}

actor SessionResolverFake {
    private var result: Result<URL, ResolveError> = .success(URL(string: "https://example.invalid/video.mp4")!)
    private var gate: SessionTestSignal?
    private(set) var calls: [PlayableItem] = []
    /// B-893: Header, die die Auflösungen mitliefern (Vorgabe: keine).
    private var requestHints: StreamRequestHints?

    func setResult(_ result: Result<URL, ResolveError>) {
        self.result = result
    }

    func setRequestHints(_ hints: StreamRequestHints?) { requestHints = hints }

    func setGate(_ gate: SessionTestSignal?) {
        self.gate = gate
    }

    func resolve(item: PlayableItem, source: SourceSnapshot) async throws -> ResolvedStream {
        _ = source
        calls.append(item)
        if let gate { await gate.wait() }
        return ResolvedStream(url: try result.get(), requestHints: requestHints)
    }
}

actor RefusalProbeFake {
    private var result: PlaybackRefusalCheck.Verdict?
    private var gate: SessionTestSignal?
    private(set) var calls: [URL] = []

    func setResult(_ result: PlaybackRefusalCheck.Verdict?) {
        self.result = result
    }

    func setGate(_ gate: SessionTestSignal?) {
        self.gate = gate
    }

    func verdict(for url: URL) async -> PlaybackRefusalCheck.Verdict? {
        calls.append(url)
        if let gate { await gate.wait() }
        return result
    }
}

@MainActor
final class SessionDismissCounter {
    private(set) var count = 0
    private(set) var announcements: [String] = []
    /// Wie oft das Paket gemeldet hat, dass der Player endgültig weg ist — im Produktionscode
    /// meldet sich hier der `PlayerPresenceTracker` ab (B-777).
    private(set) var presenceEndedCount = 0
    /// Wie oft die Anwesenheit angemeldet wurde (B-876 PR 6): Anmeldungen und Abmeldungen sind Zähler.
    private(set) var presenceBeganCount = 0

    func dismiss() {
        count += 1
    }

    func announce(_ title: String) {
        announcements.append(title)
    }

    func endPlayerPresence() {
        presenceEndedCount += 1
    }

    func beginPlayerPresence() {
        presenceBeganCount += 1
    }

    var presencePort: PlayerPresencePort {
        PlayerPresencePort(
            began: { [self] in beginPlayerPresence() },
            ended: { [self] in endPlayerPresence() }
        )
    }
}

/// Gemeinsamer, vollständig in-memory gehaltener Prüfaufbau. Jede Instanz hat eigene IDs und
/// eigene Fakes, damit Swift Testing die Fälle parallel ausführen kann.
@MainActor
struct SessionHarness {
    let container: ModelContainer
    let sourceID: UUID
    let source: SourceSnapshot?
    let factory: FakeEngineFactory
    let leaseProvider: FakeLeaseProvider
    let sourceHolder: FakeSourceHolder
    let pipHolder: FakePiPHolder
    let resolver: SessionResolverFake
    let refusalProbe: RefusalProbeFake
    let sleeper: SessionTestSleeper
    let callbacks: SessionDismissCounter
    let model: PlayerSessionModel

    init(
        item: PlayableItem,
        source: SourceSnapshot? = nil,
        resumePolicy: PlaybackResumePolicy = .automatic,
        resumeSession: PlayerSessionModel.RestoreSession? = nil,
        context: PlayerOverlayContext? = nil,
        autoplayQueue: EpisodeAutoplayQueue? = nil,
        container: ModelContainer? = nil,
        appear: Bool = true,
        archive: PlayerSessionModel.ArchiveAccess = .live,
        episodeSegments: EpisodeSegmentsAccess? = nil,
        titleResume: TitleResumeAccess? = nil,
        titleEpisodeResume: TitleEpisodeResumeAccess? = nil
    ) throws {
        self.container = try container ?? makeSessionContainer()
        self.sourceID = source?.id ?? UUID()
        self.source = source
        self.factory = FakeEngineFactory()
        self.leaseProvider = FakeLeaseProvider()
        self.sourceHolder = FakeSourceHolder()
        self.pipHolder = FakePiPHolder()
        self.resolver = SessionResolverFake()
        self.refusalProbe = RefusalProbeFake()
        self.sleeper = SessionTestSleeper()
        self.callbacks = SessionDismissCounter()
        self.model = PlayerSessionModel(
            item: item,
            source: source,
            resumePolicy: resumePolicy,
            resumeSession: resumeSession,
            context: context,
            autoplayQueue: autoplayQueue,
            presence: callbacks.presencePort
        )
        let resolver = self.resolver
        let refusalProbe = self.refusalProbe
        let sleeper = self.sleeper
        let callbacks = self.callbacks
        var dependencies = PlayerSessionModel.Dependencies(
            engineFactory: factory,
            pipHolder: pipHolder,
            downloadFileLeasing: leaseProvider,
            sourceHolding: sourceHolder,
            modelContainer: self.container,
            onDismissRequested: { callbacks.dismiss() },
            onZapAnnouncement: { callbacks.announce($0) },
            sleep: { duration in try await sleeper.sleep(duration) },
            resolvePlaybackURL: { item, source in try await resolver.resolve(item: item, source: source) },
            refusalProbe: { url in await refusalProbe.verdict(for: url) },
            archive: archive
        )
        dependencies.episodeSegments = episodeSegments
        dependencies.titleResume = titleResume
        dependencies.titleEpisodeResume = titleEpisodeResume
        self.model.attach(dependencies)
        if appear { self.model.handleAppear() }
    }
}

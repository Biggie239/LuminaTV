import AVKit
import Foundation
import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVDownloads
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Film-Fortsetzangebot in der Player-Oberfläche** (B-908 P5e, Plan §29.7 KO-H1–KO-H4, §29.15 A10, J12):
/// Text und VoiceOver nennen ausschließlich die Uhrzeit (de/en), Systemaktionen auf Apple TV (AVKit) und
/// Kapsel (iOS/iPadOS/tvOS-VLC) teilen sich `PlayerOfferTicket`, und ein Sperr-/Katalogwechsel blendet das
/// Angebot synchron aus.
@Suite(.serialized)
@MainActor
struct TitleResumeOfferHostedTests {
    private static func bundle(_ language: String) throws -> Bundle {
        let url = try #require(Bundle.main.url(forResource: language, withExtension: "lproj"))
        return try #require(Bundle(url: url))
    }

    // MARK: - KO-H1: Text und VoiceOver (J12)

    @Test func koH1AngebotTextUndVoiceOverNennenNurDieUhrzeitInBeidenSprachen() throws {
        let de = try Self.bundle("de")
        let en = try Self.bundle("en")
        let forty = SkipOfferPresentation.resumeAt(seconds: 2_400)
        #expect(!forty.showsCountdown)
        #expect(forty.titleString(in: de) == "Bei 40:00 fortsetzen")
        #expect(forty.spokenString(in: de) == "Bei 40:00 fortsetzen")
        #expect(forty.announcement(remaining: 0, in: de) == "Bei 40:00 fortsetzen")
        #expect(forty.titleString(in: en) == "Resume at 40:00")
        #expect(forty.spokenString(in: en) == "Resume at 40:00")
        #expect(forty.announcement(remaining: 0, in: en) == "Resume at 40:00")

        let overHour = SkipOfferPresentation.resumeAt(seconds: 3_930)
        #expect(overHour.titleString(in: de) == "Bei 1:05:30 fortsetzen")
        #expect(overHour.titleString(in: en) == "Resume at 1:05:30")
    }

    // MARK: - KO-H2: Systemaktionen (Apple TV AVKit) und Ansage-Tor

    @Test func koH2SystemaktionenUndAnsageTorTragenDasFilmAngebotMitTicketIsolation() throws {
        let de = try Self.bundle("de")
        let ticket1 = PlayerOfferTicket.titleResume(TitleResumeOfferTicket(serial: 1))
        let ticket2 = PlayerOfferTicket.titleResume(TitleResumeOfferTicket(serial: 2))
        let presentation = SkipOfferPresentation.resumeAt(seconds: 2_400)
        let list1 = SkipOfferSystemActionList(ticket: ticket1, presentation: presentation, in: de)
        let list2 = SkipOfferSystemActionList(ticket: ticket2, presentation: presentation, in: de)

        #expect(list1.actions.count == 1)
        #expect(list1.actions[0].role == .resumeTitle)
        #expect(list1.actions[0].titleText == "Bei 40:00 fortsetzen")
        #expect(list1.actions[0].spokenText == "Bei 40:00 fortsetzen")
        #expect(list1 != list2, "neues Ticket erzwingt frische Systemaktionen")

        var gate = SkipOfferAnnouncementGate<PlayerOfferTicket>()
        #expect(gate.shouldAnnounce(ticket: ticket1, isFree: false) == false, "verdeckt: keine Ansage")
        #expect(gate.shouldAnnounce(ticket: ticket1, isFree: true) == true, "frei: genau eine Ansage")
        #expect(gate.shouldAnnounce(ticket: ticket1, isFree: true) == false, "keine zweite Ansage für dasselbe Ticket")
        #expect(gate.shouldAnnounce(ticket: ticket2, isFree: true) == true, "neues Ticket: wieder eine Ansage")
    }

    // MARK: - KO-H3 & KO-H4: Synchrones Verschwinden bei Sperrwechsel und A10-Isolation

    @Test func koH3SperreBeiSichtbaremAngebotBlendetTextUndVoiceOverSynchronAus() async throws {
        let source = SourceSnapshot(id: UUID(), kind: .m3uURL, displayName: "Prüf-Film", credentialRef: nil, createdAt: Date())
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let foreignSnap = try await seedProgress(streamID: "b", sourceID: source.id, position: 2_400, duration: 6_000, in: container)
        let ownSnap = try await seedProgress(streamID: "a", sourceID: source.id, position: 300, duration: 7_500, in: container)
        let reading = TitleStandReading(title: .foreign(foreignSnap), ownSnapshot: ownSnap)

        @MainActor final class RevisionBox { var value = 1 }
        let revision = RevisionBox()
        let access = TitleResumeAccess(
            ticket: { entry in
                TitleResumeAccess.Ticket(
                    stamp: TitleDeckStamp(entry: entry, revision: revision.value, catalogEpoch: 0, gateGeneration: 0),
                    locks: .off
                )
            },
            read: { _, _, _ in reading }
        )

        let engine = HostStubEngine(duration: 7_500)
        let filmItem = PlayableItem(
            streamID: "a", title: "Film", kind: .vod, streamURL: "https://example.invalid/film.mp4", sourceID: source.id
        )
        let session = try makeSession(
            item: filmItem, source: source, container: container, engine: engine, titleResume: access
        )
        let run = Task { @MainActor in await session.resolveAndLoad(isAutoplayEnabled: false) }
        try await waitUntil { session.engine != nil }
        engine.emit(.playing)
        try await waitUntil { session.presentedTitleResumeOffer != nil }

        let capsule = try #require(PlayerScreenContent.currentPlayerOffer(session, route: .capsule))
        let system = try #require(PlayerScreenContent.currentPlayerOffer(session, route: .systemActions))
        #expect(capsule.presentation == .resumeAt(seconds: 2_400))
        #expect(system.presentation == .resumeAt(seconds: 2_400))

        // Sperrwechsel: beide Routen (Text, VoiceOver, Systemaktion) verschwinden synchron, noch vor revalidate.
        revision.value += 1
        #expect(PlayerScreenContent.currentPlayerOffer(session, route: .capsule) == nil)
        #expect(PlayerScreenContent.currentPlayerOffer(session, route: .systemActions) == nil)
        if case .titleResume(let ticket) = capsule.ticket {
            #expect(session.acceptTitleResumeOffer(ticket) == false)
        }
        #expect(engine.seekCalls == [300])
        engine.finish()
        await run.value
    }

    @Test func koH4VeralteteMeldungVonABeruehrtBNichtA10() {
        let ticketA = PlayerOfferTicket.titleResume(TitleResumeOfferTicket(serial: 1))
        let ticketB = PlayerOfferTicket.titleResume(TitleResumeOfferTicket(serial: 2))
        let presentation = SkipOfferPresentation.resumeAt(seconds: 2_400)
        var machine = SkipOfferCountdownMachine<PlayerOfferTicket>()

        let liveB = SkipOfferLive(ticket: ticketB, presentation: presentation, isPlaying: true, storedCovered: false)
        let stageA = SkipOfferStage(ticket: ticketA, presentation: presentation, isCovered: false, isPlaying: true)
        let stageB = SkipOfferStage(ticket: ticketB, presentation: presentation, isCovered: false, isPlaying: true)

        // Meldung von A gegen live B: komplett verworfen, keine Ansage.
        #expect(machine.observe(stageA, live: liveB, now: .zero).isEmpty)
        // Meldung von B: erzeugt genau die eine Ansage für B.
        #expect(machine.observe(stageB, live: liveB, now: .zero) == [.announce(presentation, remaining: AutoplayCountdownState.defaultDuration)])
        // Nachzügler von A nach B: verworfen, berührt B nicht.
        #expect(machine.observe(stageA, live: liveB, now: .seconds(1)).isEmpty)
    }

    // MARK: - KO-H5 & KO-H6: PiP synchron & Lese-Tor bei pausiertem Film

    @Test func koH5PiPEintrittAmCoordinatorEntwertetSynchronUndAlterCoordinatorBeruehrtNeuesAngebotNicht() async throws {
        let live1 = try await startOfferedFilm(usesGate: false)
        let offer1 = try #require(live1.session.presentedTitleResumeOffer)

        let avEngine = AVKitPlaybackEngine()
        let holder = PiPPlaybackHolder()
        let controller = AVPlayerViewController()
        let tracker1 = PiPCallbackTracker()
        let coord1 = makeCoordinator(
            avEngine: avEngine, live: live1, holder: holder, controller: controller, tracker: tracker1
        )

        // Produktiver PiP-Eintritt (Coordinator → PlayerPlaybackSurface.applyAVKitPiPChange → session.notePiPActive):
        // wirkt synchron im selben Zug, vor jedem Renderdurchlauf und bevor `isPiPActive` wechselt.
        coord1.playerViewControllerDidStartPictureInPicture(controller)
        #expect(tracker1.calls == [true] && tracker1.resetBarCount == 1 && tracker1.sawOfferNilBeforeStateSet)
        #expect(live1.session.activeTitleResumeOffer == nil && live1.session.presentedTitleResumeOffer == nil)
        #expect(live1.session.acceptTitleResumeOffer(offer1.ticket) == false)
        #expect(live1.engine.seekCalls == [300])

        // Abbau von coord1 und Übergabe an coord2: ein später Rückruf von coord1 erreicht weder den alten Callback noch das neue Angebot.
        AVPlayerViewControllerRepresentable.dismantleUIViewController(controller, coordinator: coord1)
        let live2 = try await startOfferedFilm(usesGate: false)
        let offer2 = try #require(live2.session.presentedTitleResumeOffer)
        let tracker2 = PiPCallbackTracker()
        _ = makeCoordinator(
            avEngine: avEngine, live: live2, holder: holder, controller: controller, tracker: tracker2
        )

        let oldCallsBefore = tracker1.calls.count
        coord1.playerViewControllerDidStartPictureInPicture(controller)
        #expect(tracker1.calls.count == oldCallsBefore, "abgebauter Coordinator meldet nichts mehr an alten Callback")
        #expect(tracker2.calls.isEmpty)
        #expect(live2.session.activeTitleResumeOffer == offer2)
        #expect(live2.session.acceptTitleResumeOffer(offer2.ticket) == true)
        #expect(live2.engine.seekCalls == [300, 2_400])

        avEngine.teardown()
        live1.engine.finish(); live2.engine.finish()
        await live1.run.value; await live2.run.value
    }

    @Test func koH6TorwechselBeiPausiertemFilmRaeumtGerenderteDarstellungUndAltesTicketKehrtNieZurueck() async throws {
        let previous = TitleGroupingReadGate.debugOverride
        defer { TitleGroupingReadGate.setDebugOverride(previous) }
        TitleGroupingReadGate.setDebugOverride(true)

        let live = try await startOfferedFilm(usesGate: true)
        live.engine.emit(.paused)
        try await waitUntil { live.session.playbackState == .paused }
        let oldOffer = try #require(live.session.presentedTitleResumeOffer)

        let probe = GateRenderProbe()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UIHostingController(rootView: GateObservedOfferView(session: live.session, probe: probe))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        try await waitUntil {
            probe.capsule == .resumeAt(seconds: 2_400) && probe.system == .resumeAt(seconds: 2_400) && probe.rendersButton
        }
        #expect(probe.rendersButton)

        // Reales Lese-Tor schließen (ohne Wiedergabe- oder Katalogereignis): echte Angebotsfläche & Systemaktion verschwinden.
        TitleGroupingReadGate.setDebugOverride(false)
        try await waitUntil {
            probe.capsule == nil && probe.system == nil && !probe.rendersButton && live.session.presentedTitleResumeOffer == nil
        }
        #expect(probe.capsule == nil && probe.system == nil && !probe.rendersButton)

        // Wiederöffnen des Tors bringt das alte Ticket nie zurück.
        TitleGroupingReadGate.setDebugOverride(true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(probe.capsule == nil && probe.system == nil && !probe.rendersButton)
        #expect(live.session.presentedTitleResumeOffer == nil)
        #expect(live.session.acceptTitleResumeOffer(oldOffer.ticket) == false)

        live.engine.finish()
        await live.run.value
    }
}

private extension TitleResumeOfferHostedTests {
    struct LiveOfferedFilm {
        let source: SourceSnapshot
        let item: PlayableItem
        let engine: HostStubEngine
        let session: PlayerSessionModel
        let run: Task<Void, Never>
    }

    func startOfferedFilm(usesGate: Bool) async throws -> LiveOfferedFilm {
        let source = SourceSnapshot(id: UUID(), kind: .m3uURL, displayName: "Prüf-Film", credentialRef: nil, createdAt: Date())
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let foreignSnap = try await seedProgress(streamID: "b", sourceID: source.id, position: 2_400, duration: 6_000, in: container)
        let ownSnap = try await seedProgress(streamID: "a", sourceID: source.id, position: 300, duration: 7_500, in: container)
        let reading = TitleStandReading(title: .foreign(foreignSnap), ownSnapshot: ownSnap)
        let access = TitleResumeAccess(
            ticket: { entry in
                if usesGate {
                    let gate = TitleGroupingReadGate.snapshot
                    guard gate.isOpen else { return nil }
                    return TitleResumeAccess.Ticket(
                        stamp: TitleDeckStamp(entry: entry, revision: 1, catalogEpoch: 0, gateGeneration: gate.generation),
                        locks: .off
                    )
                }
                return TitleResumeAccess.Ticket(
                    stamp: TitleDeckStamp(entry: entry, revision: 1, catalogEpoch: 0, gateGeneration: 0), locks: .off
                )
            },
            read: { _, _, _ in reading }
        )
        let engine = HostStubEngine(duration: 7_500)
        let item = PlayableItem(
            streamID: "a", title: "Film", kind: .vod, streamURL: "https://example.invalid/film.mp4", sourceID: source.id
        )
        let session = try makeSession(item: item, source: source, container: container, engine: engine, titleResume: access)
        let run = Task { @MainActor in await session.resolveAndLoad(isAutoplayEnabled: false) }
        try await waitUntil { session.engine != nil }
        engine.emit(.playing)
        try await waitUntil { session.presentedTitleResumeOffer != nil }
        return LiveOfferedFilm(source: source, item: item, engine: engine, session: session, run: run)
    }

    func makeCoordinator(
        avEngine: AVKitPlaybackEngine, live: LiveOfferedFilm,
        holder: PiPPlaybackHolder, controller: AVPlayerViewController,
        tracker: PiPCallbackTracker
    ) -> AVPlayerViewControllerRepresentable.Coordinator {
        let rep = AVPlayerViewControllerRepresentable(
            engine: avEngine, item: live.item, source: live.source, autoplayQueue: nil, downloadLease: nil,
            holder: holder, existingController: controller, videoGravity: .fit, systemActions: nil,
            onPiPActiveChange: { active in
                tracker.calls.append(active)
                PlayerPlaybackSurface.applyAVKitPiPChange(
                    active: active, current: tracker.isPiPActive,
                    resetBar: { tracker.resetBarCount += 1 },
                    onPiPChange: { live.session.notePiPActive($0) },
                    setState: {
                        tracker.sawOfferNilBeforeStateSet = live.session.activeTitleResumeOffer == nil
                        tracker.isPiPActive = $0
                    }
                )
            },
            onFitFillToggle: {}, onSwipeDismiss: {}
        )
        let coord = rep.makeCoordinator()
        controller.delegate = coord
        return coord
    }

    func seedProgress(
        streamID: String, sourceID: UUID, position: Double, duration: Double, in container: ModelContainer
    ) async throws -> WatchProgressSnapshot {
        let context = ModelContext(container)
        context.insert(WatchProgress(
            streamID: streamID, sourceID: sourceID, kind: .vod,
            positionSeconds: position, durationSeconds: duration, finished: false
        ))
        try context.save()
        return try #require(
            try await WatchProgressRepository.make(modelContainer: container)
                .progress(streamID: streamID, sourceID: sourceID, kind: .vod)
        )
    }

    func makeSession(
        item: PlayableItem, source: SourceSnapshot, container: ModelContainer,
        engine: HostStubEngine, titleResume: TitleResumeAccess
    ) throws -> PlayerSessionModel {
        let session = PlayerSessionModel(
            item: item, source: source, resumePolicy: .automatic,
            resumeSession: nil, context: nil, autoplayQueue: nil,
            presence: PlayerPresencePort(began: {}, ended: {})
        )
        var deps = PlayerSessionModel.Dependencies(
            engineFactory: HostStubEngineFactory(engine: engine),
            pipHolder: HostStubPiPHolder(),
            downloadFileLeasing: HostStubLeasing(),
            sourceHolding: HostStubSourceHolding(),
            modelContainer: container,
            onDismissRequested: {}
        )
        deps.titleResume = titleResume
        session.attach(deps)
        session.handleAppear()
        return session
    }

    func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

@MainActor
private final class HostStubEngine: PlaybackEngine {
    let engineKind = EngineRouter.EngineKind.vlc
    let allowsPiP = false
    private(set) var state: PlaybackState = .idle
    var playbackTime: PlaybackTime?
    private(set) var videoGravity: VideoGravity = .fit
    var seekCalls: [TimeInterval] = []
    private let continuation: AsyncStream<PlaybackState>.Continuation
    let statePublisher: AsyncStream<PlaybackState>

    init(duration: Double) {
        self.playbackTime = PlaybackTime(position: 0, duration: duration)
        let (stream, cont) = AsyncStream<PlaybackState>.makeStream()
        self.statePublisher = stream
        self.continuation = cont
    }

    func emit(_ newState: PlaybackState) {
        state = newState
        continuation.yield(newState)
    }

    func finish() { continuation.finish() }
    func load(_ item: MediaItem) {}
    func play() {}
    func pause() {}
    func seek(to seconds: TimeInterval) { seekCalls.append(seconds) }
    func setAudioTrack(_ id: AudioTrackID) {}
    func setSubtitleTrack(_ id: SubtitleTrackID?) {}
    func setVideoGravity(_ gravity: VideoGravity) { videoGravity = gravity }
    func teardown() { continuation.finish() }
}

private struct HostStubEngineFactory: PlaybackEngineFactory {
    let engine: HostStubEngine
    @MainActor func engineKind(for media: MediaItem) -> EngineRouter.EngineKind { .vlc }
    @MainActor func makeEngine(for item: MediaItem) -> any PlaybackEngine { engine }
    @MainActor func makeFallbackEngine(for item: MediaItem, excluding failed: EngineRouter.EngineKind) -> (any PlaybackEngine)? { nil }
}

@MainActor
private final class HostStubPiPHolder: PiPHandoffHolding {
    func detachForPiP(engine: any PlaybackEngine, container: ModelContainer) -> Bool { false }
    func release(engine: any PlaybackEngine) {}
    func isHolding(_ engine: any PlaybackEngine) -> Bool { false }
    func terminateHeld(engine: any PlaybackEngine) {}
}

private struct HostStubLeasing: PlaybackFileLeasing {
    func acquirePlaybackLease(_ downloadID: UUID) async -> DownloadLeaseOutcome { .unavailable }
    func releasePlaybackLease(_ downloadID: UUID) async {}
}

@MainActor
private final class PiPCallbackTracker {
    var calls: [Bool] = []
    var isPiPActive = false
    var resetBarCount = 0
    var sawOfferNilBeforeStateSet = false
}

@MainActor
private final class GateRenderProbe {
    var capsule: SkipOfferPresentation?
    var system: SkipOfferPresentation?
    var rendersButton = false
}

private struct GateObservedOfferView: View {
    let session: PlayerSessionModel
    let probe: GateRenderProbe
    @AppStorage(TitleGroupingReadGate.debugKey) private var observedDebugGate: Bool?
    @FocusState private var focus: SkipOfferFocusTarget?

    var body: some View {
        renderedOffer()
            .modifier(TitleResumeGateObserver { session.revalidateTitleResumeOffer() })
    }

    private func renderedOffer() -> some View {
        _ = observedDebugGate
        let capsuleOffer = PlayerScreenContent.currentPlayerOffer(session, route: .capsule)
        let systemOffer = PlayerScreenContent.currentPlayerOffer(session, route: .systemActions)
        record(capsule: capsuleOffer?.presentation, system: systemOffer?.presentation)
        return renderLayer(capsuleOffer: capsuleOffer)
    }

    @ViewBuilder
    private func renderLayer(
        capsuleOffer: (ticket: PlayerOfferTicket, presentation: SkipOfferPresentation)?
    ) -> some View {
        if let active = capsuleOffer {
            SkipOfferButton(
                stage: SkipOfferStage(
                    ticket: active.ticket, presentation: active.presentation, isCovered: false, isPlaying: false
                ),
                live: { PlayerScreenContent.liveSkipOffer(session, route: .capsule, storedCovered: false) },
                focus: $focus,
                controlsVisible: false,
                onSkip: { _ in },
                onCancelCountdown: { _ in },
                onPlayNext: { _ in },
                onResumeTitle: { session.acceptTitleResumeOffer($0) }
            )
        } else {
            Color.clear
        }
    }

    private func record(capsule: SkipOfferPresentation?, system: SkipOfferPresentation?) {
        probe.capsule = capsule
        probe.system = system
        probe.rendersButton = capsule != nil
    }
}

private struct HostStubSourceHolding: PlaybackSourceHolding {
    func beginPlaybackHold(sourceID: UUID, permit: PlaybackStartPermit) async -> Bool { true }
    func endPlaybackHold(sourceID: UUID) async {}
    func playbackStartAssessment(sourceID: UUID, permit: PlaybackStartPermit) async -> PlaybackStartAssessment {
        PlaybackStartAssessment(limit: .unknown, ownHoldCount: 0, transfer: nil)
    }
}
#endif

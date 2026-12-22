import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// B-907 PR 3: Die Sitzung wartet nie auf das Fortschrittsbuch, und der Fortsetzpunkt wird
/// erst nach der Bindungsprüfung bestimmt. Muster: Wartepunkt, Entwertung, Freigabe, keine Wirkung.
@MainActor
@Suite("PlayerSessionModel – erstes Bild mit Bindung: keine Wartepunkte")
struct PlayerSessionBoundStartTests {
    /// Hält die Lese-Naht an und zeichnet auf, dass sie betreten wurde.
    @MainActor
    final class ReadProbe {
        let gate = SessionTestSignal()
        private(set) var entered = 0
        private let answer: TimeInterval?

        init(answer: TimeInterval?) { self.answer = answer }

        func read() async -> TimeInterval? {
            entered += 1
            await gate.wait()
            return answer
        }
    }

    /// Entwerter, die einen am Lesen hängenden Start treffen (T4).
    enum Invalidator: String, CaseIterable, CustomTestStringConvertible, Sendable {
        case lock, switchEpisode, retry, displacement

        var testDescription: String { rawValue }

        @MainActor
        func apply(to session: SegmentSession) async {
            switch self {
            case .lock: session.model.terminateForParentalLock()
            case .switchEpisode: session.model.switchEpisode(to: session.episodeB)
            case .retry: session.model.retryPlayback()
            case .displacement:
                // Erst jetzt hat die Engine eine Zeit: Die Verdrängung friert sie als Fortsetzpunkt ein.
                session.engine.playbackTime = PlayerSessionBoundStartTests.sixHundred
                await session.displace()
            }
        }
    }

    static let sixHundred = PlaybackTime(position: 600, duration: 2_700)
    private static let start = PlaybackTime(position: 0, duration: 2_700)

    /// Das Tor der Kette: Alles, was danach eingereiht wird, schreibt nicht.
    private static func closeChain(of session: SegmentSession) -> SessionTestSignal {
        let gate = SessionTestSignal()
        session.model.segmentRuntime.progressChain.enqueue { await gate.wait() }
        return gate
    }

    // MARK: - T1, T2: die Kette hängt, die Sitzung läuft

    @Test("T1) die Kette hängt am Tor: der Neustart springt auf den Stand aus dem Speicher und der Takt läuft")
    func aRestartJumpsToTheUnsavedStateWhileTheChainIsStuck() async throws {
        let session = try await SegmentSession.start(answer: nil, time: Self.sixHundred)
        await sessionWaitUntil("A spielt") { session.model.progressTask != nil }
        let gate = Self.closeChain(of: session)

        let (second, next) = await session.rebuildAfterSwitch(playing: Self.start, autoplay: false)
        await sessionWaitUntil("Takt nach dem Neustart") { session.model.progressTask != nil }
        #expect(next.seekCalls == [600])
        #expect(session.model.segmentRuntime.progressChain.unsavedResume(for: EpisodeKey(session.episodeA)) == .position(600))

        await gate.open()
        next.finishStateStream()
        await second.value
        await session.run.value
    }

    enum EndKind: String, CaseIterable, CustomTestStringConvertible, Sendable {
        case ended, failed

        var testDescription: String { rawValue }
    }

    @Test("T2) ein gepuffertes Ende oder Scheitern der neuen Engine wird sofort verarbeitet, obwohl die Kette hängt", arguments: EndKind.allCases)
    func aBufferedEndOrFailureIsHandledWhileTheChainIsStuck(kind: EndKind) async throws {
        let session = try await SegmentSession.start(answer: nil, autoplay: true, time: Self.sixHundred)
        await sessionWaitUntil("A spielt") { session.model.progressTask != nil }
        let gate = Self.closeChain(of: session)

        let (second, next) = await session.rebuildAfterSwitch(playing: Self.start, autoplay: true)
        await sessionWaitUntil("Takt nach dem Neustart") { session.model.progressTask != nil }
        switch kind {
        case .ended:
            next.playbackTime = SegmentSession.endTime
            next.emit(.ended)
            await sessionWaitUntil("Autoplay-Countdown trotz hängender Kette") { session.model.autoplayPrompt == session.entryB }
            #expect(session.model.segmentRuntime.progressChain.unsavedResume(for: EpisodeKey(session.episodeA)) == .noResume)
        case .failed:
            next.emit(.failed(.loadFailed("Test")))
            await sessionWaitUntil("Fehlerphase trotz hängender Kette") {
                if case .failed = session.model.phase { return true }
                return false
            }
        }

        await gate.open()
        next.finishStateStream()
        await second.value
        await session.run.value
    }

    @Test("T2) dasselbe bei einer anderen Folge: B nach A, Ende von B mit hängender Kette")
    func theEndOfAnotherEpisodeIsHandledWhileTheChainIsStuck() async throws {
        let session = try await SegmentSession.start(answer: nil, autoplay: true, time: Self.sixHundred, threeEpisodes: true)
        await sessionWaitUntil("A spielt") { session.model.progressTask != nil }
        let gate = Self.closeChain(of: session)

        session.model.switchEpisode(to: session.episodeB)
        let (second, next) = await session.rebuildAfterSwitch(playing: Self.start, autoplay: true)
        await sessionWaitUntil("Takt für B") { session.model.progressTask != nil }
        next.playbackTime = SegmentSession.endTime
        next.emit(.ended)
        await sessionWaitUntil("Countdown für C trotz hängender Kette") { session.model.autoplayPrompt == session.entryC }
        #expect(session.model.segmentRuntime.progressChain.unsavedResume(for: EpisodeKey(session.episodeB)) == .noResume)

        await gate.open()
        next.finishStateStream()
        await second.value
        await session.run.value
    }

    // MARK: - T3: Verdrängung bei hängender Kette

    @Test("T3) die Kette hängt, dann .playing, dann eine Verdrängung: der Stand bleibt bis „Hier weiterschauen“")
    func aDisplacementKeepsItsResumeUntilTheUserResumesHere() async throws {
        let session = try await SegmentSession.start(answer: nil, time: Self.sixHundred, play: false)
        let gate = Self.closeChain(of: session)
        session.engine.emit(.playing)
        await sessionWaitUntil("Takt ohne Warten auf die Kette") { session.model.progressTask != nil }

        await session.displace()
        #expect(session.model.displacedResume?.position == 600)
        await sessionDrain()
        #expect(session.model.displacedResume?.position == 600)

        session.model.resumeHereAfterDisplacement()
        let (second, next) = await session.rebuildAfterSwitch(playing: Self.start, autoplay: false)
        await sessionWaitUntil("Takt nach „Hier weiterschauen“") { session.model.progressTask != nil }
        #expect(next.seekCalls == [600])
        #expect(session.model.displacedResume == nil)

        await gate.open()
        next.finishStateStream()
        await second.value
        await session.run.value
    }

    // MARK: - T4: ein am Lesen hängender Start, den eine Entwertung trifft

    /// B-931: auch ohne Zugang — das ersetzt den Vertrag der früheren ungebundenen Reaktivierung
    /// (`PlayerSessionRunGateTests.aSupersededReactivationIsNotHandedOver`).
    @Test(
        "T4) die Lese-Naht hängt, dann eine Entwertung: kein Sprung, kein Takt, kein reactivate, displacedResume unberührt",
        arguments: Invalidator.allCases, [true, false]
    )
    func anInvalidatedStartHangingOnTheReadDoesNothing(invalidator: Invalidator, withAccess: Bool) async throws {
        let session = try await SegmentSession.start(withAccess: withAccess, answer: nil, time: nil, play: false)
        // Ein „gesehen“-Eintrag: Ein `reactivate` würde ihn aufheben und wäre sichtbar.
        await EpisodeProgressLedger.markFinished(
            session.episodeA, sourceID: try #require(session.episodeA.sourceID), container: session.harness.container
        )
        let probe = ReadProbe(answer: 500)
        session.model.segmentRuntime.savedResumeReader = { _ in await probe.read() }
        session.engine.emit(.playing)
        await sessionWaitUntil("der Start liest") { probe.entered == 1 }

        await invalidator.apply(to: session)
        // Während des Lesens gibt es keine Speicherfreigabe — auch die Verdrängung friert keinen
        // vorläufigen Messwert (600 s) ein und schreibt keinen.
        let hadFrozen = session.model.displacedResume != nil
        await probe.gate.open()
        await sessionDrain()
        await session.model.segmentRuntime.progressChain.flush()

        #expect(session.engine.seekCalls.isEmpty)
        #expect(session.model.progressTask == nil)
        #expect(await session.provider.calls.isEmpty)
        // „Gesehen“ bleibt für alle Entwerter: kein `reactivate` des verworfenen Starts, und die Verdrängung
        // schreibt ohne Speicherfreigabe nichts.
        #expect(try session.finishedStreamIDs() == ["ep-a"])
        #expect(!hadFrozen)
        #expect(session.model.displacedResume == nil)
        session.engine.finishStateStream()
        await session.run.value
    }

    @Test("R7) ein verspäteter Start von A löscht den Countdown der neueren Folge B nicht")
    func aLateStartOfTheOldEpisodeKeepsTheCountdownOfTheNewOne() async throws {
        let session = try await SegmentSession.start(
            answer: nil, autoplay: true, time: nil, play: false, threeEpisodes: true
        )
        let probe = ReadProbe(answer: nil)
        session.model.segmentRuntime.savedResumeReader = { _ in await probe.read() }
        session.engine.emit(.playing)
        await sessionWaitUntil("A liest") { probe.entered == 1 }
        // Nur A hängt am Lesen; B liest ohne Warten.
        session.model.segmentRuntime.savedResumeReader = { _ in nil }

        session.model.switchEpisode(to: session.episodeB)
        let (second, engineB) = await session.rebuildAfterSwitch(playing: Self.start, autoplay: true)
        await sessionWaitUntil("B spielt") { session.model.progressTask != nil }
        engineB.playbackTime = SegmentSession.endTime
        engineB.emit(.ended)
        await sessionWaitUntil("Countdown zu C") { session.model.autoplayPrompt == session.entryC }

        await probe.gate.open()
        await sessionDrain()
        #expect(session.model.autoplayPrompt == session.entryC)
        #expect(session.engine.seekCalls.isEmpty)
        engineB.finishStateStream()
        await second.value
        await session.run.value
    }

    @Test("ohne Eintrag im Speicher entscheidet die Datenbank; ein Stand, der das Lesen überholt, gilt statt des Gelesenen")
    func aStateThatOvertakesTheReadWinsOverTheReadValue() async throws {
        let session = try await SegmentSession.start(answer: nil, time: nil, play: false)
        let probe = ReadProbe(answer: 100)
        session.model.segmentRuntime.savedResumeReader = { _ in await probe.read() }
        session.engine.emit(.playing)
        await sessionWaitUntil("der Start liest") { probe.entered == 1 }

        // Während des Lesens kommt ein neuerer Stand in die Kette.
        let ledger = try #require(session.model.segmentRuntime.attempt?.ledger)
        ledger.record(Self.sixHundred)
        await probe.gate.open()
        await sessionWaitUntil("Sprung auf den neueren Stand") { session.engine.seekCalls == [600] }
        #expect(session.model.progressTask != nil)
        session.engine.finishStateStream()
        await session.run.value
    }

    @Test("ohne Eintrag im Speicher springt der Start auf den gelesenen Stand")
    func withoutAnEntryTheStoredValueDecides() async throws {
        let session = try await SegmentSession.start(answer: nil, time: nil, play: false)
        session.model.segmentRuntime.savedResumeReader = { _ in 420 }
        session.engine.emit(.playing)
        await sessionWaitUntil("Sprung auf den gelesenen Stand") { session.engine.seekCalls == [420] }
        session.engine.finishStateStream()
        await session.run.value
    }

    // MARK: - T5: kein Warten auf das Buch in der Sitzung

    @Test("T5) in der Sitzung gibt es außerhalb von Kette und Buch kein flush()")
    func theSessionNeverFlushes() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/IPTVPlayerSession")
        let files = try FileManager.default.contentsOfDirectory(atPath: sources.path)
            .filter { $0.hasSuffix(".swift") }
        #expect(files.contains("EpisodeProgressChain.swift"), "Quellordner nicht gefunden: \(sources.path)")
        let allowed: Set<String> = ["EpisodeProgressChain.swift", "EpisodeProgressLedger.swift"]
        for file in files where !allowed.contains(file) {
            let text = try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8)
            #expect(!text.contains(".flush()"), "\(file) wartet auf das Fortschrittsbuch")
        }
    }
}

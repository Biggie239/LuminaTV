import Foundation
import Observation
import Synchronization
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// Merkt, ob die Beobachtung einer Eigenschaft ausgelöst hat; `onChange` läuft nicht im Hauptakteur.
private final class ChangeFlag: Sendable {
    private let state = Mutex(false)
    var fired: Bool { state.withLock { $0 } }
    func fire() { state.withLock { $0 = true } }
}

/// B-898 R9-7 (PR A): Der Lesezugang für die geprüften Abschnitte (`episodeSegmentMarks`). Die Marken gelten nur für
/// die laufende, freigegebene, nicht abgedeckte Folge mit bekannter Dauer; jede Aufräumstelle des Angebots räumt sie
/// mit, und der Setzer leitet sie an der Schreibstelle aus der aktuellen Arbeit ab.
@MainActor
@Suite("PlayerSessionModel – Abschnittsmarken: Lesezugang für die Markierung")
struct PlayerSessionSegmentMarksTests {
    private static let duration: TimeInterval = 2_700
    private static let introA = SegmentSession.intro
    /// Folge B hat ein anderes Intro als Folge A; die Marken beider sind unterscheidbar.
    private static let introB = EpisodeSegments(intro: SkipSegment(kind: .intro, start: 20, end: 100))
    private static let marksA = EpisodeSegmentMarks(segments: introA, duration: duration)
    private static let marksB = EpisodeSegmentMarks(segments: introB, duration: duration)

    private func waitForMarks(_ expected: EpisodeSegmentMarks, _ session: SegmentSession) async {
        await sessionWaitUntil("Marken \(expected.marks.count)") { session.model.episodeSegmentMarks == expected }
    }

    /// Wartet, bis die Arbeit ihre Abschnitte eingebaut hat (Antwort angekommen und ausgewertet).
    private func waitForInstalledWork(_ session: SegmentSession) async {
        await sessionWaitUntil("Abschnitte eingebaut") {
            session.model.segmentRuntime.attempt?.work?.offerState != nil
        }
    }

    /// Meldet, ob sich `episodeSegmentMarks` seit der Registrierung geändert hat.
    private func watchMarks(_ model: PlayerSessionModel) -> ChangeFlag {
        let flag = ChangeFlag()
        withObservationTracking { _ = model.episodeSegmentMarks } onChange: { flag.fire() }
        return flag
    }

    // MARK: - Lieferung, Dauer

    @Test("Marken nach der Lieferung: dieselben Anteile wie die Normierung")
    func marksAppearAfterDelivery() async throws {
        let session = try await SegmentSession.start(answer: Self.introA)
        await waitForMarks(Self.marksA, session)
        #expect(!session.model.episodeSegmentMarks.isEmpty)
        await session.finish()
    }

    @Test("Zeile 1) ohne Antwort, ohne Daten oder Fehler: leer")
    func noDataMeansEmpty() async throws {
        let session = try await SegmentSession.start(answer: nil)
        await session.waitForRequests(1)
        await sessionDrain()
        #expect(session.model.episodeSegmentMarks == .none)
        await session.finish()
    }

    @Test("Daten noch unterwegs: leer, danach da")
    func marksComeOnlyWithTheAnswer() async throws {
        let session = try await SegmentSession.start(answer: Self.introA, gated: true)
        await session.waitForRequests(1)
        #expect(session.model.episodeSegmentMarks == .none)
        let gate = try #require(session.gate)
        await gate.open()
        await waitForMarks(Self.marksA, session)
        await session.finish()
    }

    @Test("F1) bekannte Dauer, dann fehlende Dauer (leer), dann andere bekannte Dauer (neu normiert)")
    func durationMissingEmptiesAndANewDurationRenormalises() async throws {
        let session = try await SegmentSession.start(answer: Self.introA)
        await waitForMarks(Self.marksA, session)

        session.engine.playbackTime = PlaybackTime(position: 25, duration: nil)
        await session.tick()
        #expect(session.model.episodeSegmentMarks == .none)
        // Die Rohabschnitte bleiben im Automaten: nur die Veröffentlichung ist leer.
        #expect(session.model.segmentRuntime.attempt?.work?.offerState?.segments == Self.introA)

        session.engine.playbackTime = PlaybackTime(position: 30, duration: 3_000)
        await session.tick()
        #expect(session.model.episodeSegmentMarks == EpisodeSegmentMarks(segments: Self.introA, duration: 3_000))
        #expect(session.model.episodeSegmentMarks != Self.marksA)
        await session.finish()
    }

    @Test("Dauer bei der ersten Auswertung unbekannt: leer; im nächsten Takt mit bekannter Dauer da")
    func firstEvaluationWithoutDurationIsEmptyThenArrives() async throws {
        let session = try await SegmentSession.start(
            answer: Self.introA, time: PlaybackTime(position: 20, duration: nil)
        )
        await waitForInstalledWork(session)
        #expect(session.model.episodeSegmentMarks == .none)

        session.engine.playbackTime = PlaybackTime(position: 21, duration: Self.duration)
        await session.tick()
        #expect(session.model.episodeSegmentMarks == Self.marksA)
        await session.finish()
    }

    @Test("F4) Dauer an der Rundungsgrenze 2700,499 und 2700,501: keine neue Veröffentlichung")
    func durationJitterAtTheRoundingBoundaryPublishesNothing() async throws {
        let session = try await SegmentSession.start(
            answer: Self.introA, time: PlaybackTime(position: 20, duration: 2_700.499)
        )
        let first = EpisodeSegmentMarks(segments: Self.introA, duration: 2_700.499)
        await waitForMarks(first, session)

        let flag = watchMarks(session.model)
        session.engine.playbackTime = PlaybackTime(position: 21, duration: 2_700.501)
        await session.tick()
        #expect(session.model.episodeSegmentMarks == first)
        #expect(!flag.fired, "ein Zittern der Dauer an der Rundungsgrenze veröffentlicht nichts")
        await session.finish()
    }

    @Test("F7) ein reiner Positionswechsel bei gleichen Marken und gleicher Dauer veröffentlicht keinen Markenwert")
    func aPositionChangeAloneDoesNotPublishMarks() async throws {
        let session = try await SegmentSession.start(answer: Self.introA)
        await waitForMarks(Self.marksA, session)
        let flag = watchMarks(session.model)

        for position in [22.0, 40, 66, 80, 120] {
            session.engine.playbackTime = PlaybackTime(position: position, duration: Self.duration)
            await session.tick()
        }
        #expect(session.model.episodeSegmentMarks == Self.marksA)
        #expect(!flag.fired)
        await session.finish()
    }

    // MARK: - Jugendschutz (Grenzliste Zeilen 2, 3, 6)

    @Test("Zeile 2) Abdeckung leert sofort; Zeile 3) Freigabe bringt sie zurück, zweite Anfrage ohne Referenz")
    func coverClearsAndReleaseRestoresFromTheStoreOnly() async throws {
        let session = try await SegmentSession.start(answer: Self.introA)
        await waitForMarks(Self.marksA, session)
        #expect(await session.provider.calls[0].request.reference != nil)

        session.model.applyParentalCover(true)
        #expect(session.model.episodeSegmentMarks == .none, "synchron mit der Abdeckung")

        session.model.applyParentalCover(false)
        await session.waitForRequests(2)
        await waitForMarks(Self.marksA, session)
        #expect(await session.provider.calls[1].request.reference == nil, "Wiederaufnahme liest nur den Speicher")
        await session.finish()
    }

    @Test("Zeile 4) Erststart abgedeckt: nie Marken; Freigabe startet mit Referenz (Netzberechtigung bleibt)")
    func coveredFirstStartHasNoMarksUntilReleaseWithReference() async throws {
        let session = try await SegmentSession.start(answer: Self.introA, play: false)
        session.model.applyParentalCover(true)
        session.engine.emit(.playing)
        await sessionDrain()
        #expect(await session.provider.calls.isEmpty)
        #expect(session.model.episodeSegmentMarks == .none)

        session.model.applyParentalCover(false)
        await session.waitForRequests(1)
        #expect(await session.provider.calls[0].request.reference != nil, "die Netzberechtigung bleibt erhalten")
        await waitForMarks(Self.marksA, session)
        await session.finish()
    }

    @Test("Zeile 6) Antwort unterwegs, Abdeckung kommt, Antwort trifft ein: nichts")
    func answerInFlightThenCoverSetsNothing() async throws {
        let session = try await SegmentSession.start(answer: Self.introA, gated: true)
        await session.waitForRequests(1)
        session.model.applyParentalCover(true)
        let gate = try #require(session.gate)
        await gate.open()
        await sessionWaitUntil("Antwort ist da") { await session.provider.permitValidAtResponse.count == 1 }
        await sessionDrain()
        #expect(session.model.episodeSegmentMarks == .none)
        #expect(session.model.segmentRuntime.attempt?.work?.offerState == nil)
        await session.finish()
    }

    // MARK: - Aufräumstellen (Grenzliste Zeilen 5, 7, 10)

    @Test("Zeilen 4, 5, 10) jeder Entwerter (Sperre, Wechsel, Retry, neuer Versuch, Verdrängung, Schließen) leert",
          arguments: PlayerSessionSegmentsBindingTests.Invalidator.allCases)
    func everyInvalidatorClearsTheMarks(invalidator: PlayerSessionSegmentsBindingTests.Invalidator) async throws {
        let session = try await SegmentSession.start(answer: Self.introA)
        await waitForMarks(Self.marksA, session)

        invalidator.apply(to: session)
        #expect(session.model.episodeSegmentMarks == .none, "noch im selben Schritt, nicht erst im nächsten Takt")
        await session.finish()
    }

    @Test("Zeile 7) die Übergabe an Bild-in-Bild leert die Marken und wird tatsächlich angenommen")
    func pipHandoverClearsTheMarks() async throws {
        let session = try await SegmentSession.start(answer: Self.introA)
        await waitForMarks(Self.marksA, session)
        session.model.handleDisappear(isPiPActive: true)
        #expect(session.model.episodeSegmentMarks == .none)
        #expect(session.harness.pipHolder.detachCalls == 1, "die Übergabe wurde angenommen")
        #expect(session.engine.teardownCount == 0, "die Engine bleibt für das Fenster am Leben")
        await session.finish()
    }

    @Test("Zeile 7) Restore aus Bild-in-Bild: Marke aus dem Speicher, keine Netzreferenz")
    func pipRestoreShowsTheStoredMarkWithoutAReference() async throws {
        let restored = try await RestoredSegmentSession.start(answer: Self.introA)
        await sessionWaitUntil("Marken aus dem Speicher") {
            restored.model.episodeSegmentMarks == Self.marksA
        }
        let calls = await restored.provider.calls
        #expect(calls.count == 1)
        #expect(calls[0].request.reference == nil, "nur der Speicher, nie das Netz")
        await restored.finish()
    }

    @Test("natürliches Ende leert; erneutes Abspielen bringt sie zurück")
    func naturalEndClearsAndReplayRestores() async throws {
        let session = try await SegmentSession.start(answer: Self.introA)
        await waitForMarks(Self.marksA, session)

        session.engine.playbackTime = SegmentSession.endTime
        session.engine.emit(.ended)
        await sessionWaitUntil("Marken weg am Ende") { session.model.episodeSegmentMarks == .none }

        session.engine.playbackTime = PlaybackTime(position: 20, duration: Self.duration)
        session.engine.emit(.playing)
        await waitForMarks(Self.marksA, session)
        await session.finish()
    }

    // MARK: - Ersetzte Arbeit (F2)

    @Test("Zeile 5) angehaltene Antwort der alten Folge nach dem Wechsel setzt nichts; die neue hat eigene Marken")
    func lateAnswerOfTheOldEpisodeSetsNothing() async throws {
        let session = try await SegmentSession.start(answer: Self.introA, gated: true)
        await session.provider.setAnswer(Self.introB, forStream: "ep-b")
        await session.waitForRequests(1)

        session.model.switchEpisode(to: session.episodeB)
        #expect(session.model.episodeSegmentMarks == .none, "Marken der alten Folge sind vor dem Wechsel leer")
        let next = await session.rebuildAfterSwitch(playing: PlaybackTime(position: 30, duration: Self.duration))
        await session.waitForRequests(2)

        let gate = try #require(session.gate)
        await gate.open()
        await waitForMarks(Self.marksB, session)
        #expect(session.model.episodeSegmentMarks != Self.marksA)
        next.engine.finishStateStream()
        await next.run.value
        await session.run.value
    }

    @Test("F2) B hat eigene Marken, dann kommt ein verspäteter Aufruf von A: B bleibt, A leert nichts")
    func aLateCallOfTheReplacedWorkKeepsTheMarksOfTheCurrentWork() async throws {
        let session = try await SegmentSession.start(answer: Self.introA)
        await session.provider.setAnswer(Self.introB, forStream: "ep-b")
        await waitForMarks(Self.marksA, session)
        let serialA = try #require(session.model.segmentRuntime.attempt?.work?.serial)

        session.model.switchEpisode(to: session.episodeB)
        let next = await session.rebuildAfterSwitch(playing: PlaybackTime(position: 30, duration: Self.duration))
        await waitForMarks(Self.marksB, session)
        let serialB = try #require(session.model.segmentRuntime.attempt?.work?.serial)
        #expect(serialA != serialB)

        let flag = watchMarks(session.model)
        session.model.publishSegmentMarks(forWork: serialA, duration: Self.duration)
        session.model.publishSegmentMarks(forWork: serialA, duration: nil)
        #expect(session.model.episodeSegmentMarks == Self.marksB, "weder A schreiben noch B leeren")
        #expect(!flag.fired)

        // Der Gegenprobe: Die aktuelle Arbeit darf schreiben.
        session.model.publishSegmentMarks(forWork: serialB, duration: nil)
        #expect(session.model.episodeSegmentMarks == .none)
        next.engine.finishStateStream()
        await next.run.value
        await session.run.value
    }

    @Test("Setter direkt: unter Abdeckung oder ohne Arbeit bleibt der Wert leer")
    func theSetterWritesNothingWithoutAWorkOrUnderCover() async throws {
        let session = try await SegmentSession.start(answer: Self.introA)
        await waitForMarks(Self.marksA, session)
        let serial = try #require(session.model.segmentRuntime.attempt?.work?.serial)

        session.model.applyParentalCover(true)
        session.model.publishSegmentMarks(forWork: serial, duration: Self.duration)
        #expect(session.model.episodeSegmentMarks == .none)

        session.model.terminateForParentalLock()
        session.model.publishSegmentMarks(forWork: serial, duration: Self.duration)
        #expect(session.model.episodeSegmentMarks == .none)
        await session.finish()
    }

    // MARK: - Nie Marken

    @Test("Film und Live: nie Marken", arguments: [ChannelKind.vod, .live])
    func filmAndLiveNeverHaveMarks(kind: ChannelKind) async throws {
        let session = try await SegmentSession.start(kind: kind, answer: Self.introA)
        await sessionDrain()
        #expect(session.model.episodeSegmentMarks == .none)
        await session.finish()
    }

    @Test("ohne Zugang (Schalter aus): nie Marken")
    func withoutAccessThereAreNeverMarks() async throws {
        let session = try await SegmentSession.start(withAccess: false, answer: Self.introA)
        await sessionDrain()
        #expect(session.model.episodeSegmentMarks == .none)
        await session.finish()
    }
}

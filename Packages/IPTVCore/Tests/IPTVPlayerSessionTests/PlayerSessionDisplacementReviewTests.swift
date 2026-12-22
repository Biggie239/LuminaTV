import Foundation
import Testing
import IPTVDownloads
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// B-860 PR 2c: selbsttätige Neustartpfade nach der Verdrängung und das
/// Rennen zwischen schnellem Weiterschauen und der Fortschrittssicherung. Gemeinsame Hilfen stehen in
/// `PlayerSessionDisplacementTests`.
@MainActor
@Suite("PlayerSessionModel – Verdrängung: Neustartpfade und Fortsetzpunkt")
struct PlayerSessionDisplacementReviewTests {
    private let base = PlayerSessionDisplacementTests()

    @Test("Ein offener Autoplay-Countdown startet nach der Verdrängung keine Folge")
    func anOpenAutoplayCountdownNeverStartsAnEpisodeAfterADisplacement() async throws {
        let source = makeSessionSource()
        let current = sessionItem(streamID: "ep-1", title: "Serie – Folge 1", kind: .series, sourceID: source.id)
        let next = sessionItem(streamID: "ep-2", title: "Serie – Folge 2", kind: .series, sourceID: source.id)
        let entry = EpisodeAutoplayQueue.Entry(
            item: next, seasonNumber: 1, episodeNumber: 2, displayLabel: "S01 E02 · Folge 2"
        )
        let queue = EpisodeAutoplayQueue(entries: [
            EpisodeAutoplayQueue.Entry(item: current, seasonNumber: 1, episodeNumber: 1, displayLabel: "S01 E01 · Folge 1"),
            entry
        ])
        let harness = try SessionHarness(item: current, source: source, autoplayQueue: queue)
        try seedSessionSource(source, in: harness.container)
        let run = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: true)
        }
        await sessionWaitUntil("Engine läuft und die Verdrängung ist abonniert") {
            guard harness.model.engine != nil else { return false }
            return await harness.sourceHolder.displacementSubscriptions.count == 1
        }
        let engine = try #require(harness.factory.engines.first)
        engine.emit(.playing)
        engine.playbackTime = nil
        engine.emit(.ended)
        await sessionWaitUntil("Countdown wird angeboten") { harness.model.autoplayPrompt == entry }

        await harness.sourceHolder.sendDisplacement(PlayerSessionDisplacementTests.foreign)
        await sessionWaitUntil("Phase wechselt auf verdrängt") { base.isDisplaced(harness.model) }
        await run.value
        #expect(harness.model.autoplayPrompt == nil)

        // Der alte Countdown läuft ab und ruft den Übergang auf.
        let attemptBefore = harness.model.resolveAttempt
        harness.model.advanceToNextEpisode(entry)
        await sessionDrain()
        #expect(base.isDisplaced(harness.model))
        #expect(harness.model.resolveAttempt == attemptBefore)
        #expect(harness.model.currentItem.streamID == "ep-1")
        #expect(harness.factory.makeCalls.count == 1)
        #expect(await harness.sourceHolder.beginCalls.count == 1)
    }

    @Test("Andere selbsttätige Neustartpfade bleiben im Dialog stehen")
    func otherSelfStartingPathsDoNothingWhileDisplaced() async throws {
        let playing = try await base.makePlayingHarness()
        let harness = playing.harness
        await harness.sourceHolder.sendDisplacement(PlayerSessionDisplacementTests.foreign)
        await sessionWaitUntil("Phase wechselt auf verdrängt") { base.isDisplaced(harness.model) }
        await playing.run.value
        let attemptBefore = harness.model.resolveAttempt

        harness.model.retryPlayback()
        harness.model.scheduleZapRebuild(sessionMedia())
        harness.model.applyLiveStartupTimeout()
        harness.model.applyZapEngineFailure(didPlay: false, error: .engineUnavailable)
        await sessionDrain()

        #expect(base.isDisplaced(harness.model))
        #expect(harness.model.resolveAttempt == attemptBefore)
        #expect(harness.factory.makeCalls.count == 1)
    }

    /// Hängende Freigabe, sofortiges Weiterschauen: Welche Seeks bekommt die neue Engine? Gespeichert sind
    /// 20 s eines 100-s-Films, die Engine steht bei `currentPosition`.
    private func seeksAfterAnImmediateResume(currentPosition: Double) async throws -> [TimeInterval] {
        let source = makeSessionSource()
        let item = sessionItem(streamID: "movie", kind: .vod, sourceID: source.id)
        let harness = try SessionHarness(item: item, source: source)
        try seedSessionSource(source, in: harness.container)
        try seedSessionProgress(streamID: "movie", sourceID: source.id, position: 20, duration: 100, in: harness.container)
        let gate = SessionTestSignal()
        await harness.sourceHolder.setEndGate(gate)

        let first = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Engine läuft und die Verdrängung ist abonniert") {
            guard harness.model.engine != nil else { return false }
            return await harness.sourceHolder.displacementSubscriptions.count == 1
        }
        harness.factory.engines[0].playbackTime = PlaybackTime(position: currentPosition, duration: 100)
        await harness.sourceHolder.sendDisplacement(PlayerSessionDisplacementTests.foreign)
        await sessionWaitUntil("Phase wechselt auf verdrängt") { base.isDisplaced(harness.model) }

        // Die Freigabe hängt, die Sicherung steht aus — die Nutzerin klickt sofort.
        harness.model.resumeHereAfterDisplacement()
        let second = Task { @MainActor in
            await harness.model.resolveAndLoad(isAutoplayEnabled: false)
        }
        await sessionWaitUntil("Zweite Engine steht") {
            harness.factory.engines.count == 2 && harness.model.engine != nil
        }
        harness.factory.engines[1].emit(.playing)
        // Der Fortschrittstakt startet erst NACH dem möglichen Seek: Ab da ist die Entscheidung gefallen.
        await sessionWaitUntil("Erstes Playing ist verarbeitet") { harness.model.progressTask != nil }
        let seeks = harness.factory.engines[1].seekCalls

        await gate.open()
        harness.factory.engines[1].finishStateStream()
        await first.value
        await second.value
        #expect(await harness.sourceHolder.endCalls == [source.id, source.id], "genau ein Ende je Besitz")
        return seeks
    }

    @Test("Schnelles Weiterschauen springt den eingefrorenen Stand an, nicht den älteren gespeicherten")
    func resumingBeforeTheProgressIsSavedSeeksTheFrozenPosition() async throws {
        #expect(try await seeksAfterAnImmediateResume(currentPosition: 40) == [40])
    }

    @Test("Ein eingefrorenes „kein Fortsetzpunkt“ (unter 10 s) fällt nicht auf den alten Stand zurück")
    func aFrozenTooEarlyPositionDoesNotFallBackToTheOldSavedPosition() async throws {
        #expect(try await seeksAfterAnImmediateResume(currentPosition: 4).isEmpty)
    }

    @Test("Ein eingefrorenes „kein Fortsetzpunkt“ (ab 95 %) fällt nicht auf den alten Stand zurück")
    func aFrozenNearlyFinishedPositionDoesNotFallBackToTheOldSavedPosition() async throws {
        #expect(try await seeksAfterAnImmediateResume(currentPosition: 96).isEmpty)
    }
}

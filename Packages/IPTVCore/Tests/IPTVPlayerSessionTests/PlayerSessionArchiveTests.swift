import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayback
@testable import IPTVPlayerSession

/// B-891 PR 3: „Laufende Sendung von vorn" über den Neuabruf-Weg K4a. Jeder Dateiwechsel ist ein
/// neuer Wiedergabeversuch; der Treiber in `ArchiveFixture` spielt `.task(id: resolveAttempt)` nach.
/// Zeiten: Die Sendung beginnt bei `S` (volle Minute), der Player startet 30 min später; der erste
/// Abschnitt reicht damit bis `S + 28 min` (jetzt minus 120 s, Plan 2.4).
@MainActor
@Suite("PlayerSessionModel – Archiv (von vorn)")
struct PlayerSessionArchiveTests {
    private let minute: TimeInterval = 60

    // MARK: - Angebot

    @Test("Gate aus: kein Angebot, kein Archivabruf")
    func closedGateOffersNothing() async throws {
        let fixture = try ArchiveFixture(isOffered: false)
        _ = try await fixture.startLive()

        #expect(fixture.model.archiveOffer == nil)
        fixture.model.startCurrentProgrammeFromBeginning()
        #expect(fixture.model.resolveAttempt == 0)
        #expect(fixture.model.archivePlayback == nil)
        #expect(await fixture.archiveResolver.calls.isEmpty)
        await fixture.finish()
    }

    @Test("Angebot nur mit Archivtagen, Zeitzone, Xtream und genug Laufzeit")
    func offerNeedsEveryCondition() async throws {
        let offered = try ArchiveFixture()
        _ = try await offered.startLive()
        #expect(offered.model.archiveOffer?.programme.start == offered.programmeStart)
        #expect(offered.model.archiveOffer?.streamID == "101")
        await offered.finish()

        let refusals: [ArchiveFixture] = [
            try ArchiveFixture(timeZoneID: nil),
            try ArchiveFixture(archiveDays: 0),
            try ArchiveFixture(sourceKind: .m3uURL),
            try ArchiveFixture(minutesIn: 4),
        ]
        for fixture in refusals {
            _ = try await fixture.startLive()
            #expect(fixture.model.archiveOffer == nil)
            await fixture.finish()
        }
    }

    @Test("Das erste Live-Bild berechnet das Angebot selbst")
    func firstLiveImageSchedulesTheOffer() async throws {
        let fixture = try ArchiveFixture()
        await fixture.harness.resolver.setResult(.success(URL(string: "https://example.invalid/live/101.ts")!))
        fixture.pump()
        let live = try await fixture.awaitEngine(1)
        live.emit(.playing)
        // Die Lesungen laufen in losgelösten Aufgaben: Warten mit Frist statt Rundenzahl.
        let deadline = Date().addingTimeInterval(5)
        while fixture.model.archiveOffer == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(fixture.model.archiveOffer != nil)
        await fixture.finish()
    }

    // MARK: - Start von vorn

    @Test("Von vorn: alte Engine vor der neuen abgebaut, Abschnitt ab Sendungsbeginn, Bildformat bleibt")
    func startFromBeginningIsANewAttempt() async throws {
        let fixture = try ArchiveFixture()
        let live = try await fixture.startLive()
        fixture.model.toggleFitFillGravity()
        #expect(live.videoGravity == .fill)

        let archive = try await fixture.startArchive(firstImage: false)

        #expect(fixture.model.resolveAttempt == 1)
        #expect(live.teardownCount >= 1)
        #expect(fixture.harness.factory.previousEnginesTornDownAtMake == [true, true])
        // Die Download-Sperre der Quelle wandert in den neuen Versuch, statt neu zu beginnen.
        #expect(await fixture.harness.sourceHolder.beginCalls.count == 1)
        #expect(await fixture.archiveResolver.calls == [.init(start: fixture.programmeStart, minutes: 28)])
        let media = try #require(fixture.harness.factory.makeCalls.last)
        #expect(media.kind == .live)
        #expect(media.streamType == .ts)
        #expect(media.archiveSegmentDuration == 28 * minute)
        #expect(archive.videoGravity == .fill)
        #expect(fixture.model.videoGravity == .fill)
        #expect(fixture.model.archiveOffer == nil)
        #expect(fixture.model.currentItem.kind == .live)

        try await fixture.showFirstImage(archive)
        #expect(archive.seekCalls.isEmpty)
        await fixture.finish()
    }

    @Test("Beginn mitten in der Minute: Rest unter 60 s nach dem ersten Bild über die Position")
    func restBelowOneMinuteIsSoughtAfterFirstImage() async throws {
        let fixture = try ArchiveFixture(startOffset: 30)
        _ = try await fixture.startLive()
        let archive = try await fixture.startArchive()

        #expect(await fixture.archiveResolver.calls == [.init(start: ArchiveFixture.programmeStart, minutes: 28)])
        #expect(archive.seekCalls == [30])
        await fixture.finish()
    }

    @Test("Pause-Absicht wandert mit: pausiert gestartet bleibt der neue Versuch pausiert")
    func pausedIntentSurvivesTheRefetch() async throws {
        let fixture = try ArchiveFixture()
        let live = try await fixture.startLive()
        live.emit(.paused)
        await sessionWaitUntil("Pause angekommen") { fixture.model.playbackState == .paused }

        let archive = try await fixture.startArchive(firstImage: false)
        #expect(archive.pauseCount == 1)
        await fixture.finish()
    }

    // MARK: - Sprünge

    @Test("Sprung in der Datei geht sofort an die Engine, ohne neuen Versuch")
    func seekInsideTheFileGoesToTheEngine() async throws {
        let fixture = try ArchiveFixture()
        _ = try await fixture.startLive()
        let archive = try await fixture.startArchive()
        let attempt = fixture.model.resolveAttempt

        fixture.model.seekArchive(toOffset: 10 * minute)

        #expect(archive.seekCalls == [600])
        #expect(fixture.model.resolveAttempt == attempt)
        #expect(fixture.harness.factory.engines.count == 2)
        #expect(await fixture.harness.sleeper.waitingCount(.milliseconds(700)) == 0)
        await fixture.finish()
    }

    @Test("Sprünge außerhalb der Datei werden 700 ms gesammelt: ein Neuabruf, letztes Ziel gewinnt")
    func seeksOutsideTheFileAreCollected() async throws {
        let fixture = try ArchiveFixture()
        _ = try await fixture.startLive()
        _ = try await fixture.startArchive()
        let attempt = fixture.model.resolveAttempt
        fixture.clock.advance(by: 20 * minute)

        fixture.model.seekArchive(toOffset: 40 * minute)
        fixture.model.seekArchive(toOffset: 41 * minute + 15)
        #expect(fixture.model.resolveAttempt == attempt)
        await sessionWaitUntil("Sammeln wartet") {
            await fixture.harness.sleeper.waitingCount(.milliseconds(700)) == 1
        }

        await fixture.harness.sleeper.wake(.milliseconds(700))
        await sessionWaitUntil("Neuabruf startet") { fixture.model.resolveAttempt == attempt + 1 }
        fixture.pump()
        let refetched = try await fixture.awaitEngine(3)
        let start = fixture.programmeStart.addingTimeInterval(41 * minute)
        #expect(await fixture.archiveResolver.calls.last == .init(start: start, minutes: 7))
        #expect(await fixture.archiveResolver.calls.count == 2)

        try await fixture.showFirstImage(refetched)
        #expect(refetched.seekCalls == [15])
        await fixture.finish()
    }

    @Test("Sprung an die Live-Kante führt zurück zu Live")
    func seekNearLiveReturnsToLive() async throws {
        let fixture = try ArchiveFixture()
        _ = try await fixture.startLive()
        _ = try await fixture.startArchive()

        fixture.model.seekArchive(toOffset: 29 * minute)
        await fixture.harness.sleeper.wake(.milliseconds(700))
        await sessionWaitUntil("Live-Versuch") { fixture.model.archivePlayback == nil }
        fixture.pump()
        _ = try await fixture.awaitEngine(3)
        #expect(fixture.harness.factory.makeCalls.last?.archiveSegmentDuration == nil)
        await fixture.finish()
    }
}

func isArchiveUnavailable(_ phase: PlayerSessionModel.Phase) -> Bool {
    if case .failed(.archiveUnavailable) = phase { return true }
    return false
}

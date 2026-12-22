import Foundation
import Testing
import IPTVPlayback
@testable import IPTVPlayerSession

/// B-891 PR 4: Anzeige-Zustand und Klemmung für die Bedienung. Live-Kante = 300 s (R2/R4).
@MainActor
@Suite("ArchiveControlsState – Bedienung für „von vorn“")
struct PlayerSessionArchiveControlsTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func state(minutes: Double = 60, mode: ArchiveControlsState.Mode = .timeShifted) -> ArchiveControlsState {
        ArchiveControlsState(
            mode: mode, programmeTitle: "Tagesschau",
            programmeStart: start, programmeEnd: start.addingTimeInterval(minutes * 60)
        )
    }

    // MARK: - Klemmung

    @Test("Erreichbar bis zur Live-Kante, nie unter 0 und nie über das Sendungsende")
    func reachableOffsetFollowsTheLiveEdge() {
        let controls = state()
        #expect(controls.reachableOffset(now: start.addingTimeInterval(1_800)) == 1_800 - ArchiveTimeline.liveEdge)
        #expect(controls.reachableOffset(now: start.addingTimeInterval(100)) == 0)
        #expect(controls.reachableOffset(now: start.addingTimeInterval(10_000)) == 3_600)
    }

    @Test("Sprungziele werden rechts an der Live-Kante und links am Anfang geklemmt")
    func clampedOffsetClampsBothSides() {
        let controls = state()
        let now = start.addingTimeInterval(1_800)
        #expect(controls.clampedOffset(-10, now: now) == 0)
        #expect(controls.clampedOffset(600, now: now) == 600)
        #expect(controls.clampedOffset(1_790, now: now) == 1_500)
        #expect(controls.clampedOffset(.nan, now: now) == 0)
        #expect(controls.clampedOffset(.infinity, now: now) == 0)
    }

    @Test("Das Angebot verschwindet mit dem Sendungsende, zeitversetzt nie ein Angebot")
    func offerEndsWithTheProgramme() {
        let offered = state(mode: .offered)
        #expect(offered.showsOffer(now: start.addingTimeInterval(1_800)))
        #expect(!offered.showsOffer(now: start.addingTimeInterval(3_600)))
        #expect(!state().showsOffer(now: start.addingTimeInterval(1_800)))
    }

    @Test("Sendung mit vertauschten Zeiten hat die Länge 0")
    func invertedProgrammeHasNoDuration() {
        let broken = ArchiveControlsState(
            mode: .timeShifted, programmeTitle: "", programmeStart: start,
            programmeEnd: start.addingTimeInterval(-60)
        )
        #expect(broken.programmeDuration == 0)
        #expect(broken.reachableOffset(now: start.addingTimeInterval(1_000)) == 0)
    }

    // MARK: - Sitzung

    @Test("Gate aus: kein Zustand und keine Nähte")
    func closedGateHasNoControls() async throws {
        let fixture = try ArchiveFixture(isOffered: false)
        _ = try await fixture.startLive()
        #expect(!fixture.model.offersArchivePlayback)
        #expect(fixture.model.archiveControlsState == nil)
        await fixture.finish()
    }

    @Test("Live mit Angebot, dann zeitversetzt mit eingefrorenem Titel; zurück zu Live ohne Zustand")
    func controlsFollowTheSession() async throws {
        let fixture = try ArchiveFixture()
        _ = try await fixture.startLive()
        #expect(fixture.model.offersArchivePlayback)
        let offered = try #require(fixture.model.archiveControlsState)
        #expect(offered.mode == .offered)
        #expect(offered.programmeTitle == "Sendung")
        #expect(offered.programmeStart == fixture.programmeStart)

        fixture.model.archiveControlActions.startFromBeginning()
        fixture.pump()
        let archiveEngine = try await fixture.awaitEngine(2)
        try await fixture.showFirstImage(archiveEngine)
        let shifted = try #require(fixture.model.archiveControlsState)
        #expect(shifted.mode == .timeShifted)
        #expect(shifted.programmeTitle == "Sendung")
        #expect(fixture.model.archiveControlActions.position() != nil)

        fixture.model.archiveControlActions.returnToLive()
        #expect(fixture.model.archivePlayback == nil)
        #expect(fixture.model.archiveControlsState?.mode != .timeShifted)
        await fixture.finish()
    }

    // MARK: - Ansage

    @Test("Archivfehler vor dem ersten Bild: keine Ansage, schon gar nicht „Zurück bei Live“")
    func archiveFailureAnnouncesNothing() async throws {
        let fixture = try ArchiveFixture()
        _ = try await fixture.startLive()
        let archive = try await fixture.startArchive(firstImage: false)
        #expect(fixture.model.archiveAnnouncement == nil)

        await fixture.deliver(.failed(.loadFailed("404")), to: archive)

        #expect(isArchiveUnavailable(fixture.model.phase))
        #expect(fixture.model.archiveAnnouncement == nil)
        await fixture.finish()
    }

    @Test("Zeitversetzt erst mit dem ersten Archiv-Bild; Rückkehr: genau eine Live-Ansage mit dem ersten Live-Bild")
    func confirmedTransitionsAnnounceOnce() async throws {
        let fixture = try ArchiveFixture()
        _ = try await fixture.startLive()
        let archive = try await fixture.startArchive(firstImage: false)
        #expect(fixture.model.archiveAnnouncement == nil)
        try await fixture.showFirstImage(archive)
        #expect(fixture.model.archiveAnnouncement == ArchiveAnnouncement(kind: .timeShifted, serial: 1))

        fixture.model.returnToLive()
        fixture.pump()
        let live = try await fixture.awaitEngine(3)
        #expect(fixture.model.archiveAnnouncement?.serial == 1)
        live.emit(.playing)
        await sessionWaitUntil("Live-Ansage") { fixture.model.archiveAnnouncement?.kind == .live }
        #expect(fixture.model.archiveAnnouncement == ArchiveAnnouncement(kind: .live, serial: 2))
        live.emit(.paused)
        live.emit(.playing)
        await sessionDrain(yields: 200)
        #expect(fixture.model.archiveAnnouncement?.serial == 2)
        await fixture.finish()
    }

    @Test("Sendungsende (F2): ein Neuabruf sagt nichts an, die Rückkehr zu Live genau einmal")
    func programmeEndAnnouncesLiveOnce() async throws {
        let fixture = try ArchiveFixture(programmeMinutes: 60, minutesIn: 50)
        _ = try await fixture.startLive()
        let first = try await fixture.startArchive()
        first.mediaPositionFraction = 0.999
        fixture.clock.advance(by: 50 * 60)
        await fixture.deliver(.ended, to: first)
        let last = try await fixture.awaitEngine(3)
        try await fixture.showFirstImage(last)
        #expect(fixture.model.archiveAnnouncement == ArchiveAnnouncement(kind: .timeShifted, serial: 1))
        last.mediaPositionFraction = 0.999

        await fixture.deliver(.ended, to: last)
        let live = try await fixture.awaitEngine(4)
        #expect(fixture.model.archivePlayback == nil)
        live.emit(.playing)
        await sessionWaitUntil("Live-Ansage") { fixture.model.archiveAnnouncement?.kind == .live }
        #expect(fixture.model.archiveAnnouncement == ArchiveAnnouncement(kind: .live, serial: 2))
        await fixture.finish()
    }

    @Test("Sperre beendet das Archiv ohne Live-Ansage")
    func parentalLockAnnouncesNothing() async throws {
        let fixture = try ArchiveFixture()
        _ = try await fixture.startLive()
        _ = try await fixture.startArchive()
        fixture.model.terminateForParentalLock()
        await sessionDrain(yields: 200)
        #expect(fixture.model.archivePlayback == nil)
        #expect(fixture.model.archiveAnnouncement == ArchiveAnnouncement(kind: .timeShifted, serial: 1))
        await fixture.finish()
    }
}

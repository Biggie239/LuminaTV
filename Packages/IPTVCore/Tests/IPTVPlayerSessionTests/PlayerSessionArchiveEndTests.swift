import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayback
@testable import IPTVPlayerSession

/// B-891 PR 3, zweiter Teil: Abschnittsende, Fehler, Rückweg zu Live, Ende von außen und Anzeige.
/// Aufbau und Zeiten wie in `PlayerSessionArchiveTests`.
@MainActor
@Suite("PlayerSessionModel – Archiv: Ende, Fehler, Anzeige")
struct PlayerSessionArchiveEndTests {
    private let minute: TimeInterval = 60

    // MARK: - Ende des Abschnitts

    @Test("Natürliches Ende: nächster Abschnitt genau am Ende, neuer Versuch, kein WatchProgress")
    func naturalEndLoadsTheNextSegment() async throws {
        let fixture = try ArchiveFixture()
        _ = try await fixture.startLive()
        let first = try await fixture.startArchive()
        first.mediaPositionFraction = 0.995
        fixture.clock.advance(by: 28 * minute)

        await fixture.deliver(.ended, to: first)

        let next = try await fixture.awaitEngine(3)
        let segmentStart = fixture.programmeStart.addingTimeInterval(28 * minute)
        #expect(fixture.model.archivePlayback?.segment == .init(start: segmentStart, minutes: 28))
        #expect(await fixture.archiveResolver.calls.last == .init(start: segmentStart, minutes: 28))
        #expect(fixture.model.playbackState != .ended)
        #expect(fixture.harness.factory.previousEnginesTornDownAtMake.last == true)
        try await fixture.showFirstImage(next)
        #expect(next.seekCalls.isEmpty)

        let progress = try ModelContext(fixture.harness.container).fetchCount(FetchDescriptor<WatchProgress>())
        #expect(progress == 0)
        await fixture.finish()
    }

    @Test("Nachzügler der abgelösten Engine zählen nicht als Ende des neuen Abschnitts")
    func stragglerOfTheReplacedEngineIsIgnored() async throws {
        let fixture = try ArchiveFixture()
        _ = try await fixture.startLive()
        let first = try await fixture.startArchive()
        first.mediaPositionFraction = 0.995
        fixture.clock.advance(by: 28 * minute)

        first.emit(.ended)
        await sessionWaitUntil("Übergang") { fixture.model.resolveAttempt == 2 }
        // Noch vor dem Aufbau des neuen Versuchs meldet die alte Engine einen Fehler.
        first.emit(.failed(.loadFailed("Nachzügler")))
        await sessionDrain(yields: 200)

        #expect(!isFailed(fixture.model.phase))
        #expect(fixture.model.archivePlayback?.segment.start == fixture.programmeStart.addingTimeInterval(28 * minute))
        #expect(fixture.model.resolveAttempt == 2)
        fixture.pump()
        let next = try await fixture.awaitEngine(3)
        try await fixture.showFirstImage(next)
        #expect(fixture.model.archivePlayback?.didShowFirstImage == true)
        await fixture.finish()
    }

    @Test("Sendungsende nach dem letzten Abschnitt führt zurück zu Live (F2)")
    func programmeEndReturnsToLive() async throws {
        let fixture = try ArchiveFixture(programmeMinutes: 60, minutesIn: 50)
        _ = try await fixture.startLive()
        let first = try await fixture.startArchive()
        first.mediaPositionFraction = 0.999
        fixture.clock.advance(by: 50 * minute)

        await fixture.deliver(.ended, to: first)
        let last = try await fixture.awaitEngine(3)
        let lastStart = fixture.programmeStart.addingTimeInterval(48 * minute)
        #expect(fixture.model.archivePlayback?.segment == .init(start: lastStart, minutes: 12))
        try await fixture.showFirstImage(last)
        last.mediaPositionFraction = 0.999

        await fixture.deliver(.ended, to: last)
        _ = try await fixture.awaitEngine(4)
        #expect(fixture.model.archivePlayback == nil)
        #expect(fixture.harness.factory.makeCalls.last?.archiveSegmentDuration == nil)
        #expect(await fixture.harness.resolver.calls.count == 2)
        await fixture.finish()
    }

    @Test("Vorzeitiges Ende (Fehler nach dem ersten Bild): Neuabruf an der Stelle, keine Fehleransicht")
    func prematureEndRefetchesAtThePlace() async throws {
        let fixture = try ArchiveFixture()
        _ = try await fixture.startLive()
        let first = try await fixture.startArchive()
        first.mediaPositionFraction = 0.5

        await fixture.deliver(.failed(.loadFailed("abgebrochen")), to: first)

        _ = try await fixture.awaitEngine(3)
        let place = fixture.programmeStart.addingTimeInterval(14 * minute)
        #expect(fixture.model.archivePlayback?.segment == .init(start: place, minutes: 14))
        #expect(!isFailed(fixture.model.phase))
        #expect(await fixture.harness.refusalProbe.calls.isEmpty)
        await fixture.finish()
    }

    @Test("Keine Neuabruf-Schleife: wiederholt ohne Fortschritt → archiveUnavailable, kein weiterer Versuch")
    func repeatedRefetchWithoutProgressFails() async throws {
        let fixture = try ArchiveFixture()
        _ = try await fixture.startLive()
        let first = try await fixture.startArchive()
        first.mediaPositionFraction = 0.5
        await fixture.deliver(.failed(.loadFailed("a")), to: first)

        let second = try await fixture.awaitEngine(3)
        try await fixture.showFirstImage(second)
        second.mediaPositionFraction = 0.001
        await fixture.deliver(.failed(.loadFailed("b")), to: second)

        let third = try await fixture.awaitEngine(4)
        try await fixture.showFirstImage(third)
        third.mediaPositionFraction = 0.001
        let attempt = fixture.model.resolveAttempt
        await fixture.deliver(.failed(.loadFailed("c")), to: third)

        #expect(isArchiveUnavailable(fixture.model.phase))
        #expect(fixture.model.archivePlayback == nil)
        #expect(fixture.model.resolveAttempt == attempt)
        #expect(fixture.harness.factory.engines.count == 4)
        await fixture.model.refreshArchiveOffer()
        #expect(fixture.model.archiveOffer == nil)
        await fixture.finish()
    }

    // MARK: - Fehler und Rückweg

    @Test("Fehler ohne erstes Bild: archiveUnavailable, keine Anbieter-Probe, kein erneutes Angebot (F3)")
    func failureBeforeFirstImageIsArchiveUnavailable() async throws {
        let fixture = try ArchiveFixture()
        _ = try await fixture.startLive()
        let archive = try await fixture.startArchive(firstImage: false)

        await fixture.deliver(.failed(.loadFailed("404")), to: archive)

        #expect(isArchiveUnavailable(fixture.model.phase))
        #expect(fixture.model.archivePlayback == nil)
        await sessionDrain(yields: 200)
        #expect(await fixture.harness.refusalProbe.calls.isEmpty)
        await fixture.model.refreshArchiveOffer()
        #expect(fixture.model.archiveOffer == nil)

        fixture.model.returnToLive()
        fixture.pump()
        _ = try await fixture.awaitEngine(3)
        #expect(fixture.harness.factory.makeCalls.last?.archiveSegmentDuration == nil)
        #expect(await fixture.harness.resolver.calls.count == 2)
        await fixture.finish()
    }

    @Test("Startwächter im Archiv ohne erstes Bild meldet archiveUnavailable statt Live-Fehler")
    func startupTimeoutInArchiveIsArchiveUnavailable() async throws {
        let fixture = try ArchiveFixture()
        _ = try await fixture.startLive()
        let archive = try await fixture.startArchive(firstImage: false)

        fixture.model.applyLiveStartupTimeout()

        #expect(isArchiveUnavailable(fixture.model.phase))
        #expect(archive.teardownCount >= 1)
        await fixture.finish()
    }

    @Test("Zurück zu Live: neuer Versuch auf der Live-Adresse, Bildformat bleibt")
    func returnToLiveIsANewAttempt() async throws {
        let fixture = try ArchiveFixture()
        _ = try await fixture.startLive()
        let archive = try await fixture.startArchive()
        fixture.model.toggleFitFillGravity()

        fixture.model.returnToLive()
        fixture.pump()
        let live = try await fixture.awaitEngine(3)

        #expect(fixture.model.archivePlayback == nil)
        #expect(archive.teardownCount >= 1)
        #expect(fixture.harness.factory.previousEnginesTornDownAtMake.last == true)
        let media = try #require(fixture.harness.factory.makeCalls.last)
        #expect(media.archiveSegmentDuration == nil)
        #expect(media.url.absoluteString.hasSuffix("/live/101.ts"))
        #expect(live.videoGravity == .fill)
        await fixture.finish()
    }

    // MARK: - Ende des Archivzustands von außen

    @Test("Jugendschutz-Sperre beendet das Archiv")
    func parentalLockEndsTheArchive() async throws {
        let fixture = try ArchiveFixture()
        _ = try await fixture.startLive()
        let archive = try await fixture.startArchive()

        fixture.model.terminateForParentalLock()

        #expect(fixture.model.archivePlayback == nil)
        #expect(fixture.model.archiveOffer == nil)
        #expect(archive.teardownCount >= 1)
        await fixture.finish()
    }

    @Test("Zap aus der Senderliste beendet das Archiv und lädt Live")
    func zapFromTheListEndsTheArchive() async throws {
        let fixture = try ArchiveFixture()
        _ = try await fixture.startLive()
        let archive = try await fixture.startArchive()
        let target = CachedChannelSnapshot(
            streamID: "202", name: "Nachbar", tvgID: nil,
            streamURL: "https://example.invalid/live/202.ts", kind: .live,
            containerExtension: "ts", sourceID: fixture.harness.source?.id
        )
        let selection = LiveZapNavigationSession<CachedChannelSnapshot>.Selection(
            generation: 1, commandSerial: 1, requestID: nil, element: target, rawIndex: 0,
            window: LiveZapWindow(elements: [target], offset: 0, totalCount: 1, currentIndex: 0, cap: 5)
        )

        let outcome = fixture.model.zap.applyCommittedZap(
            selection: selection, stream: ResolvedStream(url: URL(string: "https://example.invalid/live/202.ts")!)
        )

        #expect(outcome == .loadedInPlace)
        #expect(fixture.model.archivePlayback == nil)
        #expect(archive.loadCalls.last?.archiveSegmentDuration == nil)
        #expect(archive.loadCalls.last?.id == "202")
        await fixture.finish()
    }

    @Test("Verdrängung beendet das Archiv")
    func displacementEndsTheArchive() async throws {
        let fixture = try ArchiveFixture()
        _ = try await fixture.startLive()
        _ = try await fixture.startArchive()

        _ = fixture.model.commitDisplacement(PlaybackDisplacement(deviceName: "iPad", foreignStartedAt: .now))

        #expect(fixture.model.archivePlayback == nil)
        await fixture.finish()
    }

    // MARK: - Anzeige (Plan 13)

    @Test("Anzeige aus Position × Abschnittslänge, nach einem Sprung bis zur Landung die eigene Uhr")
    func displayComesFromThePosition() async throws {
        let fixture = try ArchiveFixture()
        _ = try await fixture.startLive()
        let archive = try await fixture.startArchive()

        archive.mediaPositionFraction = 0.5
        #expect(fixture.model.archivePosition == .init(offset: 14 * minute, programmeDuration: 120 * minute))

        // VLC meldet noch die alte Stelle: Die Anzeige zeigt das Ziel, nicht VLCs Zahl.
        fixture.model.seekArchive(toOffset: 20 * minute)
        #expect(fixture.model.archivePosition?.offset == 20 * minute)
        // Gelandet: wieder die Position.
        archive.mediaPositionFraction = (20 * minute + 2) / (28 * minute)
        #expect(abs((fixture.model.archivePosition?.offset ?? 0) - (20 * minute + 2)) < 0.001)
        // Nach dem Landungsfenster gilt die Position auch ohne Übereinstimmung.
        archive.mediaPositionFraction = 0.5
        fixture.clock.advance(by: 11)
        #expect(fixture.model.archivePosition?.offset == 14 * minute)
        await fixture.finish()
    }
}

/// Ein Sprungziel zählt beim Abschnittsende nur, solange seine Landung nicht belegt ist.
extension PlayerSessionArchiveEndTests {
    @Test("Gelandeter Sprung in der Datei: natürliches Ende lädt den nächsten Abschnitt, kein Rücksprung")
    func landedInFileSeekDoesNotOverrideTheEnd() async throws {
        let fixture = try ArchiveFixture()
        _ = try await fixture.startLive()
        let first = try await fixture.startArchive()

        fixture.model.seekArchive(toOffset: 10 * minute)
        first.mediaPositionFraction = (10 * minute) / (28 * minute)
        await confirmLanding(fixture)
        fixture.clock.advance(by: 18 * minute)
        first.mediaPositionFraction = 0.995
        await fixture.deliver(.ended, to: first)

        _ = try await fixture.awaitEngine(3)
        let segmentStart = fixture.programmeStart.addingTimeInterval(28 * minute)
        #expect(fixture.model.archivePlayback?.segment.start == segmentStart)
        #expect(await fixture.archiveResolver.calls.last?.start == segmentStart)
        await fixture.finish()
    }

    @Test("Start mit Rest-Sprung (Sendung beginnt 30 s nach der Minute): natürliches Ende ohne Rücksprung")
    func startRestSeekDoesNotOverrideTheEnd() async throws {
        let fixture = try ArchiveFixture(startOffset: 30)
        _ = try await fixture.startLive()
        let first = try await fixture.startArchive()
        let segment = try #require(fixture.model.archivePlayback?.segment)

        first.mediaPositionFraction = 30 / segment.duration
        await confirmLanding(fixture)
        fixture.clock.advance(by: segment.duration - 30)
        first.mediaPositionFraction = 0.995
        await fixture.deliver(.ended, to: first)

        _ = try await fixture.awaitEngine(3)
        #expect(fixture.model.archivePlayback?.segment.start == segment.end)
        #expect(await fixture.archiveResolver.calls.last?.start == segment.end)
        await fixture.finish()
    }

    @Test(
        "Noch offener Sprung behält beim Ende Vorrang, auch nach Ablauf des Anzeige-Fensters",
        arguments: [(2.0, 0.5 as Double?), (11.0, 0.5 as Double?), (11.0, nil as Double?)]
    )
    func pendingSeekTargetStillWinsAtTheEnd(elapsed: TimeInterval, fraction: Double?) async throws {
        let fixture = try ArchiveFixture()
        _ = try await fixture.startLive()
        let first = try await fixture.startArchive()

        first.mediaPositionFraction = 0.5
        fixture.model.seekArchive(toOffset: 20 * minute)
        // VLC kommt nicht an: alte Stelle oder gar keine Probe.
        first.mediaPositionFraction = fraction
        fixture.clock.advance(by: elapsed)
        await fixture.deliver(.ended, to: first)

        _ = try await fixture.awaitEngine(3)
        #expect(fixture.model.archivePlayback?.segment.start == fixture.programmeStart.addingTimeInterval(20 * minute))
        await fixture.finish()
    }

    /// Lässt den Stellenmerker eine Probe nehmen, bis die Landung des Sprungs belegt ist.
    private func confirmLanding(_ fixture: ArchiveFixture) async {
        await sessionWaitUntil("Landung belegt") {
            if fixture.model.archivePlayback?.seekLanded == true { return true }
            if await fixture.harness.sleeper.waitingCount(.seconds(2)) > 0 {
                await fixture.harness.sleeper.wake(.seconds(2))
            }
            return false
        }
    }
}

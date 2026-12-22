import Foundation
import Testing
import IPTVPlayback
@testable import IPTVPlayerSession

/// B-891 PR 5: Relative Sprünge (±10 auf dem iPhone, Stufen 10/30/60 und
/// VoiceOver-Regler auf dem Apple TV) bauen auf dem noch ausstehenden Ziel auf. Zeiten wie in
/// `PlayerSessionArchiveTests`: Sendungsbeginn `S`, Start 30 min später, erster Abschnitt bis
/// `S + 28 min`; ein Ziel dahinter liegt außerhalb der Datei (eines kurz davor klemmt die Sitzung
/// in der Datei auf 5 s vor das Dateiende).
@MainActor
@Suite("PlayerSessionModel – Archiv, relative Sprünge")
struct PlayerSessionArchiveRelativeSeekTests {
    private let minute: TimeInterval = 60

    @Test("Schnelle Schritte über die Dateigrenze addieren sich, auch mit Richtungswechsel")
    func rapidStepsAcrossTheFileEndAccumulate() async throws {
        let fixture = try ArchiveFixture()
        _ = try await fixture.startLive()
        let archive = try await fixture.startArchive()
        let attempt = fixture.model.resolveAttempt
        fixture.clock.advance(by: 20 * minute)
        fixture.model.seekArchive(toOffset: 27 * minute + 55)
        #expect(archive.seekCalls == [27 * minute + 55])

        fixture.model.seekArchive(by: 10)
        // Während des Sammelns zeigt die Anzeige das ausstehende Ziel, nicht die alte Stelle.
        #expect(fixture.model.archivePosition?.offset == 28 * minute + 5)
        fixture.model.seekArchive(by: 30)
        #expect(fixture.model.archivePosition?.offset == 28 * minute + 35)
        // Vorher rechnete −10 von der alten Stelle und landete wieder in der Datei (27:45).
        fixture.model.seekArchive(by: -10)
        #expect(fixture.model.archivePosition?.offset == 28 * minute + 25)

        // Nichts davon ging an die Engine; ein einziger Neuabruf wartet.
        #expect(archive.seekCalls == [27 * minute + 55])
        #expect(fixture.model.resolveAttempt == attempt)
        await sessionWaitUntil("Sammeln wartet") {
            await fixture.harness.sleeper.waitingCount(.milliseconds(700)) == 1
        }

        await fixture.harness.sleeper.wake(.milliseconds(700))
        await sessionWaitUntil("Neuabruf startet") { fixture.model.resolveAttempt == attempt + 1 }
        fixture.pump()
        let refetched = try await fixture.awaitEngine(3)
        #expect(await fixture.archiveResolver.calls.last?.start == fixture.programmeStart.addingTimeInterval(28 * minute))
        try await fixture.showFirstImage(refetched)
        #expect(refetched.seekCalls == [25])
        await fixture.finish()
    }

    @Test("An der Live-Kante geklemmt: der Zug nach rechts bleibt zeitversetzt, links endet bei 0")
    func relativeStepsClampAtTheLiveEdgeAndTheStart() async throws {
        let fixture = try ArchiveFixture()
        _ = try await fixture.startLive()
        let archive = try await fixture.startArchive()
        let attempt = fixture.model.resolveAttempt
        fixture.model.seekArchive(toOffset: 24 * minute)

        // Jetzt = S + 30 min, Live-Kante 5 min → erreichbar bis S + 25 min.
        fixture.model.seekArchive(by: 60)
        fixture.model.seekArchive(by: 60)
        #expect(archive.seekCalls == [24 * minute, 25 * minute, 25 * minute])
        #expect(fixture.model.archivePlayback != nil)
        #expect(fixture.model.resolveAttempt == attempt)
        #expect(await fixture.harness.sleeper.waitingCount(.milliseconds(700)) == 0)

        fixture.model.seekArchive(by: -60 * minute)
        #expect(archive.seekCalls.last == 0)
        await fixture.finish()
    }

    @Test("Zurück zu Live verwirft das ausstehende Ziel; danach wirkt ein relativer Sprung nicht")
    func returningToLiveDropsThePendingTarget() async throws {
        let fixture = try ArchiveFixture()
        _ = try await fixture.startLive()
        _ = try await fixture.startArchive()
        fixture.clock.advance(by: 20 * minute)
        fixture.model.seekArchive(toOffset: 27 * minute + 55)
        fixture.model.seekArchive(by: 60)
        #expect(fixture.model.archiveRuntime.collectedTarget != nil)

        fixture.model.returnToLive()
        #expect(fixture.model.archiveRuntime.collectedTarget == nil)
        #expect(fixture.model.archivePosition == nil)
        fixture.model.seekArchive(by: 10)
        #expect(fixture.model.archiveRuntime.collectedTarget == nil)
        let calls = await fixture.archiveResolver.calls.count
        await fixture.harness.sleeper.wake(.milliseconds(700))
        await sessionDrain(yields: 50)
        #expect(await fixture.archiveResolver.calls.count == calls)
        await fixture.finish()
    }

    @Test("Live ohne Archiv: relativer Sprung tut nichts")
    func relativeSeekOutsideTheArchiveIsIgnored() async throws {
        let fixture = try ArchiveFixture()
        let live = try await fixture.startLive()
        fixture.model.seekArchive(by: 30)
        #expect(live.seekCalls.isEmpty)
        #expect(fixture.model.archiveRuntime.collectedTarget == nil)
        await fixture.finish()
    }
}

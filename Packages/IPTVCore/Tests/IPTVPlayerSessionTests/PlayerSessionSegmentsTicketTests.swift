import Foundation
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// B-907 PR 3 (Plan-Nachtrag 2026-11-27): Tickets der Aktionen und die Abbruchmarke der Zählung.
@MainActor
@Suite("PlayerSessionModel – Abschnittsmarken: Tickets und Abbruchmarke")
struct PlayerSessionSegmentsTicketTests {
    private typealias Fixture = SegmentSession

    // MARK: - T16 bis T19: Tickets

    @Test("T16) ein veraltetes Ticket von A wird für B abgewiesen")
    func aStaleTicketOfEpisodeAIsRejectedForEpisodeB() async throws {
        let session = try await Fixture.startInCredits(threeEpisodes: true)
        let ticketA = try session.ticket()
        session.model.playNextEpisodeFromCredits(ticketA)

        let (second, engineB) = await session.rebuildAfterSwitch(playing: Fixture.creditsTime)
        await session.waitForOffer(Fixture.countdownOffer)
        let ticketB = try session.ticket()
        #expect(ticketA != ticketB)

        let attempt = session.model.resolveAttempt
        session.model.playNextEpisodeFromCredits(ticketA)
        #expect(session.model.currentItem.streamID == "ep-b")
        #expect(session.model.resolveAttempt == attempt)
        #expect(session.model.skipOffer == Fixture.countdownOffer)

        session.model.playNextEpisodeFromCredits(ticketB)
        #expect(session.model.currentItem.streamID == "ep-c")
        #expect(session.model.resolveAttempt == attempt + 1)

        engineB.finishStateStream()
        await second.value
        await session.run.value
    }

    @Test("T17) ein verspätetes ‚Abbrechen‘ von A lässt die Zählung von B unberührt")
    func aLateCancelOfEpisodeALeavesTheCountdownOfEpisodeBAlone() async throws {
        let session = try await Fixture.startInCredits(threeEpisodes: true)
        let ticketA = try session.ticket()
        session.model.playNextEpisodeFromCredits(ticketA)

        let (second, engineB) = await session.rebuildAfterSwitch(playing: Fixture.creditsTime)
        await session.waitForOffer(Fixture.countdownOffer)

        session.model.cancelCreditsCountdown(ticketA)
        #expect(session.model.skipOffer == Fixture.countdownOffer)
        #expect(session.model.segmentRuntime.countdownCancelledFor == nil)
        #expect(!session.model.suppressesEndOfEpisodeAutoplay)

        engineB.finishStateStream()
        await second.value
        await session.run.value
    }

    @Test("T18) nach ‚Abbrechen‘ wird das alte Ticket abgewiesen")
    func afterCancelTheOldTicketIsRejected() async throws {
        let session = try await Fixture.startInCredits()
        let countdownTicket = try session.ticket()
        session.model.cancelCreditsCountdown(countdownTicket)
        #expect(session.model.skipOffer == Fixture.buttonOffer)
        let buttonTicket = try session.ticket()
        #expect(buttonTicket != countdownTicket)

        let attempt = session.model.resolveAttempt
        session.model.playNextEpisodeFromCredits(countdownTicket)
        #expect(session.model.currentItem.streamID == "ep-a")
        #expect(session.model.resolveAttempt == attempt)
        #expect(try session.finishedStreamIDs().isEmpty)

        session.model.playNextEpisodeFromCredits(buttonTicket)
        #expect(session.model.currentItem.streamID == "ep-b")
        await session.finish()
    }

    @Test("T19) ein Überspringen-Ticket nach Abdeckung auf und ab springt nicht")
    func aSkipTicketAcrossACoverCycleDoesNotSeek() async throws {
        let session = try await Fixture.start(answer: Fixture.intro)
        await session.waitForOffer(.skip(kind: .intro, target: 70))
        let oldTicket = try session.ticket()

        session.model.applyParentalCover(true)
        session.model.applyParentalCover(false)
        await session.waitForRequests(2)
        await session.waitForOffer(.skip(kind: .intro, target: 70))
        let newTicket = try session.ticket()
        #expect(newTicket != oldTicket)

        session.model.skipCurrentSegment(oldTicket)
        #expect(session.engine.seekCalls.isEmpty)
        session.model.skipCurrentSegment(newTicket)
        #expect(session.engine.seekCalls == [70])
        await session.finish()
    }

    // MARK: - T20 bis T22: Abbruchmarke und Abdeckung

    @Test("T20) ‚Abbrechen‘ übersteht die Abdeckung; ohne ‚Abbrechen‘ läuft die Zählung", arguments: [true, false])
    func cancelSurvivesTheCover(cancelled: Bool) async throws {
        let session = try await Fixture.startInCredits()
        if cancelled { session.model.cancelCreditsCountdown(try session.ticket()) }

        session.model.applyParentalCover(true)
        session.model.applyParentalCover(false)
        await session.waitForRequests(2)
        session.engine.emit(.playing)
        // Die Zählung startet nur aus einer bestätigten Probe: erst der Takt nach dem erneuten `.playing`.
        await session.tick()
        let expected = cancelled ? Fixture.buttonOffer : Fixture.countdownOffer
        await session.waitForOffer(expected)

        session.engine.playbackTime = Fixture.endTime
        session.engine.emit(.ended)
        if cancelled {
            await sessionWaitUntil("nur der Knopf") { session.model.segmentRuntime.attempt?.showsEndButton == true }
            #expect(session.model.autoplayPrompt == nil)
            #expect(session.harness.callbacks.count == 0)
            #expect(session.model.skipOffer == Fixture.buttonOffer)
        } else {
            await sessionWaitUntil("Zählung läuft") { session.model.autoplayPrompt == session.entryB }
            #expect(session.model.segmentRuntime.attempt?.showsEndButton == false)
        }
        await session.finish()
    }

    @Test("T21) ‚Abbrechen‘ überträgt sich nicht auf die nächste Folge")
    func cancelDoesNotCarryOverToTheNextEpisode() async throws {
        let session = try await Fixture.startInCredits(threeEpisodes: true)
        session.model.cancelCreditsCountdown(try session.ticket())
        session.model.playNextEpisodeFromCredits(try session.ticket())
        #expect(session.model.currentItem.streamID == "ep-b")

        let (second, engineB) = await session.rebuildAfterSwitch(playing: Fixture.creditsTime)
        await session.waitForOffer(Fixture.countdownOffer)
        #expect(!session.model.suppressesEndOfEpisodeAutoplay)

        engineB.playbackTime = Fixture.endTime
        engineB.emit(.ended)
        await sessionWaitUntil("Zählung für Folge 3") { session.model.autoplayPrompt == session.entryC }
        #expect(session.model.segmentRuntime.attempt?.showsEndButton == false)

        engineB.finishStateStream()
        await second.value
        await session.run.value
    }

    @Test("T22) der Knopf am Ende übersteht die Abdeckung")
    func theEndButtonSurvivesTheCover() async throws {
        let session = try await Fixture.startInCredits()
        session.model.cancelCreditsCountdown(try session.ticket())
        session.engine.playbackTime = Fixture.endTime
        session.engine.emit(.ended)
        await sessionWaitUntil("Knopf am Ende") { session.model.segmentRuntime.attempt?.showsEndButton == true }
        #expect(session.model.skipOffer == Fixture.buttonOffer)

        session.model.applyParentalCover(true)
        #expect(session.model.skipOffer == .none)
        session.model.applyParentalCover(false)
        #expect(session.model.skipOffer == Fixture.buttonOffer)

        session.model.playNextEpisodeFromCredits(try session.ticket())
        #expect(session.model.currentItem.streamID == "ep-b")
        await session.finish()
    }
}

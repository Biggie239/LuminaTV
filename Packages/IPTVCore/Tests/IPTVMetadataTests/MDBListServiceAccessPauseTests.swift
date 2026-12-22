import Foundation
import Testing
@testable import IPTVMetadata

/// Server-Pause (`429`) und Fehlerabbildung des MDBList-Zugangs (B-909). Alle Uhren von Hand gesetzt.
@Suite struct MDBListServiceAccessPauseTests {
    // MARK: - Server-Pause (429)

    @Test func retryAfterPausesEveryTitleUntilItEnds() async throws {
        let bed = try MDBListServiceBed.keyed()
        let gate = bed.service
        bed.failing(with: MDBListScriptedTransport.status(429, retryAfter: 120))

        #expect(await bed.titleError(gate) == .rateLimited(retryAfter: 120, resetAt: nil, quota: nil))
        let denied = await bed.denial(gate, id: 9)
        #expect(denied == .serverPause(until: bed.clock.now.addingTimeInterval(120), isDailyLimit: false))
        #expect(bed.transport.titleCalls == 1)

        bed.clock.advance(119)
        #expect(await bed.denial(gate, id: 9) != nil)
        bed.transport.setReply { _ in MDBListScriptedTransport.title() }
        bed.clock.advance(2)
        #expect(await bed.denial(gate, id: 9) == nil)
    }

    @Test func theResetHeaderMakesItADailyLimitUntilTheReset() async throws {
        let bed = try MDBListServiceBed.keyed()
        let gate = bed.service
        bed.failing(with: MDBListScriptedTransport.status(
            429, limit: 1_000, remaining: 0, reset: MDBListScriptedTransport.resetUnix
        ))
        _ = await bed.titleError(gate)

        let denied = await bed.denial(gate, id: 2)
        #expect(denied == .serverPause(until: Date(timeIntervalSince1970: TimeInterval(MDBListScriptedTransport.resetUnix)), isDailyLimit: true))
        #expect(bed.accountState?.pause?.isDailyLimit == true)
    }

    @Test func aRateLimitWithoutAnyTimeIsFifteenMinutesAndNoDailyLimit() async throws {
        let bed = try MDBListServiceBed.keyed()
        let gate = bed.service
        bed.failing(with: MDBListScriptedTransport.status(429))
        _ = await bed.titleError(gate)

        #expect(await bed.denial(gate, id: 2) == .serverPause(until: bed.clock.now.addingTimeInterval(900), isDailyLimit: false))
    }

    @Test func retryAfterWinsWhenBothArePresent() async throws {
        let bed = try MDBListServiceBed.keyed()
        let gate = bed.service
        bed.failing(with: MDBListScriptedTransport.status(
            429, retryAfter: 60, limit: 1_000, remaining: 0, reset: MDBListScriptedTransport.resetUnix
        ))
        _ = await bed.titleError(gate)

        #expect(await bed.denial(gate, id: 2) == .serverPause(until: bed.clock.now.addingTimeInterval(60), isDailyLimit: true))
    }

    @Test func thePauseSurvivesARestartAndEndsOnTime() async throws {
        let bed = try MDBListServiceBed.keyed()
        bed.failing(with: MDBListScriptedTransport.status(429, retryAfter: 600))
        _ = await bed.titleError(bed.service)

        bed.clock.advance(300)
        let restarted = bed.restartedService()
        #expect(await bed.denial(restarted, id: 2) == .serverPause(until: bed.clock.now.addingTimeInterval(300), isDailyLimit: false))
        bed.clock.advance(301)
        bed.transport.setReply { _ in MDBListScriptedTransport.title() }
        #expect(await bed.denial(restarted, id: 2) == nil)
    }

    @Test func aClockSetBackBeforeARestartRestartsTheOriginalDuration() async throws {
        let bed = try MDBListServiceBed.keyed()
        bed.failing(with: MDBListScriptedTransport.status(429, retryAfter: 600))
        _ = await bed.titleError(bed.service)

        bed.clock.setWall(bed.clock.now.addingTimeInterval(-3_600))
        let restarted = bed.restartedService()
        #expect(await bed.denial(restarted, id: 2) != nil)
        bed.clock.advance(599)
        #expect(await bed.denial(restarted, id: 2) != nil)
        bed.clock.advance(2)
        bed.transport.setReply { _ in MDBListScriptedTransport.title() }
        #expect(await bed.denial(restarted, id: 2) == nil)
    }

    @Test func insideARunningProcessThePauseFollowsTheMonotonicClock() async throws {
        let bed = try MDBListServiceBed.keyed()
        let gate = bed.service
        bed.failing(with: MDBListScriptedTransport.status(429, retryAfter: 600))
        _ = await bed.titleError(gate)

        // Die Wanduhr springt eine Woche vor: Die monotone Frist ändert sich nicht.
        bed.clock.setWall(bed.clock.now.addingTimeInterval(7 * 86_400))
        #expect(await bed.denial(gate, id: 2) != nil)
        bed.clock.advance(601)
        bed.transport.setReply { _ in MDBListScriptedTransport.title() }
        #expect(await bed.denial(gate, id: 2) == nil)
    }

    @Test func everyPauseIsCappedAt24HoursAndFiveMinutes() async throws {
        let bed = try MDBListServiceBed.keyed()
        let gate = bed.service
        bed.failing(with: MDBListScriptedTransport.status(429, retryAfter: 30 * 86_400))
        _ = await bed.titleError(gate)

        let cap: TimeInterval = 24 * 3_600 + 300
        bed.clock.advance(cap - 1)
        #expect(await bed.denial(gate, id: 2) != nil)
        bed.clock.advance(2)
        bed.transport.setReply { _ in MDBListScriptedTransport.title() }
        #expect(await bed.denial(gate, id: 2) == nil)
    }

    @Test func aRestoredPauseIsCappedFromItsSettingTime() async throws {
        let bed = try MDBListServiceBed.keyed()
        let cap: TimeInterval = 24 * 3_600 + 300
        // Ein (von außen) viel zu langer Datensatz: 10 Tage ab dem Setzen.
        bed.seedState {
            $0.pause = MDBListServerPause(
                until: bed.clock.now.addingTimeInterval(10 * 86_400), setAt: bed.clock.now, isDailyLimit: false
            )
        }
        let gate = bed.service
        bed.clock.advance(cap - 1)
        #expect(await bed.denial(gate) != nil)
        bed.clock.advance(2)
        #expect(await bed.denial(gate) == nil)
    }

    @Test func aServerPauseAlsoStopsAccountCalls() async throws {
        let bed = try MDBListServiceBed.keyed()
        let gate = bed.service
        bed.failing(with: MDBListScriptedTransport.status(429, retryAfter: 600))
        _ = await bed.titleError(gate)

        #expect(await bed.accountDenial(gate, key: bed.key) == .serverPause(until: bed.clock.now.addingTimeInterval(600), isDailyLimit: false))
        #expect(bed.transport.accountCalls == 0)
    }

    @Test func aNewKeyIsUntouchedByTheOldKeysPauseAndRejection() async throws {
        let bed = try MDBListServiceBed.keyed(reply: { _ in MDBListScriptedTransport.account() })
        let gate = bed.service
        bed.seedState {
            $0.isRejected = true
            $0.pause = MDBListServerPause(
                until: bed.clock.now.addingTimeInterval(600), setAt: bed.clock.now, isDailyLimit: true
            )
        }

        // Ein neuer, noch nicht gespeicherter Schlüssel: kein Einfluss, und der alte Zustand bleibt stehen.
        _ = try await gate.gateAccount(key: bed.otherKey).get()
        #expect(bed.transport.accountCalls == 1)
        #expect(bed.accountState?.fingerprint == bed.key.fingerprint)
        #expect(bed.accountState?.isRejected == true)

        // Ist der neue Schlüssel gespeichert, gilt der alte Zustand für ihn nicht mehr.
        bed.keychain.put(mdblistOtherTestKey)
        _ = try await gate.gateAccount(key: bed.otherKey).get()
        #expect(bed.accountState?.fingerprint == bed.otherKey.fingerprint)
        #expect(bed.accountState?.isRejected == false)
        #expect(bed.accountState?.pause == nil)
    }

    @Test func aRateLimitedCandidateKeyPausesOnlyInMemory() async throws {
        let bed = try MDBListServiceBed.keyed(reply: { _ in MDBListScriptedTransport.status(429, retryAfter: 300) })
        let gate = bed.service
        bed.seedState { $0.username = "alt" }

        do { _ = try await gate.gateAccount(key: bed.otherKey).get() } catch {}
        #expect(await bed.accountDenial(gate, key: bed.otherKey) == .serverPause(until: bed.clock.now.addingTimeInterval(300), isDailyLimit: false))
        #expect(bed.transport.accountCalls == 1)
        #expect(bed.accountState?.username == "alt")
        #expect(bed.accountState?.pause == nil)
    }

    // MARK: - Fehler

    @Test func a401RejectsTheKeyAndTitlesStopWhileTheAccountCallStillRuns() async throws {
        let bed = try MDBListServiceBed.keyed()
        let gate = bed.service
        bed.failing(with: MDBListScriptedTransport.status(401))

        #expect(await bed.titleError(gate) == .unauthorized)
        #expect(bed.accountState?.isRejected == true)
        #expect(await bed.denial(gate, id: 2) == .keyRejected)
        #expect(bed.transport.titleCalls == 1)

        // Der Kontoabruf bleibt möglich; gelingt er, ist der Merker weg.
        bed.transport.setReply { _ in MDBListScriptedTransport.account() }
        _ = try await gate.gateAccount(key: bed.key).get()
        #expect(bed.accountState?.isRejected == false)
    }

    @Test func a401AtTheAccountCallRejectsTheKeyToo() async throws {
        let bed = try MDBListServiceBed.keyed(reply: { _ in MDBListScriptedTransport.status(401) })
        let gate = bed.service
        do { _ = try await gate.gateAccount(key: bed.key).get() } catch {}
        #expect(bed.accountState?.isRejected == true)
    }

    @Test func a403AtATitlePausesOnlyThatTitle() async throws {
        let bed = try MDBListServiceBed.keyed()
        let gate = bed.service
        bed.failing(with: MDBListScriptedTransport.status(403))

        #expect(await bed.titleError(gate, id: 1) == .forbidden)
        #expect(bed.accountState?.isRejected != true)
        #expect(await bed.denial(gate, id: 1) == .titleCooldown)
        // Ein anderer Titel geht weiter durch (und scheitert am Transport, nicht am Zugang).
        #expect(await bed.titleError(gate, id: 2) == .forbidden)
        #expect(bed.transport.titleCalls == 2)
    }

    @Test func a403AtTheAccountCallRejectsTheKey() async throws {
        let bed = try MDBListServiceBed.keyed(reply: { _ in MDBListScriptedTransport.status(403) })
        let gate = bed.service
        do { _ = try await gate.gateAccount(key: bed.key).get() } catch {}
        #expect(bed.accountState?.isRejected == true)
    }

    @Test func aFailedTitleIsPausedFor15MinutesAndThenTriedAgain() async throws {
        let bed = try MDBListServiceBed.keyed(reply: { _ in throw MDBListError.network(.timedOut) })
        let gate = bed.service

        #expect(await bed.titleError(gate) == .network(.timedOut))
        #expect(await bed.denial(gate) == .titleCooldown)
        bed.clock.advance(899)
        #expect(await bed.denial(gate) == .titleCooldown)
        bed.clock.advance(2)
        bed.transport.setReply { _ in MDBListScriptedTransport.title() }
        #expect(await bed.denial(gate) == nil)
    }

    @Test func threeFailuresInARowPauseAllTitlesForTenMinutes() async throws {
        let bed = try MDBListServiceBed.keyed(reply: { _ in MDBListScriptedTransport.status(500) })
        let gate = bed.service
        for id in 1...3 { #expect(await bed.titleError(gate, id: id) == .badResponse) }

        #expect(await bed.denial(gate, id: 4) == .generalCooldown)
        #expect(bed.transport.titleCalls == 3)
        bed.clock.advance(599)
        #expect(await bed.denial(gate, id: 4) == .generalCooldown)
        bed.clock.advance(2)
        #expect(await bed.titleError(gate, id: 4) == .badResponse)
        #expect(bed.transport.titleCalls == 4)
    }

    @Test func aSuccessResetsTheFailureCount() async throws {
        let bed = try MDBListServiceBed.keyed(reply: { _ in MDBListScriptedTransport.status(500) })
        let gate = bed.service
        _ = await bed.titleError(gate, id: 1)
        _ = await bed.titleError(gate, id: 2)
        bed.transport.setReply { _ in MDBListScriptedTransport.title() }
        _ = try await bed.title(gate, id: 3)
        bed.transport.setReply { _ in MDBListScriptedTransport.status(500) }
        _ = await bed.titleError(gate, id: 4)
        _ = await bed.titleError(gate, id: 5)

        #expect(await bed.denial(gate, id: 6) == nil)
    }

    @Test func accountFailuresDoNotPauseTitles() async throws {
        let bed = try MDBListServiceBed.keyed(reply: { _ in MDBListScriptedTransport.status(500) })
        let gate = bed.service
        for _ in 1...4 { do { _ = try await gate.gateAccount(key: bed.key).get() } catch {} }
        bed.transport.setReply { _ in MDBListScriptedTransport.title() }
        #expect(await bed.denial(gate) == nil)
    }

    @Test func theTitleCooldownTableIsCapped() async throws {
        let bed = try MDBListServiceBed.keyed(reply: { _ in MDBListScriptedTransport.status(403) })
        let gate = bed.service
        let capacity = MDBListGateRules.titleCooldownCapacity
        for id in 1...(capacity + 5) {
            _ = await bed.titleError(gate, id: id)
            // Jeder Eintrag hat seinen eigenen Ablaufzeitpunkt, sonst gäbe es keinen „ältesten“.
            bed.clock.advance(1)
        }

        // Der älteste Eintrag wurde verdrängt, der jüngste steht noch.
        #expect(await bed.titleError(gate, id: 1) == .forbidden)
        #expect(await bed.denial(gate, id: capacity + 5) == .titleCooldown)
    }
}

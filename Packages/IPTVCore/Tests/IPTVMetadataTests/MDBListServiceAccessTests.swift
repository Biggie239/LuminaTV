import Foundation
import IPTVSync
import Testing
@testable import IPTVMetadata

/// Der eine Zugang zu MDBList (B-909): Tageszähler, Pausen, Reserve, Fehler, Gleichzeitigkeit, verspätete
/// Antworten. Alle Uhren und Wartepunkte sind von Hand gesetzt — nichts wartet wirklich.
@Suite struct MDBListServiceAccessTests {
    // MARK: - Erfolg und Tageszähler

    @Test func aTitleCallCountsOnceAndKeepsTheQuota() async throws {
        let bed = try MDBListServiceBed.keyed()
        let gate = bed.service
        let result = try await bed.title(gate)

        #expect(result.outcome != .notFound)
        #expect(bed.transport.titleCalls == 1)
        #expect(bed.dayCounter == MDBListDayCounter(day: bed.today, count: 1))
        #expect(bed.accountState?.fingerprint == bed.key.fingerprint)
        #expect(bed.accountState?.quota?.remaining == 900)
        #expect(await gate.runningCount == 0)
    }

    @Test func theDeviceLimitHoldsAt300AndCostsNoNetwork() async throws {
        let bed = try MDBListServiceBed.keyed()
        let gate = bed.service
        MDBListDayCounter(day: bed.today, count: 299).write(defaults: bed.defaults)

        _ = try await bed.title(gate, id: 1)
        #expect(bed.dayCounter?.count == 300)
        #expect(await bed.denial(gate, id: 2) == .deviceLimit)
        #expect(bed.transport.titleCalls == 1)
        #expect(bed.dayCounter?.count == 300)
    }

    @Test func theCounterStartsAgainAtUTCMidnight() async throws {
        let bed = try MDBListServiceBed.keyed()
        let gate = bed.service
        let midnight = Date(timeIntervalSince1970: TimeInterval((bed.today + 1) * 86_400))
        bed.clock.setWall(midnight.addingTimeInterval(-5))
        MDBListDayCounter(day: bed.today, count: 300).write(defaults: bed.defaults)
        #expect(await bed.denial(gate) == .deviceLimit)

        bed.clock.setWall(midnight)
        _ = try await bed.title(gate)
        #expect(bed.dayCounter == MDBListDayCounter(day: bed.today, count: 1))
    }

    @Test func aClockSetBackKeepsTheCounterStanding() async throws {
        let bed = try MDBListServiceBed.keyed()
        let gate = bed.service
        MDBListDayCounter(day: bed.today + 3, count: 300).write(defaults: bed.defaults)

        #expect(await bed.denial(gate) == .deviceLimit)
        #expect(bed.dayCounter == MDBListDayCounter(day: bed.today + 3, count: 300))
    }

    @Test func aRestartSeesTheSameCounter() async throws {
        let bed = try MDBListServiceBed.keyed()
        _ = try await bed.title(bed.service)
        let restarted = bed.restartedService()
        #expect(await restarted.dayCount() == 1)
        MDBListDayCounter(day: bed.today, count: 300).write(defaults: bed.defaults)
        #expect(await bed.denial(restarted) == .deviceLimit)
    }

    @Test func theCounterSurvivesClearingTheAccountState() async throws {
        let bed = try MDBListServiceBed.keyed()
        let gate = bed.service
        _ = try await bed.title(gate)
        _ = await gate.disconnect()

        #expect(bed.accountState == nil)
        #expect(bed.dayCounter == MDBListDayCounter(day: bed.today, count: 1))
    }

    @Test func accountCallsNeverCountAndIgnoreLimitAndReserve() async throws {
        let bed = try MDBListServiceBed.keyed(reply: { _ in MDBListScriptedTransport.account() })
        let gate = bed.service
        MDBListDayCounter(day: bed.today, count: 300).write(defaults: bed.defaults)
        bed.seedState { $0.quota = bed.quota(remaining: 3) }

        let account = try await gate.gateAccount(key: bed.key).get()
        #expect(account.username == "erfundener_nutzer")
        #expect(bed.dayCounter == MDBListDayCounter(day: bed.today, count: 300))
        #expect(bed.transport.accountCalls == 1)
        #expect(bed.accountState?.username == "erfundener_nutzer")
    }

    // MARK: - Reserve

    @Test(arguments: [(49, true), (50, false)])
    func theReserveHoldsBelow50(remaining: Int, denied: Bool) async throws {
        let bed = try MDBListServiceBed.keyed()
        let gate = bed.service
        let quota = bed.quota(remaining: remaining)
        bed.seedState { $0.quota = quota }

        let result = await bed.denial(gate)
        #expect(result == (denied ? .reserve(until: quota.resetAt) : nil))
        #expect(bed.transport.titleCalls == (denied ? 0 : 1))
    }

    @Test func aQuotaThatHasExpiredDoesNotHoldTheReserve() async throws {
        let bed = try MDBListServiceBed.keyed()
        let gate = bed.service
        bed.seedState { $0.quota = bed.quota(remaining: 0, resetIn: 60) }
        #expect(await bed.denial(gate) != nil)

        bed.clock.advance(61)
        #expect(await bed.denial(gate) == nil)
    }

    // MARK: - Gleichzeitigkeit und Abbruch

    @Test func threePagesAtOnceRunAtMostTwoAtATime() async throws {
        let bed = try MDBListServiceBed.keyed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let gate = bed.service

        let tasks = (1...3).map { id in Task { try await bed.title(gate, id: id) } }
        await latch.waitForArrivals(2)
        #expect(await mdblistEventually { await gate.waitingCount == 1 })
        #expect(await gate.runningCount == 2)
        #expect(bed.transport.titleCalls == 2)

        await latch.open()
        for task in tasks { _ = try await task.value }
        #expect(bed.transport.titleCalls == 3)
        #expect(bed.transport.peakInFlight == 2)
        #expect(await gate.runningCount == 0)
        #expect(bed.dayCounter?.count == 3)
    }

    @Test func theSameTitleTwiceIsOnlyOneCall() async throws {
        let bed = try MDBListServiceBed.keyed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let gate = bed.service

        let first = Task { try await bed.title(gate, id: 603) }
        await latch.waitForArrivals(1)
        #expect(await bed.denial(gate, id: 603) == .titleInFlight)
        #expect(bed.dayCounter?.count == 1)

        await latch.open()
        _ = try await first.value
        #expect(bed.transport.titleCalls == 1)
    }

    @Test func cancellingWhileWaitingForASlotBooksNothing() async throws {
        let bed = try MDBListServiceBed.keyed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let gate = bed.service

        let busy = (1...2).map { id in Task { try await bed.title(gate, id: id) } }
        await latch.waitForArrivals(2)
        let waiting = Task { try await bed.title(gate, id: 3) }
        #expect(await mdblistEventually { await gate.waitingCount == 1 })

        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
        #expect(await gate.waitingCount == 0)
        #expect(bed.dayCounter?.count == 2)

        await latch.open()
        for task in busy { _ = try await task.value }
        #expect(bed.transport.titleCalls == 2)
        #expect(await gate.runningCount == 0)
    }

    @Test func cancellingDuringTheCallFreesTheSlotAndKeepsTheCounterButNothingElse() async throws {
        let bed = try MDBListServiceBed.keyed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let gate = bed.service

        let task = Task { try await bed.title(gate, id: 603) }
        await latch.waitForArrivals(1)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }

        #expect(await gate.runningCount == 0)
        #expect(bed.dayCounter?.count == 1)
        #expect(bed.accountState == nil)
        bed.transport.setLatch(nil)
        #expect(await bed.denial(gate, id: 603) == nil)
    }

    // MARK: - Verspätete Antworten

    @Test func aLateAnswerAfterAKeyChangeWritesNothing() async throws {
        let bed = try MDBListServiceBed.keyed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let gate = bed.service

        let task = Task { try await bed.title(gate) }
        await latch.waitForArrivals(1)
        bed.keychain.put(mdblistOtherTestKey)
        await latch.open()
        _ = try await task.value

        #expect(bed.accountState == nil)
        #expect(await gate.runningCount == 0)
    }

    @Test func aLateRateLimitAfterAKeyChangeSetsNoPauseForTheNewKey() async throws {
        let bed = try MDBListServiceBed.keyed(reply: { _ in MDBListScriptedTransport.status(429, retryAfter: 600) })
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let gate = bed.service

        let task = Task { await bed.titleError(gate) }
        await latch.waitForArrivals(1)
        bed.keychain.put(mdblistOtherTestKey)
        await latch.open()
        _ = await task.value

        #expect(bed.accountState == nil)
        bed.transport.setLatch(nil)
        bed.transport.setReply { _ in MDBListScriptedTransport.title() }
        let result = try await bed.title(gate, id: 5)
        #expect(result.quota != nil)
    }

    @Test func aTitleCallWithAnOutdatedKeyIsDeniedBeforeTheNetwork() async throws {
        let bed = try MDBListServiceBed.keyed()
        let gate = bed.service
        let stale = await gate.currentScope()
        bed.keychain.put(mdblistOtherTestKey)

        guard case .failure(let error) = await gate.gateTitle(scope: stale) else {
            Issue.record("Der Abruf mit überholtem Nachweis wurde nicht verweigert.")
            return
        }
        #expect(error as? MDBListDenial == .staleKey)
        #expect(bed.transport.titleCalls == 0)
        #expect(bed.dayCounter == nil)
    }

    @Test func anOlderQuotaArrivingLateDoesNotOverwriteANewerOne() async throws {
        let bed = try MDBListServiceBed.keyed()
        let gate = bed.service
        let reset = MDBListScriptedTransport.resetUnix

        bed.transport.setReply { _ in MDBListScriptedTransport.title(remaining: 800, reset: reset + 3_600) }
        _ = try await bed.title(gate, id: 1)
        bed.transport.setReply { _ in MDBListScriptedTransport.title(remaining: 100, reset: reset) }
        _ = try await bed.title(gate, id: 2)

        #expect(bed.accountState?.quota?.remaining == 800)
        #expect(bed.accountState?.quota?.resetAt == Date(timeIntervalSince1970: TimeInterval(reset + 3_600)))
    }

    @Test func atTheSameResetTheSmallerRemainingWins() async throws {
        let bed = try MDBListServiceBed.keyed()
        let gate = bed.service
        bed.transport.setReply { _ in MDBListScriptedTransport.title(remaining: 400) }
        _ = try await bed.title(gate, id: 1)
        bed.transport.setReply { _ in MDBListScriptedTransport.title(remaining: 500) }
        _ = try await bed.title(gate, id: 2)

        #expect(bed.accountState?.quota?.remaining == 400)
    }

    // MARK: - Geheimnis

    @Test func theKeyNeverAppearsInStoredValuesOrErrorsAndNothingStoresIt() async throws {
        let bed = try MDBListServiceBed.keyed()
        let gate = bed.service
        var texts: [String] = []
        for reply in [
            MDBListScriptedTransport.title(), MDBListScriptedTransport.status(429, retryAfter: 5),
            MDBListScriptedTransport.status(401), MDBListScriptedTransport.status(500)
        ] {
            bed.transport.setReply { _ in reply }
            for id in 1...3 {
                do { _ = try await bed.title(gate, id: id) } catch { texts.append("\(error) \(String(reflecting: error))") }
            }
            bed.clock.advance(86_400)
        }
        do { _ = try await gate.gateAccount(key: bed.key).get() } catch { texts.append("\(error)") }

        #expect(!bed.storedText.contains(mdblistTestKey))
        for text in texts { #expect(!text.contains(mdblistTestKey)) }
    }

    // MARK: - Schlüsselnamen

    @Test func theStorageKeysAreFixedAndSurviveTheSourceScopedReset() {
        #expect(MDBListDayCounter.key == "mdblistDayCounter")
        #expect(MDBListAccountStateStorage.key == "mdblistAccountState")
        for name in [MDBListDayCounter.key, MDBListAccountStateStorage.key] {
            #expect(SourceScopedDefaultsReset.preservedKeys.contains(name))
            #expect(!SourceScopedDefaultsReset.matches(name))
        }
    }
}

import Foundation
import IPTVModels
import IPTVSync
import Testing
@testable import IPTVMetadata

/// Zustand, Auffrischen und Abgleich der MDBList-Verbindung (B-909, Plan 8.1).
@Suite struct MDBListServiceStateTests {
    private func fingerprint(_ key: String) -> String { MDBListKeyConfiguration.fingerprint(of: key) }

    // MARK: - Zustand

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func present(_ key: String = mdblistTestKey) -> MDBListKeyConfiguration.Reading {
        .present(.init(apiKey: key))
    }

    private func state(_ key: String = mdblistTestKey, _ configure: (inout MDBListAccountState) -> Void = { _ in }) -> MDBListAccountState {
        var value = MDBListAccountState(fingerprint: fingerprint(key))
        configure(&value)
        return value
    }

    @Test func statusReadsTheKeychainFirst() {
        #expect(MDBListService.status(reading: .absent, accountState: state(), now: now) == .notConnected)
        #expect(MDBListService.status(reading: .unavailable, accountState: state(), now: now) == .unavailable)
    }

    @Test func aKeyWithoutStateIsConnectedWithoutDetails() {
        #expect(MDBListService.status(reading: present(), accountState: nil, now: now)
            == .connected(username: nil, quota: nil, pausedUntil: nil, isDailyLimit: false))
    }

    @Test func aRejectedKeyIsRejected() {
        #expect(MDBListService.status(reading: present(), accountState: state { $0.isRejected = true }, now: now) == .rejected)
    }

    @Test func aStateOfAnotherKeyDoesNotCount() {
        let other = state(mdblistOtherTestKey) {
            $0.isRejected = true
            $0.username = "anderer"
        }
        #expect(MDBListService.status(reading: present(), accountState: other, now: now)
            == .connected(username: nil, quota: nil, pausedUntil: nil, isDailyLimit: false))
    }

    @Test func aQuotaIsShownOnlyWhileItIsValid() {
        let valid = MDBListQuota(limit: 1_000, remaining: 5, resetAt: now.addingTimeInterval(60))
        let expired = MDBListQuota(limit: 1_000, remaining: 5, resetAt: now)
        #expect(MDBListService.status(reading: present(), accountState: state { $0.quota = valid }, now: now)
            == .connected(username: nil, quota: valid, pausedUntil: nil, isDailyLimit: false))
        #expect(MDBListService.status(reading: present(), accountState: state { $0.quota = expired }, now: now)
            == .connected(username: nil, quota: nil, pausedUntil: nil, isDailyLimit: false))
    }

    @Test func aRunningPauseIsShownAndAnEndedOneIsNot() {
        let until = now.addingTimeInterval(600)
        let running = state { $0.pause = MDBListServerPause(until: until, setAt: now, isDailyLimit: true) }
        #expect(MDBListService.status(reading: present(), accountState: running, now: now)
            == .connected(username: nil, quota: nil, pausedUntil: until, isDailyLimit: true))
        #expect(MDBListService.status(reading: present(), accountState: running, now: until)
            == .connected(username: nil, quota: nil, pausedUntil: nil, isDailyLimit: false))
    }

    // MARK: - Auffrischen

    @Test func refreshingTheAccountUpdatesNameAndQuota() async throws {
        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        bed.transport.setReply { _ in MDBListScriptedTransport.account(username: "umbenannt", remaining: 400) }

        await bed.service.refreshAccount()
        #expect(bed.state?.username == "umbenannt")
        #expect(bed.state?.quota?.remaining == 400)
        #expect(bed.dayCounter == nil)
    }

    @Test func refreshingTheAccountNotesARejection() async throws {
        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        bed.transport.setReply { _ in MDBListScriptedTransport.status(401) }

        await bed.service.refreshAccount()
        #expect(await bed.service.status() == .rejected)
    }

    @Test func refreshingWithoutAKeyCostsNoCall() async throws {
        let bed = try MDBListServiceBed()
        await bed.service.refreshAccount()
        #expect(bed.transport.urls.isEmpty)
    }

    // MARK: - Abgleich

    @Test func aKeyArrivingViaICloudCountsOnceAndIsRemembered() async throws {
        let bed = try MDBListServiceBed()
        bed.keychain.put(mdblistTestKey)

        await bed.service.reconcile()
        #expect(bed.generation == 1)
        #expect(bed.lastSeen == fingerprint(mdblistTestKey))

        await bed.service.reconcile()
        #expect(bed.generation == 1)
    }

    @Test func aDifferentKeyDiscardsTheAccountStateButKeepsTheRatings() async throws {
        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        try bed.seed()
        bed.keychain.put(mdblistOtherTestKey)

        await bed.service.reconcile()
        #expect(bed.state == nil)
        #expect(try bed.hasRatings)
        #expect(bed.generation == 2)
        #expect(bed.lastSeen == fingerprint(mdblistOtherTestKey))
    }

    @Test func aKeyVanishingViaICloudCleansUpLikeDisconnecting() async throws {
        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        try bed.seed()
        MDBListDayCounter(day: 20_000, count: 7).write(defaults: bed.defaults)
        bed.keychain.put(nil)

        await bed.service.reconcile()
        #expect(try !bed.hasRatings)
        #expect(bed.state == nil)
        #expect(bed.lastSeen == nil)
        #expect(bed.dayCounter == MDBListDayCounter(day: 20_000, count: 7))
        #expect(bed.generation == 2)

        await bed.service.reconcile()
        #expect(bed.generation == 2)
    }

    @Test func anUnreadableKeychainChangesNothing() async throws {
        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        try bed.seed()
        bed.keychain.failReads = true

        await bed.service.reconcile()
        #expect(try bed.hasRatings)
        #expect(bed.state?.username == "erfundener_nutzer")
        #expect(bed.lastSeen == fingerprint(mdblistTestKey))
        #expect(bed.generation == 1)
        #expect(await bed.service.status() == .unavailable)
    }

    @Test func nothingStoredAndNothingSeenChangesNothing() async throws {
        let bed = try MDBListServiceBed()
        await bed.service.reconcile()
        #expect(bed.generation == 0)
        #expect(bed.lastSeen == nil)
    }

    @Test func aLocalConnectAndDisconnectDoNotCountTwice() async throws {
        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        await bed.service.reconcile()
        #expect(bed.generation == 1)
        _ = await bed.service.disconnect()
        await bed.service.reconcile()
        #expect(bed.generation == 2)
    }

    // MARK: - Geheimnis

    @Test func theKeyNeverAppearsInStoredValuesOutcomesOrErrors() async throws {
        let bed = try MDBListServiceBed()
        var texts: [String] = []
        texts.append("\(await bed.service.connect(mdblistTestKey))")
        texts.append("\(await bed.service.status())")
        bed.transport.setReply { _ in MDBListScriptedTransport.status(401) }
        texts.append("\(await bed.service.connect(mdblistOtherTestKey))")
        await bed.service.refreshAccount()
        texts.append("\(await bed.service.status())")
        texts.append(String(reflecting: MDBListKeyConfiguration.StoredKey(apiKey: mdblistTestKey)))

        #expect(!bed.storedText.contains(mdblistTestKey))
        #expect(!bed.storedText.contains(mdblistOtherTestKey))
        for text in texts {
            #expect(!text.contains(mdblistTestKey))
            #expect(!text.contains(mdblistOtherTestKey))
        }
    }

    // MARK: - Schlüsselname

    @Test func theLastSeenFingerprintKeyIsFixedAndSurvivesTheSourceScopedReset() {
        let name = MDBListService.lastSeenFingerprintKey
        #expect(name == "mdblistLastSeenFingerprint")
        #expect(SourceScopedDefaultsReset.preservedKeys.contains(name))
        #expect(!SourceScopedDefaultsReset.matches(name))
    }

    @Test func thePendingCleanupFlagIsFixedAndSurvivesTheSourceScopedReset() {
        #expect(MDBListService.pendingCleanupKey == "mdblistPendingCleanup")
        #expect(SourceScopedDefaultsReset.preservedKeys.contains(MDBListService.pendingCleanupKey))
        #expect(!SourceScopedDefaultsReset.matches(MDBListService.pendingCleanupKey))
    }
}

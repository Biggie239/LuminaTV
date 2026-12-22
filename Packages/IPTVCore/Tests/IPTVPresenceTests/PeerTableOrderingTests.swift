import Foundation
import Testing
@testable import IPTVPresence

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let own = PresenceDeviceID(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)
private let other = PresenceDeviceID(UUID(uuidString: "00000000-0000-0000-0000-000000000002")!)

private func state(_ activity: PresenceActivity, revision: UInt64) -> PresencePayload {
    PresencePayload(deviceID: other, deviceName: "iPad", activity: activity, revision: revision)
}

private let playing = PresenceActivity.playing(accounts: ["a"], startedAt: t0)

private func busy(_ table: PeerTable, at offset: TimeInterval) -> Bool {
    table.isAccountBusyByOtherDevice("a", now: t0.addingTimeInterval(offset))
}

// MARK: Reihenfolge nach Revision

@Test func lateLocalIdleDoesNotOverwriteNewerCloudPlaying() {
    var table = PeerTable(ownDeviceID: own)
    table.upsert(state(playing, revision: 20), source: .cloud(serverModified: t0.addingTimeInterval(60)))
    let changed = table.upsert(state(.idle, revision: 10), source: .local(receivedAt: t0.addingTimeInterval(120)))
    #expect(changed == false)
    #expect(busy(table, at: 130))
}

@Test func lateCloudPlayingDoesNotOverwriteNewerLocalIdle() {
    var table = PeerTable(ownDeviceID: own)
    table.upsert(state(.idle, revision: 20), source: .local(receivedAt: t0.addingTimeInterval(61)))
    let changed = table.upsert(state(playing, revision: 10), source: .cloud(serverModified: t0.addingTimeInterval(200)))
    #expect(changed == false)
    #expect(busy(table, at: 210) == false)
}

@Test func receiverClockSkewDoesNotAffectOrdering() {
    for receiptOffset in [-3_600.0, 0, 3_600] {
        var table = PeerTable(ownDeviceID: own)
        table.upsert(state(playing, revision: 10), source: .local(receivedAt: t0.addingTimeInterval(receiptOffset)))
        table.upsert(state(.idle, revision: 11), source: .local(receivedAt: t0.addingTimeInterval(receiptOffset - 5)))
        #expect(table.entries[other]?.payload.activity.isIdle == true)
    }
}

@Test func delayedOldLANStateIsDiscarded() {
    var table = PeerTable(ownDeviceID: own)
    table.upsert(state(.idle, revision: 100), source: .local(receivedAt: t0.addingTimeInterval(100)))
    let changed = table.upsert(state(playing, revision: 50), source: .local(receivedAt: t0.addingTimeInterval(110)))
    #expect(changed == false)
    #expect(table.entries[other]?.payload.activity.isIdle == true)
}

@Test func equalRevisionKeepsExistingUnlessExpiryIsLater() {
    var table = PeerTable(ownDeviceID: own)
    let same = state(playing, revision: 5)
    table.upsert(same, source: .local(receivedAt: t0.addingTimeInterval(10)))
    let sameExpiry = table.upsert(same, source: .cloud(serverModified: t0))
    #expect(sameExpiry == false)
    #expect(table.entries[other]?.source == .local(receivedAt: t0.addingTimeInterval(10)))
    let laterExpiry = table.upsert(same, source: .cloud(serverModified: t0.addingTimeInterval(20)))
    #expect(laterExpiry)
    #expect(table.entries[other]?.expiresAt == t0.addingTimeInterval(320))
}

// MARK: Uhrrückstellung mit gespeicherter Revision

@Test func clockRollbackIdleToPlayingStillWins() {
    var table = PeerTable(ownDeviceID: own)
    let clockBefore = t0
    let r1 = PresenceRevisionClock.next(after: nil, now: clockBefore)
    table.upsert(state(.idle, revision: r1), source: .cloud(serverModified: t0))
    // Uhr des Absenders wird eine Stunde zurückgestellt; die gespeicherte Revision hält die Ordnung.
    let r2 = PresenceRevisionClock.next(after: r1, now: clockBefore.addingTimeInterval(-3_600))
    table.upsert(state(playing, revision: r2), source: .cloud(serverModified: t0.addingTimeInterval(5)))
    #expect(r2 > r1)
    #expect(busy(table, at: 10))
}

@Test func clockRollbackPlayingToIdleStillWins() {
    var table = PeerTable(ownDeviceID: own)
    let r1 = PresenceRevisionClock.next(after: nil, now: t0)
    table.upsert(state(playing, revision: r1), source: .local(receivedAt: t0))
    let r2 = PresenceRevisionClock.next(after: r1, now: t0.addingTimeInterval(-3_600))
    table.upsert(state(.idle, revision: r2), source: .local(receivedAt: t0.addingTimeInterval(5)))
    #expect(busy(table, at: 10) == false)
}

@Test func clockRollbackAcrossRestartWithPersistedRevisionStillWins() {
    var table = PeerTable(ownDeviceID: own)
    let persisted = PresenceRevisionClock.next(after: nil, now: t0)
    table.upsert(state(playing, revision: persisted), source: .cloud(serverModified: t0))
    // Neustart: gleicher Speicherstand, Uhr steht jetzt vor dem alten Zeitpunkt.
    let afterRestart = PresenceRevisionClock.next(after: persisted, now: t0.addingTimeInterval(-86_400))
    table.upsert(state(.idle, revision: afterRestart), source: .cloud(serverModified: t0.addingTimeInterval(30)))
    #expect(busy(table, at: 40) == false)
}

@Test func residualCaseLostRevisionAndRolledBackClockHealsAfterExpiry() {
    var table = PeerTable(ownDeviceID: own)
    let old = PresenceRevisionClock.next(after: nil, now: t0)
    table.upsert(state(playing, revision: old), source: .cloud(serverModified: t0))
    // Neuinstallation (gespeicherter Wert weg) und Uhr zurück: neue Revision liegt unter der alten.
    let fresh = PresenceRevisionClock.next(after: nil, now: t0.addingTimeInterval(-86_400))
    #expect(fresh < old)
    let early = table.upsert(state(.idle, revision: fresh), source: .cloud(serverModified: t0.addingTimeInterval(10)))
    #expect(early == false)
    #expect(busy(table, at: 20))
    // Die alte Meldung wird nicht erneuert und verfällt nach 300 s; danach gilt die neue wieder.
    table.prune(now: t0.addingTimeInterval(301))
    let healed = table.upsert(state(.idle, revision: fresh), source: .cloud(serverModified: t0.addingTimeInterval(302)))
    #expect(healed)
    #expect(busy(table, at: 303) == false)
}

// MARK: Revisionsregel

@Test func revisionClockJumpsForwardWithClock() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(PresenceRevisionClock.next(after: nil, now: now) == 1_800_000_000_000)
    #expect(PresenceRevisionClock.next(after: 5, now: now) == 1_800_000_000_000)
}

@Test func revisionClockIsStrictlyMonotonicWithStalledOrRolledBackClock() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var last: UInt64?
    for step in 0..<5 {
        let next = PresenceRevisionClock.next(after: last, now: now.addingTimeInterval(step == 3 ? -9_999 : 0))
        if let last { #expect(next == last + 1) }
        last = next
    }
}

@Test func revisionClockNeverDecreasesAndHandlesDegenerateInput() {
    let big: UInt64 = 9_000_000_000_000
    #expect(PresenceRevisionClock.next(after: big, now: Date(timeIntervalSince1970: 0)) == big + 1)
    #expect(PresenceRevisionClock.next(after: nil, now: Date(timeIntervalSince1970: -5)) == 1)
    #expect(PresenceRevisionClock.next(after: UInt64.max, now: Date()) == UInt64.max)
}

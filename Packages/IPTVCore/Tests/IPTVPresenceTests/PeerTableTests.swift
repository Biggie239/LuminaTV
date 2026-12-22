import Foundation
import Testing
@testable import IPTVPresence

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let own = PresenceDeviceID(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)
private let other = PresenceDeviceID(UUID(uuidString: "00000000-0000-0000-0000-000000000002")!)
private let third = PresenceDeviceID(UUID(uuidString: "00000000-0000-0000-0000-000000000003")!)

private func payload(
    _ id: PresenceDeviceID, _ activity: PresenceActivity, name: String = "iPad", revision: UInt64 = 1
) -> PresencePayload {
    PresencePayload(deviceID: id, deviceName: name, activity: activity, revision: revision)
}

@Test func cloudExpiryUsesServerTimeNotReceipt() {
    var table = PeerTable(ownDeviceID: own)
    let serverModified = t0
    table.upsert(payload(other, .playing(accounts: ["a"], startedAt: t0)), source: .cloud(serverModified: serverModified))
    #expect(table.activePeers(now: t0.addingTimeInterval(299)).count == 1)
    // Abruf erst spät: Die Gültigkeit läuft trotzdem ab Serverzeit.
    #expect(table.activePeers(now: t0.addingTimeInterval(300)).isEmpty)
    #expect(table.entries[other]?.expiresAt == t0.addingTimeInterval(300))
}

@Test func localExpiryUsesReceiptTime() {
    var table = PeerTable(ownDeviceID: own)
    let received = t0.addingTimeInterval(100)
    // Startzeit im Nutzlast liegt weit zurück, zählt für den Verfall nicht.
    table.upsert(payload(other, .playing(accounts: ["a"], startedAt: t0.addingTimeInterval(-9_999))),
                 source: .local(receivedAt: received))
    #expect(table.activePeers(now: received.addingTimeInterval(299)).count == 1)
    #expect(table.activePeers(now: received.addingTimeInterval(300)).isEmpty)
}

@Test func pruneRemovesExpiredOnly() {
    var table = PeerTable(ownDeviceID: own)
    table.upsert(payload(other, .idle), source: .cloud(serverModified: t0))
    table.upsert(payload(third, .idle), source: .local(receivedAt: t0.addingTimeInterval(200)))
    table.prune(now: t0.addingTimeInterval(350))
    #expect(Set(table.entries.keys) == [third])
}

@Test func ownDeviceIsIgnored() {
    var table = PeerTable(ownDeviceID: own)
    let changed = table.upsert(payload(own, .playing(accounts: ["a"], startedAt: t0)), source: .local(receivedAt: t0))
    #expect(changed == false)
    #expect(table.entries.isEmpty)
    #expect(table.isAccountBusyByOtherDevice("a", now: t0) == false)
}

@Test func removeDeletesEntry() {
    var table = PeerTable(ownDeviceID: own)
    table.upsert(payload(other, .idle), source: .local(receivedAt: t0))
    table.remove(other)
    #expect(table.entries.isEmpty)
}

@Test func busyAccountCoversPlaybackAndDownload() {
    var table = PeerTable(ownDeviceID: own)
    table.upsert(payload(other, .playing(accounts: ["a"], startedAt: t0)), source: .local(receivedAt: t0))
    table.upsert(payload(third, .downloading(accounts: ["b"], startedAt: t0)), source: .local(receivedAt: t0))
    #expect(table.isAccountBusyByOtherDevice("a", now: t0))
    // Download gegen Download: Ein anderes Gerät lädt auf "b", unser Download muss warten.
    #expect(table.isAccountBusyByOtherDevice("b", now: t0))
    #expect(table.isAccountBusyByOtherDevice("c", now: t0) == false)
    #expect(table.foreignPlayback(on: "b", now: t0).isEmpty)
    #expect(table.foreignDownload(on: "b", now: t0).map(\.deviceID) == [third])
}

@Test func busyAccountEndsOnExpiryOrIdle() {
    var table = PeerTable(ownDeviceID: own)
    table.upsert(payload(other, .playing(accounts: ["a"], startedAt: t0)), source: .local(receivedAt: t0))
    #expect(table.isAccountBusyByOtherDevice("a", now: t0.addingTimeInterval(301)) == false)
    table.upsert(payload(other, .idle, revision: 2), source: .local(receivedAt: t0.addingTimeInterval(10)))
    #expect(table.isAccountBusyByOtherDevice("a", now: t0.addingTimeInterval(20)) == false)
}

@Test func deviceCanPlayAndDownloadDifferentAccounts() {
    var table = PeerTable(ownDeviceID: own)
    let activity = PresenceActivity(
        playback: PresenceClaim(accounts: ["a"], startedAt: t0),
        download: PresenceClaim(accounts: ["b"], startedAt: t0.addingTimeInterval(5))
    )
    table.upsert(payload(other, activity), source: .local(receivedAt: t0))
    #expect(table.foreignPlayback(on: "a", now: t0).count == 1)
    #expect(table.foreignDownload(on: "a", now: t0).isEmpty)
    #expect(table.foreignDownload(on: "b", now: t0).count == 1)
}

@Test func precedenceLaterStartWins() {
    #expect(PresencePrecedence.shouldYield(ownStart: t0, ownID: own, foreignStart: t0.addingTimeInterval(5), foreignID: other))
    // Einer älteren Wiedergabe weicht man nie, auch nicht mit größerer Kennung.
    #expect(PresencePrecedence.shouldYield(ownStart: t0, ownID: own, foreignStart: t0.addingTimeInterval(-5), foreignID: other) == false)
}

@Test func precedenceTieIsDeterministicAndAntisymmetric() {
    let aYields = PresencePrecedence.shouldYield(ownStart: t0, ownID: own, foreignStart: t0, foreignID: other)
    let bYields = PresencePrecedence.shouldYield(ownStart: t0, ownID: other, foreignStart: t0, foreignID: own)
    #expect(aYields == true)
    #expect(bYields == false)
    #expect(PresencePrecedence.shouldYield(ownStart: t0, ownID: own, foreignStart: t0, foreignID: own) == false)
}

@Test func doubleStartWithinSecondsLeavesExactlyOnePlayer() {
    // Beide sehen die Startzeit des anderen; genau einer weicht.
    for delta in [0.0, 0.4, 2.9] {
        let startA = t0
        let startB = t0.addingTimeInterval(delta)
        let aYields = PresencePrecedence.shouldYield(ownStart: startA, ownID: own, foreignStart: startB, foreignID: other)
        let bYields = PresencePrecedence.shouldYield(ownStart: startB, ownID: other, foreignStart: startA, foreignID: own)
        #expect(aYields != bYields)
    }
}

@Test func playbackOverridingPicksOnlyLaterForeignStarts() {
    var table = PeerTable(ownDeviceID: own)
    table.upsert(payload(other, .playing(accounts: ["a"], startedAt: t0.addingTimeInterval(-10)), name: "Alt"),
                 source: .local(receivedAt: t0))
    #expect(table.playbackOverriding(ownStart: t0, on: "a", now: t0) == nil)
    table.upsert(payload(third, .playing(accounts: ["a"], startedAt: t0.addingTimeInterval(4)), name: "Neu"),
                 source: .local(receivedAt: t0))
    #expect(table.playbackOverriding(ownStart: t0, on: "a", now: t0)?.deviceName == "Neu")
    #expect(table.playbackOverriding(ownStart: t0, on: "zzz", now: t0) == nil)
}

// MARK: - Platzhalter aus yieldRequest (B-860 PR 3b)

@Test func aProvisionalEntryExpiresAfterSixtySecondsAndIsReplacedByTheRealPresence() {
    var table = PeerTable(ownDeviceID: own)
    table.upsert(payload(other, .idle, name: "iPad", revision: 10), source: .local(receivedAt: t0))
    #expect(table.foreignPlayback(on: "a", now: t0).isEmpty)

    // `yieldRequest` des iPads: Platzhalter „spielt `a` seit jetzt“, Name und Revision bleiben.
    let asked = t0.addingTimeInterval(5)
    let placed = table.upsertProvisionalPlayback(deviceID: other, account: "a", receivedAt: asked)
    #expect(placed)
    #expect(table.foreignPlayback(on: "a", now: asked).map(\.deviceName) == ["iPad"])
    #expect(table.foreignPlayback(on: "a", now: asked).first?.startedAt == asked)
    #expect(table.entries[other]?.payload.revision == 10)
    #expect(table.entries[other]?.expiresAt == asked.addingTimeInterval(60))

    // Genau 60 Sekunden, nicht die 300 einer echten Meldung.
    #expect(table.foreignPlayback(on: "a", now: asked.addingTimeInterval(59)).count == 1)
    #expect(table.foreignPlayback(on: "a", now: asked.addingTimeInterval(60)).isEmpty)

    // Ein verspätet zugestellter alter Stand (gleiche Revision, später ablaufend) löscht ihn nicht aus.
    let lateOldState = table.upsert(
        payload(other, .idle, revision: 10), source: .cloud(serverModified: asked.addingTimeInterval(20))
    )
    #expect(!lateOldState)
    #expect(table.foreignPlayback(on: "a", now: asked.addingTimeInterval(30)).count == 1)

    // Die echte Meldung des Geräts (höhere Revision) ersetzt den Platzhalter und gilt wieder 300 Sekunden.
    let real = asked.addingTimeInterval(8)
    let replaced = table.upsert(
        payload(other, .playing(accounts: ["a"], startedAt: asked), revision: 11), source: .local(receivedAt: real)
    )
    #expect(replaced)
    #expect(table.entries[other]?.source == .local(receivedAt: real))
    #expect(table.foreignPlayback(on: "a", now: real.addingTimeInterval(200)).count == 1)
}

@Test func aProvisionalEntryNeedsAKnownForeignDevice() {
    var table = PeerTable(ownDeviceID: own)
    let unknown = table.upsertProvisionalPlayback(deviceID: other, account: "a", receivedAt: t0)
    let ownDevice = table.upsertProvisionalPlayback(deviceID: own, account: "a", receivedAt: t0)
    #expect(!unknown && !ownDevice)
    #expect(table.entries.isEmpty)
}

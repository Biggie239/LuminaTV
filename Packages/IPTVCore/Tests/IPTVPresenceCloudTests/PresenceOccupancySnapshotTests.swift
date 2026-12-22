import Foundation
import Testing
import IPTVPresence
@testable import IPTVPresenceCloud

/// B-860 PR 2c: Wann weicht unsere Wiedergabe einer fremden? (`overridingPlayback`, P1–P4)
@Suite("PresenceOccupancySnapshot – Vorfahrt der Wiedergabe")
struct PresenceOccupancySnapshotTests {
    static let now = Date(timeIntervalSince1970: 1_000_000)
    static let ownID = PresenceDeviceID(UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!)
    static let foreignID = PresenceDeviceID(UUID(uuidString: "00000000-0000-0000-0000-0000000000BB")!)

    static func occupant(
        account: String = "acct", kind: PresenceOccupantKind = .playback,
        deviceID: String = foreignID.description, startedAt: Date, expiresIn: TimeInterval = 300
    ) -> PresenceOccupant {
        PresenceOccupant(
            account: account, kind: kind, deviceID: deviceID, deviceName: "iPad",
            startedAt: startedAt, expiresAt: now.addingTimeInterval(expiresIn)
        )
    }

    static func snapshot(
        _ occupants: [PresenceOccupant], own: PresenceDeviceID = ownID
    ) -> PresenceOccupancySnapshot {
        PresenceOccupancySnapshot(
            ownDeviceID: own.description, occupants: occupants, observedAt: now, revision: 1
        )
    }

    @Test("P1: eine spätere fremde Wiedergabe desselben Kontos verdrängt uns")
    func aLaterForeignPlaybackOnTheSameAccountOverridesOurs() {
        let ownStart = Self.now.addingTimeInterval(-60)
        let foreign = Self.occupant(startedAt: ownStart.addingTimeInterval(30))
        let result = Self.snapshot([foreign]).overridingPlayback(
            account: "acct", ownStart: ownStart, ownDeviceID: Self.ownID, now: Self.now
        )
        #expect(result == foreign)
    }

    @Test("P2: eine frühere fremde Wiedergabe verdrängt nie")
    func anEarlierForeignPlaybackNeverOverridesOurs() {
        let ownStart = Self.now.addingTimeInterval(-60)
        let result = Self.snapshot([Self.occupant(startedAt: ownStart.addingTimeInterval(-30))])
            .overridingPlayback(account: "acct", ownStart: ownStart, ownDeviceID: Self.ownID, now: Self.now)
        #expect(result == nil)
    }

    @Test("P2: Download, anderes Konto, Verfallenes und die eigene Kennung verdrängen nie")
    func downloadsOtherAccountsExpiredAndOwnEntriesNeverOverride() {
        let ownStart = Self.now.addingTimeInterval(-60)
        let later = ownStart.addingTimeInterval(30)
        let snapshot = Self.snapshot([
            Self.occupant(kind: .download, startedAt: later),
            Self.occupant(account: "other", startedAt: later),
            Self.occupant(startedAt: later, expiresIn: -1),
            Self.occupant(deviceID: Self.ownID.description, startedAt: later)
        ])
        #expect(snapshot.overridingPlayback(
            account: "acct", ownStart: ownStart, ownDeviceID: Self.ownID, now: Self.now
        ) == nil)
    }

    @Test("P3: bei Gleichstand weicht aus beiden Perspektiven genau einer")
    func aTieOnStartIsResolvedConsistentlyFromBothSides() {
        let start = Self.now.addingTimeInterval(-60)
        let fromOwn = Self.snapshot([Self.occupant(deviceID: Self.foreignID.description, startedAt: start)])
            .overridingPlayback(account: "acct", ownStart: start, ownDeviceID: Self.ownID, now: Self.now)
        let fromForeign = Self.snapshot(
            [Self.occupant(deviceID: Self.ownID.description, startedAt: start)], own: Self.foreignID
        ).overridingPlayback(account: "acct", ownStart: start, ownDeviceID: Self.foreignID, now: Self.now)
        // Die größere Kennung (BB) gewinnt: AA weicht, BB nicht.
        #expect(fromOwn != nil)
        #expect(fromForeign == nil)
    }

    @Test("P4: eine nicht lesbare Gerätekennung verdrängt nie")
    func anUnparsableDeviceIDNeverOverrides() {
        let ownStart = Self.now.addingTimeInterval(-60)
        let result = Self.snapshot([Self.occupant(deviceID: "kein-uuid", startedAt: ownStart.addingTimeInterval(30))])
            .overridingPlayback(account: "acct", ownStart: ownStart, ownDeviceID: Self.ownID, now: Self.now)
        #expect(result == nil)
    }

    // MARK: B-860 PR 3a — Konflikt beim Start

    @Test func startConflictPrefersPlaybackThenTheEarliestDownloadAndSkipsOwnAndExpired() {
        let early = Self.now.addingTimeInterval(-300)
        let late = Self.now.addingTimeInterval(-100)
        let otherDevice = "00000000-0000-0000-0000-0000000000CC"
        let laterDevice = "00000000-0000-0000-0000-0000000000DD"
        func conflict(_ occupants: [PresenceOccupant]) -> PresenceOccupant? {
            Self.snapshot(occupants).startConflict(account: "acct", ownDeviceID: Self.ownID, now: Self.now)
        }

        // Wiedergabe schlägt Download, auch wenn der Download früher begann.
        let playback = Self.occupant(startedAt: late)
        let download = Self.occupant(kind: .download, deviceID: otherDevice, startedAt: early)
        #expect(conflict([download, playback]) == playback)
        // Ohne Wiedergabe: der früheste Download; bei Gleichstand die kleinere Kennung.
        let laterDownload = Self.occupant(kind: .download, deviceID: laterDevice, startedAt: late)
        #expect(conflict([laterDownload, download]) == download)
        let tieA = Self.occupant(kind: .download, deviceID: otherDevice, startedAt: early)
        let tieB = Self.occupant(kind: .download, deviceID: laterDevice, startedAt: early)
        #expect(conflict([tieB, tieA]) == tieA)
        // Eigene Kennung, anderes Konto, Verfallenes und eine unlesbare Kennung zählen nie.
        #expect(conflict([
            Self.occupant(deviceID: Self.ownID.description, startedAt: early),
            Self.occupant(account: "other", startedAt: early),
            Self.occupant(startedAt: early, expiresIn: -1),
            Self.occupant(deviceID: "kein-uuid", startedAt: early)
        ]) == nil)
        #expect(conflict([]) == nil)
        // Ein verfallener Treffer verdeckt keinen gültigen dahinter.
        let valid = Self.occupant(kind: .download, deviceID: otherDevice, startedAt: late)
        #expect(conflict([Self.occupant(startedAt: early, expiresIn: -1), valid]) == valid)
    }
}

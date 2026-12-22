import Foundation
import os
import Testing
@testable import IPTVPlayer_iOS
import IPTVPlayerSession
import IPTVPresence
import IPTVPresenceCloud

/// B-860 PR 3b: Die Bitte um Vorfahrt im lokalen Netz, so wie der **echte** `PlaybackPresencePublisher` sie
/// beantwortet (Empfänger) und absetzt (Sender). Die Ports dahinter sind Fakes; die Wartezeit ist ein Fake-Schlaf,
/// der nur anderen Tasks Gelegenheit gibt zu laufen (keine Zeit als Synchronisation).
///
/// Namensliste:
///   aYieldRequestBecomesAProvisionalPlaybackAndIsAnsweredGrantedWhenOwnActivityEnds
///   aYieldRequestBecomesAProvisionalPlaybackAndIsAnsweredGrantedWhenOwnDownloadEnds
///   aYieldRequestForAnUnusedAccountIsNotApplicable
///   aYieldRequestFromAnUnknownOrExpiredPeerIsRefused
///   aYieldRequestIsRefusedWhenOwnActivityPersistsPastTheDeadline
///   theConflictFoundBeforeTheStartIsTheTargetOfTheYieldRequest
@Suite struct PublisherYieldHostedTests {
    private static let account = "acct"
    private static let origin = Date(timeIntervalSince1970: 1_800_000_000)
    private static let peer = PresenceDeviceID(UUID(uuidString: "00000000-0000-0000-0000-0000000000BB")!)

    /// Steuerung und Mitschnitt der Ports.
    private struct IngestCall: Sendable {
        let device: PresenceDeviceID
        let account: String
        let date: Date
    }

    private struct YieldCall: Sendable {
        let device: PresenceDeviceID
        let account: String
    }

    private final class Probe: Sendable {
        let ingestCalls = OSAllocatedUnfairLock<[IngestCall]>(initialState: [])
        let ingestResult = OSAllocatedUnfairLock<Bool>(initialState: true)
        let sleeps = OSAllocatedUnfairLock<Int>(initialState: 0)
        let downloadActive = OSAllocatedUnfairLock<Bool>(initialState: false)
        let onSleep = OSAllocatedUnfairLock<(@Sendable (Int) -> Void)?>(initialState: nil)
        let yieldCalls = OSAllocatedUnfairLock<[YieldCall]>(initialState: [])
        let claims = OSAllocatedUnfairLock<Int>(initialState: 0)

        func ports() -> PlaybackPresencePublisher.Ports {
            .init(
                account: { _ in PublisherYieldHostedTests.account },
                setOwnPlayback: { [self] _, _ in
                    claims.withLock { $0 += 1 }
                    return true
                },
                fetchAtPlaybackStart: {},
                occupancyUpdates: { AsyncStream { $0.finish() } },
                clock: { PublisherYieldHostedTests.origin },
                ingestProvisional: { [self] device, account, date in
                    ingestCalls.withLock { $0.append(IngestCall(device: device, account: account, date: date)) }
                    return ingestResult.withLock { $0 }
                },
                ownDownloadActive: { [self] _ in downloadActive.withLock { $0 } },
                requestYieldFromDevice: { [self] device, account, _ in
                    yieldCalls.withLock { $0.append(YieldCall(device: device, account: account)) }
                    return .granted
                },
                sleep: { [self] _ in
                    let number = sleeps.withLock { value -> Int in
                        value += 1
                        return value
                    }
                    onSleep.withLock { $0 }?(number)
                    // Nur damit andere Tasks (die Ereignisschleife des Publishers) laufen können.
                    try await Task.sleep(for: .milliseconds(1))
                }
            )
        }
    }

    /// Bringt eine Wiedergabe-Sperre auf dem Konto ins Buch des Publishers und wartet, bis es steht.
    private func publisherHolding(_ probe: Probe) async -> (PlaybackPresencePublisher, UUID) {
        let publisher = PlaybackPresencePublisher(ports: probe.ports())
        let sourceID = UUID()
        publisher.holdDidBegin(sourceID: sourceID)
        for _ in 0..<2_000 where probe.claims.withLock({ $0 }) == 0 { await Task.yield() }
        return (publisher, sourceID)
    }

    @Test func aYieldRequestBecomesAProvisionalPlaybackAndIsAnsweredGrantedWhenOwnActivityEnds() async throws {
        let probe = Probe()
        let (publisher, sourceID) = await publisherHolding(probe)
        // Beim dritten Warten weicht der Player (seine Sperre endet), wie nach dem Platzhalter über 2c.
        probe.onSleep.withLock { $0 = { number in if number == 3 { publisher.holdDidEnd(sourceID: sourceID) } } }

        let result = await publisher.handleYieldRequest(account: Self.account, from: Self.peer)

        #expect(result == .granted)
        let calls = probe.ingestCalls.withLock { $0 }
        #expect(calls.count == 1, "Der Platzhalter wird genau einmal eingetragen, bevor gewartet wird.")
        #expect(calls.first?.device == Self.peer)
        #expect(calls.first?.account == Self.account)
        #expect(calls.first?.date == Self.origin, "Die Startzeit des Platzhalters ist der Eingang der Bitte.")
        #expect(probe.sleeps.withLock { $0 } >= 3)
    }

    @Test func aYieldRequestBecomesAProvisionalPlaybackAndIsAnsweredGrantedWhenOwnDownloadEnds() async throws {
        // Apple TV hat keine Downloads; auf dem iPhone/iPad endet der Anspruch, sobald der Koordinator pausiert hat.
        let probe = Probe()
        probe.downloadActive.withLock { $0 = true }
        probe.onSleep.withLock { $0 = { [probe] number in if number == 2 { probe.downloadActive.withLock { $0 = false } } } }
        let publisher = PlaybackPresencePublisher(ports: probe.ports())

        let result = await publisher.handleYieldRequest(account: Self.account, from: Self.peer)

        #expect(result == .granted)
        #expect(probe.ingestCalls.withLock { $0.count } == 1)
    }

    @Test func aYieldRequestForAnUnusedAccountIsNotApplicable() async throws {
        let probe = Probe()
        let publisher = PlaybackPresencePublisher(ports: probe.ports())

        let result = await publisher.handleYieldRequest(account: Self.account, from: Self.peer)

        #expect(result == .notApplicable)
        #expect(probe.ingestCalls.withLock { $0.isEmpty }, "Ohne eigene Aktivität gibt es nichts einzutragen.")
        #expect(probe.sleeps.withLock { $0 } == 0)
    }

    @Test func aYieldRequestFromAnUnknownOrExpiredPeerIsRefused() async throws {
        let probe = Probe()
        probe.ingestResult.withLock { $0 = false }
        let (publisher, _) = await publisherHolding(probe)

        let result = await publisher.handleYieldRequest(account: Self.account, from: Self.peer)

        #expect(result == .refused)
        #expect(probe.ingestCalls.withLock { $0.count } == 1)
        #expect(probe.sleeps.withLock { $0 } == 0, "Ohne eintragbaren Platzhalter wird nicht gewartet.")
    }

    @Test func aYieldRequestIsRefusedWhenOwnActivityPersistsPastTheDeadline() async throws {
        // Ein Bild-in-Bild-Fenster hält die Engine: Die Sperre endet nicht, die Frist läuft ab.
        let probe = Probe()
        let (publisher, _) = await publisherHolding(probe)

        let result = await publisher.handleYieldRequest(account: Self.account, from: Self.peer)

        #expect(result == .refused)
        // 2,5 s in 50-ms-Schritten.
        #expect(probe.sleeps.withLock { $0 } == 50)
    }

    @Test func theConflictFoundBeforeTheStartIsTheTargetOfTheYieldRequest() async throws {
        let probe = Probe()
        let sourceID = UUID()
        let ownID = PresenceDeviceID(UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!)
        let snapshot = PresenceOccupancySnapshot(
            ownDeviceID: ownID.description,
            occupants: [
                PresenceOccupant(
                    account: Self.account, kind: .playback, deviceID: Self.peer.description, deviceName: "iPad",
                    startedAt: Self.origin.addingTimeInterval(-60), expiresAt: Self.origin.addingTimeInterval(240)
                )
            ],
            observedAt: Self.origin, revision: 1
        )
        var ports = probe.ports()
        ports = .init(
            account: ports.account, setOwnPlayback: ports.setOwnPlayback,
            fetchAtPlaybackStart: ports.fetchAtPlaybackStart, occupancyUpdates: ports.occupancyUpdates,
            clock: ports.clock, currentOccupancy: { snapshot }, startFetchDeadline: .milliseconds(10),
            requestYieldFromDevice: ports.requestYieldFromDevice, sleep: ports.sleep
        )
        let publisher = PlaybackPresencePublisher(ports: ports)

        // Ohne vorherigen Hinweis kennt der Sender kein Ziel.
        #expect(await publisher.requestYield(forSource: sourceID) == .unreachable)
        #expect(probe.yieldCalls.withLock { $0.isEmpty })

        let lookup = await publisher.startLookup(forSource: sourceID, knownAccount: Self.account)
        #expect(lookup.foreign?.deviceName == "iPad")

        #expect(await publisher.requestYield(forSource: sourceID) == .granted)
        let calls = probe.yieldCalls.withLock { $0 }
        #expect(calls.count == 1)
        #expect(calls.first?.device == Self.peer)
        #expect(calls.first?.account == Self.account)
    }
}

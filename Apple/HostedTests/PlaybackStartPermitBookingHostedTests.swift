import Foundation
import os
import Testing
@testable import IPTVPlayer_iOS
import IPTVModels
import IPTVPlayerSession
import IPTVPresence
import IPTVPresenceCloud

/// Das Buchen eines gebundenen Beginns **erst nach der Annahme** durch das Center (B-907 PR 3b):
/// Paarungsstapel, Auskunft ohne vorläufigen Zustand, Kontoauskunft, Untergrenze.
///
/// **Namensliste dieser Datei:**
/// - `P1-2`  `aPendingBoundBeginIsInvisibleToTheStartAssessmentAndTheYieldReceiver`
/// - `P2-1`  `aForeignAssessedAccountIsLeftForItsOwnerStart`
/// - `P2-2`  `aRejectedBeginDoesNotHideAConfirmedPlaybackOnTheSameSource`
/// - `Paarung`  `anEndPairsWithItsOwnBeginEvenIfAnEarlierOneWasRejected`
/// - `T12f`  `anAcceptedBeginConsumesTheTakeoverFloorAndARejectedOneLeavesIt`
@Suite struct PlaybackStartPermitBookingHostedTests {
    typealias Probe = PlaybackStartPermitHostedTests.Probe

    private func until(_ what: String, _ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
        for _ in 0..<5_000 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
        Issue.record("\(what) trat nicht ein", sourceLocation: sourceLocation)
    }

    /// Lässt die serielle Ereignisschleife des Publishers abarbeiten, was eingereiht ist.
    private func drain() async {
        for _ in 0..<200 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(20))
    }

    /// **P1-2 (Apple-TV-Verdrahtung):** A hängt am Schreibtor des Ports; B fragt die Auskunft ab, und im Stand
    /// steht eine fremde Wiedergabe. B sieht keine Sperre (A ist nicht gebucht), bekommt den Fremdhinweis, und der
    /// Empfänger einer Vorfahrtbitte hält sich für unbeteiligt. Nach Widerruf bleibt das Buch leer.
    @Test func aPendingBoundBeginIsInvisibleToTheStartAssessmentAndTheYieldReceiver() async {
        let probe = Probe()
        probe.gatedWriteCall.withLock { $0 = 1 }
        probe.occupancyByCall.withLock {
            $0[1] = PlaybackStartPermitHostedTests.playbackSnapshot(
                account: "acct", device: PlaybackStartPermitHostedTests.foreignID,
                startedAt: PlaybackStartPermitHostedTests.origin.addingTimeInterval(-60)
            )
        }
        let publisher = PlaybackPresencePublisher(ports: probe.ports())
        let controller = DownloadUIController.presenceOnly(publisher: publisher)
        let startA = PlaybackStartPermitSource()

        _ = await controller.beginHold(UUID(), startA.permit())
        await until("As Beginn hängt am Center") { probe.writeCalls.withLock { $0 } == 1 }
        let assessment = await controller.assessForPlayback(UUID(), PlaybackStartPermitSource().permit())

        #expect(assessment.ownHoldCount == 0, "Der vorläufige Beginn zählt nicht.")
        #expect(assessment.foreign?.kind == .playback)
        #expect(PlaybackStartGate.decide(assessment) == .askForeignPlayback(deviceName: "Gerät"))
        let answer = await publisher.handleYieldRequest(account: "acct", from: PresenceDeviceID())
        #expect(answer == .notApplicable)

        startA.revoke()
        await probe.writeGate.open()
        await drain()
        #expect(await publisher.ledger.isEmpty, "Nach Widerruf bleibt das Buch leer.")
    }

    /// **P2-1:** Bs Kontoauskunft (ohne `knownAccount`) liegt in der Tabelle, bevor As älterer Beginn auf
    /// derselben Quelle läuft. A lässt sie stehen und fragt selbst; B verbraucht seinen Eintrag ohne neuen Abruf.
    @Test func aForeignAssessedAccountIsLeftForItsOwnerStart() async {
        let probe = Probe()
        probe.accounts.withLock { $0 = ["acctB", "acctA"] }
        let publisher = PlaybackPresencePublisher(ports: probe.ports())
        let source = UUID()
        let startA = PlaybackStartPermitSource()
        let startB = PlaybackStartPermitSource()

        _ = await publisher.startLookup(forSource: source, permit: startB.permit())
        publisher.holdDidBegin(sourceID: source, permit: startA.permit())
        await until("A schreibt") { probe.writes.withLock { $0.count } == 1 }
        publisher.holdDidBegin(sourceID: source, permit: startB.permit())
        await until("B schreibt") { probe.writes.withLock { $0.count } == 2 }

        let writes = probe.writes.withLock { $0 }
        #expect(probe.accountCalls.withLock { $0 } == 2, "B hat seinen Eintrag verbraucht.")
        if writes.count == 2 {
            #expect(writes[0]?.accounts == ["acctA"], "A hat Bs Konto nicht genommen.")
            #expect(writes[1]?.accounts == ["acctA", "acctB"])
        }
    }

    /// **P2-2:** A ist angenommen; B (gebunden, dieselbe Quelle) wird am Schreibtor widerrufen und abgelehnt.
    /// Eine danach eintreffende Fremdwiedergabe verdrängt A trotzdem. Bs Ende schreibt nichts.
    @Test func aRejectedBeginDoesNotHideAConfirmedPlaybackOnTheSameSource() async {
        let probe = Probe()
        probe.gatedWriteCall.withLock { $0 = 2 }
        let publisher = PlaybackPresencePublisher(ports: probe.ports())
        let source = UUID()
        let startB = PlaybackStartPermitSource()

        publisher.holdDidBegin(sourceID: source, permit: .unconditional)
        await until("A ist gebucht, die Beobachtung läuft") {
            probe.writes.withLock { $0.count } == 1 && probe.observations.withLock { $0.count } == 1
        }
        let seen = OSAllocatedUnfairLock<[PlaybackDisplacement?]>(initialState: [])
        let stream = await publisher.displacementUpdates(sourceID: source)
        let collector = Task { for await value in stream { seen.withLock { $0.append(value) } } }
        defer { collector.cancel() }
        publisher.holdDidBegin(sourceID: source, permit: startB.permit())
        await until("B hängt am Center") { probe.writeCalls.withLock { $0 } == 2 }
        startB.revoke()
        await probe.writeGate.open()
        await drain()

        _ = probe.observations.withLock {
            $0.last?.yield(PlaybackStartPermitHostedTests.playbackSnapshot(
                account: "acct", device: PlaybackStartPermitHostedTests.foreignID,
                startedAt: PlaybackStartPermitHostedTests.origin.addingTimeInterval(100)
            ))
        }
        await until("A wird trotz Bs abgelehntem Beginn verdrängt") { seen.withLock { $0.contains { $0 != nil } } }

        publisher.holdDidEnd(sourceID: source)
        await drain()
        #expect(probe.writeCalls.withLock { $0 } == 2, "Bs Ende schreibt nicht.")
        #expect(await publisher.ledger.ownHoldCount(account: "acct") == 1, "As Buchung bleibt.")
    }

    /// **Paarung:** A (gebunden) wird abgelehnt, B (ungebunden) angenommen, B beendet. Das Ende nimmt Bs eigenen
    /// Eintrag ab — die Buchung verschwindet —, As Ende danach schreibt nichts.
    @Test func anEndPairsWithItsOwnBeginEvenIfAnEarlierOneWasRejected() async {
        let probe = Probe()
        probe.gatedWriteCall.withLock { $0 = 1 }
        let publisher = PlaybackPresencePublisher(ports: probe.ports())
        let source = UUID()
        let startA = PlaybackStartPermitSource()

        publisher.holdDidBegin(sourceID: source, permit: startA.permit())
        await until("A hängt am Center") { probe.writeCalls.withLock { $0 } == 1 }
        publisher.holdDidBegin(sourceID: source, permit: .unconditional)
        startA.revoke()
        await probe.writeGate.open()
        await until("B ist gebucht") { probe.writes.withLock { $0.count } == 1 }

        publisher.holdDidEnd(sourceID: source)
        await until("Bs Ende schreibt idle") { probe.writes.withLock { $0.count } == 2 }
        #expect(await publisher.ledger.isEmpty, "B ist nicht mehr gebucht.")

        publisher.holdDidEnd(sourceID: source)
        await drain()
        #expect(probe.writeCalls.withLock { $0 } == 3, "As Ende schreibt nichts: zwei Beginne, ein Ende des Gebuchten.")
    }

    private func publisherWithTakeoverFloor(_ probe: Probe) async -> (PlaybackPresencePublisher, Date) {
        probe.accounts.withLock { $0 = ["X"] }
        let publisher = PlaybackPresencePublisher(ports: probe.ports())
        let source = UUID()
        publisher.holdDidBegin(sourceID: source, permit: .unconditional)
        await until("X ist gebucht, die Beobachtung läuft") {
            probe.writes.withLock { $0.count } == 1 && probe.observations.withLock { $0.count } == 1
        }
        let foreignStart = PlaybackStartPermitHostedTests.origin.addingTimeInterval(100)
        _ = probe.observations.withLock {
            $0.last?.yield(PlaybackStartPermitHostedTests.playbackSnapshot(
                account: "X", device: PlaybackStartPermitHostedTests.foreignID, startedAt: foreignStart
            ))
        }
        await drain()
        publisher.holdDidEnd(sourceID: source)
        await until("X ist wieder frei") { probe.writes.withLock { $0.count } == 2 }
        return (publisher, foreignStart.addingTimeInterval(PlaybackPresenceLedger.takeoverMargin))
    }

    /// **T12f:** Eine Übernahme-Untergrenze besteht. Ein angenommener gebundener Beginn startet an ihr; ein
    /// abgelehnter lässt sie unberührt, der nächste Beginn startet noch an ihr.
    @Test func anAcceptedBeginConsumesTheTakeoverFloorAndARejectedOneLeavesIt() async {
        let acceptedProbe = Probe()
        let (accepting, floor) = await publisherWithTakeoverFloor(acceptedProbe)
        accepting.holdDidBegin(sourceID: UUID(), permit: PlaybackStartPermitSource().permit())
        await until("Der gebundene Beginn ist angenommen") { acceptedProbe.writes.withLock { $0.count } == 3 }
        let acceptedClaim: PresenceClaim? = acceptedProbe.writes.withLock { $0.last } ?? nil
        #expect(acceptedClaim?.startedAt(for: "X") == floor, "Angenommen: Start gleich Untergrenze.")

        let rejectedProbe = Probe()
        let (rejecting, sameFloor) = await publisherWithTakeoverFloor(rejectedProbe)
        rejectedProbe.rejectAll.withLock { $0 = true }
        rejecting.holdDidBegin(sourceID: UUID(), permit: PlaybackStartPermitSource().permit())
        await until("Der abgelehnte Beginn wurde versucht") { rejectedProbe.writeCalls.withLock { $0 } == 3 }
        rejectedProbe.rejectAll.withLock { $0 = false }
        rejecting.holdDidBegin(sourceID: UUID(), permit: .unconditional)
        await until("Der nächste Beginn schreibt") { rejectedProbe.writes.withLock { $0.count } == 3 }
        let nextClaim: PresenceClaim? = rejectedProbe.writes.withLock { $0.last } ?? nil
        #expect(nextClaim?.startedAt(for: "X") == sameFloor, "Abgelehnt: Die Untergrenze bleibt für den nächsten.")
    }
}

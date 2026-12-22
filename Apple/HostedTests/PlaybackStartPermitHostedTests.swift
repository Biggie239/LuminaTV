import Foundation
import os
import Testing
@testable import IPTVPlayer_iOS
import IPTVModels
import IPTVPlayerSession
import IPTVPresence
import IPTVPresenceCloud

/// Die Aufrufformen der Hosted-Tests vor B-907 PR 3b: ungebunden. Es gibt sie nur im Testziel; in der App
/// steht die Freigabe immer ausdrücklich da.
extension PlaybackPresencePublisher {
    nonisolated func holdDidBegin(sourceID: UUID) {
        holdDidBegin(sourceID: sourceID, permit: .unconditional)
    }

    func startLookup(
        forSource sourceID: UUID, knownAccount: String? = nil, skipForeign: Bool = false
    ) async -> StartLookup {
        await startLookup(
            forSource: sourceID, knownAccount: knownAccount, skipForeign: skipForeign, permit: .unconditional
        )
    }

    func requestYield(forSource sourceID: UUID) async -> PlaybackYieldOutcome {
        await requestYield(forSource: sourceID, permit: .unconditional)
    }
}

/// Die Startfreigabe im Publisher und im Vorab-Satz (B-907 PR 3b, S4 und S10).
///
/// **Namensliste dieser Datei:**
/// - `T12`  `aRevokedPermitAtTheAccountLookupBooksNothingAndTheEndPairsWithItsEntry`
/// - `T12b` `aRejectedClaimBooksNothingAndLeavesTheLedgerUntouched`
/// - `T12c` `aForeignPlaybackDuringAPendingBoundBeginLeavesTheLedgerUntouched`
/// - `T12d` `aDiscardedLookupNeverRedirectsTheYieldRequestOfTheNewerStart`
/// - `T12e` `aProvisionalBoundBeginIsNeverDisplacedForItsSubscribers`
/// - `T13`  `aRevokedPermitReturnsAtOnceWithoutAPendingPrompt`, `aValidPermitShowsThePromptAndWaitsForAcknowledgement`
@Suite struct PlaybackStartPermitHostedTests {
    static let ownID = "00000000-0000-0000-0000-0000000000AA"
    static let foreignID = "00000000-0000-0000-0000-0000000000BB"
    static let origin = Date(timeIntervalSince1970: 1_800_000_000)

    actor Gate {
        private var isOpen = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        func wait() async {
            if isOpen { return }
            await withCheckedContinuation { waiters.append($0) }
        }
        func open() {
            isOpen = true
            let pending = waiters
            waiters = []
            pending.forEach { $0.resume() }
        }
    }

    final class Probe: Sendable {
        let writes = OSAllocatedUnfairLock<[PresenceClaim?]>(initialState: [])
        let accountCalls = OSAllocatedUnfairLock<Int>(initialState: 0)
        let writeCalls = OSAllocatedUnfairLock<Int>(initialState: 0)
        let fetches = OSAllocatedUnfairLock<Int>(initialState: 0)
        let observations = OSAllocatedUnfairLock<[AsyncStream<PresenceOccupancySnapshot>.Continuation]>(initialState: [])
        let accountGate = Gate()
        let writeGate = Gate()
        /// Nummer (1-basiert) des Konto-Aufrufs bzw. Schreibaufrufs, der am Tor hängt; 0 = keiner.
        let gatedAccountCall = OSAllocatedUnfairLock<Int>(initialState: 0)
        let gatedWriteCall = OSAllocatedUnfairLock<Int>(initialState: 0)
        let accounts = OSAllocatedUnfairLock<[String]>(initialState: ["acct"])
        /// Antwort des Centers für ungebundene und gültige Freigaben; widerrufene lehnt der Port ab, wie das Center.
        let rejectAll = OSAllocatedUnfairLock<Bool>(initialState: false)
        /// Belegungsstand je Aufruf von `currentOccupancy` (1-basiert) und das Tor, das einen Aufruf **nach dem
        /// Lesen seines Standes** anhält (ein später Rücklauf mit altem Stand).
        let occupancyByCall = OSAllocatedUnfairLock<[Int: PresenceOccupancySnapshot]>(initialState: [:])
        let occupancyReads = OSAllocatedUnfairLock<Int>(initialState: 0)
        let gatedOccupancyCall = OSAllocatedUnfairLock<Int>(initialState: 0)
        let occupancyGate = Gate()
        let yieldTargets = OSAllocatedUnfairLock<[PresenceDeviceID]>(initialState: [])

        func ports() -> PlaybackPresencePublisher.Ports {
            .init(
                account: { [self] _ in
                    let number = accountCalls.withLock { value -> Int in
                        value += 1
                        return value
                    }
                    if gatedAccountCall.withLock({ $0 }) == number { await accountGate.wait() }
                    let list = accounts.withLock { $0 }
                    return list[min(number, list.count) - 1]
                },
                setOwnPlayback: { [self] claim, permit in
                    let number = writeCalls.withLock { value -> Int in
                        value += 1
                        return value
                    }
                    if gatedWriteCall.withLock({ $0 }) == number { await writeGate.wait() }
                    if rejectAll.withLock({ $0 }) || !permit.isValid { return false }
                    writes.withLock { $0.append(claim) }
                    return true
                },
                fetchAtPlaybackStart: { [self] in fetches.withLock { $0 += 1 } },
                occupancyUpdates: { [self] in
                    let (stream, continuation) = AsyncStream.makeStream(
                        of: PresenceOccupancySnapshot.self, bufferingPolicy: .bufferingNewest(1)
                    )
                    observations.withLock { $0.append(continuation) }
                    return stream
                },
                clock: { PlaybackStartPermitHostedTests.origin },
                currentOccupancy: { [self] in
                    let number = occupancyReads.withLock { value -> Int in
                        value += 1
                        return value
                    }
                    let snapshot = occupancyByCall.withLock { $0[number] }
                    if gatedOccupancyCall.withLock({ $0 }) == number { await occupancyGate.wait() }
                    return snapshot
                },
                requestYieldFromDevice: { [self] device, _, _ in
                    yieldTargets.withLock { $0.append(device) }
                    return .granted
                }
            )
        }
    }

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

    /// **T12:** Der Widerruf fällt in die Kontoauskunft. Der Beginn bucht nichts (kein Schreiben); sein
    /// Ende nimmt genau den `nil`-Eintrag ab und schreibt nicht. Ein ungebundenes Paar danach schreibt
    /// genau zwei Mal: Claim und idle.
    @Test func aRevokedPermitAtTheAccountLookupBooksNothingAndTheEndPairsWithItsEntry() async {
        let probe = Probe()
        probe.gatedAccountCall.withLock { $0 = 1 }
        let publisher = PlaybackPresencePublisher(ports: probe.ports())
        let source = UUID()
        let permitSource = PlaybackStartPermitSource()

        publisher.holdDidBegin(sourceID: source, permit: permitSource.permit())
        await until("Die Kontoauskunft ist betreten") { probe.accountCalls.withLock { $0 } == 1 }
        permitSource.revoke()
        await probe.accountGate.open()
        publisher.holdDidEnd(sourceID: source)
        publisher.holdDidBegin(sourceID: source, permit: .unconditional)
        await until("Der ungebundene Beginn schreibt") { probe.writes.withLock { $0.count } == 1 }
        publisher.holdDidEnd(sourceID: source)
        await until("Das Ende schreibt idle") { probe.writes.withLock { $0.count } == 2 }
        await drain()

        let writes = probe.writes.withLock { $0 }
        #expect(writes.count == 2, "Genau zwei Schreibaufrufe: Claim und idle.")
        if writes.count == 2 {
            #expect(writes[0]?.accounts == ["acct"])
            #expect(writes[1] == nil)
        }
        #expect(probe.writeCalls.withLock { $0 } == 2)
        #expect(await publisher.ledger.isEmpty)
    }

    /// **T12b:** Das Center lehnt einen gebundenen, gültigen Beginn ab. Nichts wird gebucht: Das Buch bleibt
    /// gleich dem Stand davor, kein Abruf, kein Beobachten, und das Ende schreibt nicht.
    @Test func aRejectedClaimBooksNothingAndLeavesTheLedgerUntouched() async {
        let probe = Probe()
        probe.rejectAll.withLock { $0 = true }
        let publisher = PlaybackPresencePublisher(ports: probe.ports())
        let source = UUID()
        let before = await publisher.ledger

        publisher.holdDidBegin(sourceID: source, permit: PlaybackStartPermitSource().permit())
        await until("Das Schreiben wurde versucht") { probe.writeCalls.withLock { $0 } == 1 }
        await drain()

        #expect(await publisher.ledger == before, "Das Buch ist unverändert.")
        #expect(probe.fetches.withLock { $0 } == 0)
        #expect(probe.observations.withLock { $0.isEmpty }, "Es wird nicht beobachtet.")

        publisher.holdDidEnd(sourceID: source)
        await drain()
        #expect(probe.writeCalls.withLock { $0 } == 1, "Das Ende schreibt nicht.")
    }

    /// **T12c:** Konto A meldet. Ein gebundener Beginn auf Konto B hängt am Port; währenddessen liefert der
    /// Beobachter eine spätere Fremdwiedergabe auf B. Das Buch bleibt unverändert (B ist nicht gebucht). Nach
    /// Widerruf und Ablehnung startet der nächste Beginn auf B bei der Uhrzeit und wird sofort verdrängt — das
    /// Verhalten der Basis.
    @Test func aForeignPlaybackDuringAPendingBoundBeginLeavesTheLedgerUntouched() async {
        let probe = Probe()
        probe.accounts.withLock { $0 = ["A", "B", "B"] }
        probe.gatedWriteCall.withLock { $0 = 2 }
        let publisher = PlaybackPresencePublisher(ports: probe.ports())
        let permitSource = PlaybackStartPermitSource()

        publisher.holdDidBegin(sourceID: UUID(), permit: .unconditional)
        await until("A meldet und die Beobachtung läuft") {
            probe.writes.withLock { $0.count } == 1 && probe.observations.withLock { $0.count } == 1
        }
        let beforeBegin = await publisher.ledger
        publisher.holdDidBegin(sourceID: UUID(), permit: permitSource.permit())
        await until("Der Port hängt am Schreibtor") { probe.writeCalls.withLock { $0 } == 2 }

        let foreignStart = Self.origin.addingTimeInterval(100)
        _ = probe.observations.withLock {
            $0.last?.yield(Self.playbackSnapshot(account: "B", device: Self.foreignID, startedAt: foreignStart))
        }
        await drain()
        #expect(await publisher.ledger == beforeBegin, "Der vorläufige Beginn steht nicht im Buch.")

        permitSource.revoke()
        await probe.writeGate.open()
        await drain()
        #expect(await publisher.ledger == beforeBegin)

        let sourceB = UUID()
        let seen = OSAllocatedUnfairLock<[PlaybackDisplacement?]>(initialState: [])
        let stream = await publisher.displacementUpdates(sourceID: sourceB)
        let collector = Task { for await value in stream { seen.withLock { $0.append(value) } } }
        defer { collector.cancel() }
        publisher.holdDidBegin(sourceID: sourceB, permit: .unconditional)
        await until("Der nächste Beginn auf B schreibt") { probe.writes.withLock { $0.count } == 2 }
        let claims = probe.writes.withLock { $0 }
        let lastClaim: PresenceClaim? = claims.last ?? nil
        #expect(lastClaim?.startedAt(for: "B") == Self.origin, "Er startet bei der Uhrzeit, nicht an einer Untergrenze.")
        await until("B wird sofort verdrängt") { seen.withLock { $0.contains { $0 != nil } } }
    }

    static func playbackSnapshot(account: String, device: String, startedAt: Date) -> PresenceOccupancySnapshot {
        PresenceOccupancySnapshot(
            ownDeviceID: ownID,
            occupants: [PresenceOccupant(
                account: account, kind: .playback, deviceID: device, deviceName: "Gerät",
                startedAt: startedAt, expiresAt: startedAt.addingTimeInterval(10_000)
            )],
            observedAt: origin, revision: 1
        )
    }

    /// **T12d (S7):** Das Ziel der Vorfahrtbitte gehört zum Start, dessen Auskunft es fand. Start A
    /// wartet mit dem Stand „Gerät CC“ am Tor, wird widerrufen und kehrt zurück, nachdem B „Gerät BB“ gefunden
    /// hat. Bs Bitte erreicht BB; A hat `conflicts` nicht verändert.
    @Test func aDiscardedLookupNeverRedirectsTheYieldRequestOfTheNewerStart() async {
        let probe = Probe()
        let deviceA = "00000000-0000-0000-0000-0000000000CC"
        probe.occupancyByCall.withLock {
            $0[1] = Self.playbackSnapshot(account: "acct", device: deviceA, startedAt: Self.origin.addingTimeInterval(-60))
            $0[2] = Self.playbackSnapshot(account: "acct", device: Self.foreignID, startedAt: Self.origin.addingTimeInterval(-60))
        }
        probe.gatedOccupancyCall.withLock { $0 = 1 }
        let publisher = PlaybackPresencePublisher(ports: probe.ports())
        let source = UUID()
        let startA = PlaybackStartPermitSource()
        let startB = PlaybackStartPermitSource()

        let lookupA = Task { await publisher.startLookup(forSource: source, knownAccount: "acct", permit: startA.permit()) }
        await until("A hängt am Belegungsstand") { probe.occupancyReads.withLock { $0 } == 1 }
        let lookupB = await publisher.startLookup(forSource: source, knownAccount: "acct", permit: startB.permit())
        #expect(lookupB.foreign != nil)
        let targetB = await publisher.conflicts[source]?.device

        startA.revoke()
        await probe.occupancyGate.open()
        _ = await lookupA.value

        #expect(await publisher.conflicts[source]?.device == targetB, "A hat das Ziel von B nicht verändert.")
        #expect(await publisher.requestYield(forSource: source, permit: startB.permit()) == .granted)
        let targets = probe.yieldTargets.withLock { $0 }
        #expect(targets.count == 1)
        #expect(targets.first?.rawValue == UUID(uuidString: Self.foreignID))
        // Das Ziel gehört B: Eine Bitte unter As Freigabe bekommt es nicht.
        #expect(await publisher.requestYield(forSource: source, permit: startA.permit()) == .unreachable)
    }

    /// **T12e (S10):** Ein vorläufiger gebundener Beginn ist für Abonnenten unsichtbar. Während das
    /// Center-Tor für B geschlossen ist, trifft eine spätere Fremdwiedergabe auf B ein; B wird widerrufen und
    /// abgelehnt. B sieht nie eine Verdrängung, und die Untergrenze bleibt.
    @Test func aProvisionalBoundBeginIsNeverDisplacedForItsSubscribers() async {
        let probe = Probe()
        probe.accounts.withLock { $0 = ["A", "B"] }
        probe.gatedWriteCall.withLock { $0 = 2 }
        let publisher = PlaybackPresencePublisher(ports: probe.ports())
        let sourceB = UUID()
        let permitSource = PlaybackStartPermitSource()

        publisher.holdDidBegin(sourceID: UUID(), permit: .unconditional)
        await until("A meldet und die Beobachtung läuft") {
            probe.writes.withLock { $0.count } == 1 && probe.observations.withLock { $0.count } == 1
        }
        let seen = OSAllocatedUnfairLock<[PlaybackDisplacement?]>(initialState: [])
        let stream = await publisher.displacementUpdates(sourceID: sourceB)
        let collector = Task { for await value in stream { seen.withLock { $0.append(value) } } }
        defer { collector.cancel() }
        publisher.holdDidBegin(sourceID: sourceB, permit: permitSource.permit())
        await until("Das Center-Tor für B ist betreten") { probe.writeCalls.withLock { $0 } == 2 }

        let foreignStart = Self.origin.addingTimeInterval(100)
        _ = probe.observations.withLock {
            $0.last?.yield(Self.playbackSnapshot(account: "B", device: Self.foreignID, startedAt: foreignStart))
        }
        await drain()
        #expect(seen.withLock { $0.compactMap { $0 }.isEmpty }, "Während des Aufrufs keine Verdrängung an B.")

        permitSource.revoke()
        await probe.writeGate.open()
        await drain()

        #expect(seen.withLock { $0.compactMap { $0 }.isEmpty }, "Auch nach der Ablehnung keine Meldung an B.")
        #expect(await publisher.ledger.ownHoldCount(account: "B") == 0)
    }
}

/// Der Vorab-Satz zu „Lokales Netzwerk“ (T13), in einer Erweiterung wegen der Typlänge.
extension PlaybackStartPermitHostedTests {
    @MainActor
    private func isolatedDefaults<T>(_ body: @MainActor () async throws -> T) async rethrows -> T {
        let key = LocalNetworkConsent.defaultsKey
        let saved = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.removeObject(forKey: key)
        defer {
            if let saved { UserDefaults.standard.set(saved, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        return try await body()
    }

    /// **T13:** Bei widerrufener Freigabe kehrt der Vorab-Satz sofort zurück und setzt `isPromptPending` nie.
    @Test @MainActor func aRevokedPermitReturnsAtOnceWithoutAPendingPrompt() async {
        await isolatedDefaults {
            let consent = LocalNetworkConsent()
            let source = PlaybackStartPermitSource()
            let permit = source.permit()
            source.revoke()

            await consent.presentAndWait(permit: permit)

            #expect(consent.isPromptPending == false)
        }
    }

    @Test @MainActor func aValidPermitShowsThePromptAndWaitsForAcknowledgement() async {
        await isolatedDefaults {
            let consent = LocalNetworkConsent()
            let source = PlaybackStartPermitSource()
            let waiting = Task { @MainActor in await consent.presentAndWait(permit: source.permit()) }
            for _ in 0..<2_000 where !consent.isPromptPending { try? await Task.sleep(for: .milliseconds(1)) }
            #expect(consent.isPromptPending)

            consent.acknowledge()
            await waiting.value

            #expect(consent.isPromptPending == false)
        }
    }
}

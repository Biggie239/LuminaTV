import Foundation
import os
import Testing
@testable import IPTVPlayer_iOS
import IPTVDownloads
import IPTVPlayerSession
import IPTVPresence
import IPTVPresenceCloud
import IPTVSync

/// B-860 PR 2c: Der **echte** `PlaybackPresencePublisher` mit seinen eigenen `Ports` und Fakes dahinter —
/// Ereignisreihenfolge, synchron erfasste Startzeit, Übernahme-Untergrenze und Abonnentenwerte.
/// App-gehostet, weil der Actor in der App liegt (das Paket kennt ihn nicht).
///
/// **Gesteuert über Tore und Quittungen, nicht über Schlafzeiten:** Der Konto-Lookup meldet „betreten“
/// und wartet auf ein Tor; jede Claim-Meldung und jeder Abonnentenwert wird einzeln quittiert, bevor der
/// nächste auslösende Schritt folgt. Die einzige Zeit im Test ist die Frist, nach der ein ausbleibendes
/// Ereignis als Fehler gilt.
@Suite struct PlaybackPresencePublisherHostedTests {
    private static let account = "acct"
    private static let ownID = "00000000-0000-0000-0000-0000000000AA"
    private static let foreignID = "00000000-0000-0000-0000-0000000000BB"
    private static let origin = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ seconds: TimeInterval) -> Date { Self.origin.addingTimeInterval(seconds) }

    private struct AckState<Element: Sendable> {
        var buffer: [Element] = []
        var waiters: [CheckedContinuation<Element?, Never>] = []
    }

    /// Eine Quittungs-Warteschlange: Jeder Eintrag wird einzeln und in Reihenfolge abgeholt. `post` ist
    /// synchron und verliert nie einen Eintrag (anders als ein gepufferter Strom).
    private final class Acks<Element: Sendable>: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: AckState<Element>())

        func post(_ element: Element) {
            let waiter = state.withLock { state -> CheckedContinuation<Element?, Never>? in
                if state.waiters.isEmpty {
                    state.buffer.append(element)
                    return nil
                }
                return state.waiters.removeFirst()
            }
            waiter?.resume(returning: element)
        }

        /// `nil`, wenn die Frist ablief und `abandon()` die Wartenden entlassen hat.
        func next() async -> Element? {
            await withCheckedContinuation { continuation in
                let ready = state.withLock { state -> Element? in
                    if state.buffer.isEmpty {
                        state.waiters.append(continuation)
                        return nil
                    }
                    return state.buffer.removeFirst()
                }
                if let ready { continuation.resume(returning: ready) }
            }
        }

        /// Entlässt Wartende ohne Wert, damit ein ausbleibendes Ereignis zum Fehler statt zum Hänger wird.
        func abandon() {
            let waiters = state.withLock { state -> [CheckedContinuation<Element?, Never>] in
                defer { state.waiters = [] }
                return state.waiters
            }
            waiters.forEach { $0.resume(returning: nil) }
        }
    }

    /// Das Tor des Konto-Lookups: hält den Aufruf an, bis `open()` kommt.
    private actor Gate {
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

    private struct SeenClaim: Sendable { let claim: PresenceClaim? }
    private struct SeenDisplacement: Sendable { let value: PlaybackDisplacement? }

    /// Alles, was die Ports aufzeichnen oder steuern.
    private final class Probe: Sendable {
        let clock = OSAllocatedUnfairLock<Date>(initialState: PlaybackPresencePublisherHostedTests.origin)
        let claims = Acks<SeenClaim>()
        let claimCount = OSAllocatedUnfairLock<Int>(initialState: 0)
        let lookupCalls = OSAllocatedUnfairLock<Int>(initialState: 0)
        let lookupEntered = Acks<Int>()
        let occupancyOpened = Acks<Int>()
        let continuations = OSAllocatedUnfairLock<[AsyncStream<PresenceOccupancySnapshot>.Continuation]>(initialState: [])
        /// Die Nummer des Lookups (1-basiert), der am Tor hängt; `nil` = keiner.
        let gatedLookup = OSAllocatedUnfairLock<Int?>(initialState: nil)
        let gate = Gate()
        /// B-860 PR 3a: Das Konto, das der Lookup liefert (`nil` = keine Grenze 1).
        let accountResult = OSAllocatedUnfairLock<String?>(initialState: PlaybackPresencePublisherHostedTests.account)
        /// B-860 PR 3a: Der Abruf des Hinweises. Zähler, „betreten“-Quittung, optionales Tor (hält ihn an)
        /// und ein Stand, den der Abruf veröffentlicht, bevor er zurückkehrt.
        let startFetchCalls = OSAllocatedUnfairLock<Int>(initialState: 0)
        let startFetchEntered = Acks<Int>()
        /// Quittung für das Ende jedes Fake-Abrufs (nach dem Tor): Aufräumen weist so nach, dass nichts hängen bleibt.
        let startFetchFinished = Acks<Int>()
        let startFetchBlocks = OSAllocatedUnfairLock<Bool>(initialState: false)
        let startFetchGate = Gate()
        let occupancy = OSAllocatedUnfairLock<PresenceOccupancySnapshot?>(initialState: nil)
        let occupancyAfterFetch = OSAllocatedUnfairLock<PresenceOccupancySnapshot?>(initialState: nil)
        let occupancyReads = OSAllocatedUnfairLock<Int>(initialState: 0)

        func setClock(_ date: Date) { clock.withLock { $0 = date } }

        func makePorts(startDeadline: Duration = .seconds(30)) -> PlaybackPresencePublisher.Ports {
            .init(
                account: { [self] _ in
                    let number = lookupCalls.withLock { value -> Int in
                        value += 1
                        return value
                    }
                    lookupEntered.post(number)
                    if gatedLookup.withLock({ $0 }) == number { await gate.wait() }
                    return accountResult.withLock { $0 }
                },
                setOwnPlayback: { [self] claim, _ in
                    claimCount.withLock { $0 += 1 }
                    claims.post(SeenClaim(claim: claim))
                    return true
                },
                fetchAtPlaybackStart: {},
                occupancyUpdates: { [self] in
                    let (stream, continuation) = AsyncStream.makeStream(
                        of: PresenceOccupancySnapshot.self, bufferingPolicy: .bufferingNewest(1)
                    )
                    continuations.withLock { $0.append(continuation) }
                    occupancyOpened.post(continuations.withLock { $0.count })
                    return stream
                },
                clock: { [self] in clock.withLock { $0 } },
                fetchForStartHint: { [self] in
                    let number = startFetchCalls.withLock { value -> Int in
                        value += 1
                        return value
                    }
                    startFetchEntered.post(number)
                    if let published = occupancyAfterFetch.withLock({ $0 }) {
                        occupancy.withLock { $0 = published }
                    }
                    if startFetchBlocks.withLock({ $0 }) { await startFetchGate.wait() }
                    startFetchFinished.post(number)
                },
                currentOccupancy: { [self] in
                    occupancyReads.withLock { $0 += 1 }
                    return occupancy.withLock { $0 }
                },
                startFetchDeadline: startDeadline
            )
        }

        /// Eine Aufnahme mit genau einem fremden Eintrag (gültig weit über die Testzeit hinaus).
        func foreignSnapshot(kind: PresenceOccupantKind, name: String) -> PresenceOccupancySnapshot {
            PresenceOccupancySnapshot(
                ownDeviceID: PlaybackPresencePublisherHostedTests.ownID,
                occupants: [PresenceOccupant(
                    account: PlaybackPresencePublisherHostedTests.account, kind: kind,
                    deviceID: PlaybackPresencePublisherHostedTests.foreignID, deviceName: name,
                    startedAt: PlaybackPresencePublisherHostedTests.origin,
                    expiresAt: PlaybackPresencePublisherHostedTests.origin.addingTimeInterval(10_000)
                )],
                observedAt: PlaybackPresencePublisherHostedTests.origin, revision: 1
            )
        }

        func deliver(foreignStart: Date) {
            let snapshot = PresenceOccupancySnapshot(
                ownDeviceID: PlaybackPresencePublisherHostedTests.ownID,
                occupants: [PresenceOccupant(
                    account: PlaybackPresencePublisherHostedTests.account, kind: .playback,
                    deviceID: PlaybackPresencePublisherHostedTests.foreignID, deviceName: "iPad",
                    startedAt: foreignStart, expiresAt: foreignStart.addingTimeInterval(10_000)
                )],
                observedAt: foreignStart, revision: 1
            )
            _ = continuations.withLock { $0.last?.yield(snapshot) }
        }
    }

    /// Holt die nächste Quittung; bleibt sie innerhalb der Frist aus, gilt das als Fehler.
    private func expectNext<Element: Sendable>(
        _ what: String, from acks: Acks<Element>, sourceLocation: SourceLocation = #_sourceLocation
    ) async -> Element? {
        let result = await withTaskGroup(of: Element?.self) { group -> Element? in
            group.addTask { await acks.next() }
            group.addTask {
                try? await Task.sleep(for: .seconds(10))
                acks.abandon()
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        if result == nil { Issue.record("\(what) blieb aus", sourceLocation: sourceLocation) }
        return result
    }

    private struct Outcome {
        var claims: [PresenceClaim?] = []
        var displacements: [PlaybackDisplacement?] = []
    }

    /// Ablauf: B1 (spielt, wird verdrängt, endet) — dann B2 im Lookup angehalten, dahinter E2 und B3,
    /// erst danach das Tor öffnen. Erwartete Claims: C1, idle, C(B2), idle, C(B3).
    private func runScenario(secondBeginAt: TimeInterval, thirdBeginAt: TimeInterval, clockWhenOpening: TimeInterval) async -> Outcome {
        var outcome = Outcome()
        let probe = Probe()
        let publisher = PlaybackPresencePublisher(ports: probe.makePorts())
        let source = UUID()

        // Der Abonnent quittiert jeden Wert einzeln (der Strom puffert nur den neuesten).
        let seen = Acks<SeenDisplacement>()
        let stream = await publisher.displacementUpdates(sourceID: source)
        let collector = Task { for await value in stream { seen.post(SeenDisplacement(value: value)) } }
        defer { collector.cancel() }
        func recordDisplacement(_ what: String) async {
            if let item = await expectNext(what, from: seen) { outcome.displacements.append(item.value) }
        }
        func recordClaim(_ what: String) async {
            if let item = await expectNext(what, from: probe.claims) { outcome.claims.append(item.claim) }
        }
        await recordDisplacement("anfängliches nil")

        // 1. B1 bei 0 s; der Lookup läuft durch.
        probe.setClock(at(0))
        publisher.holdDidBegin(sourceID: source)
        let firstLookup = await expectNext("Lookup von B1 betreten", from: probe.lookupEntered)
        #expect(firstLookup == 1)
        await recordClaim("Claim von B1")

        // 2. Ein fremdes Gerät begann später (50 s): Wir werden verdrängt.
        _ = await expectNext("Aufnahme-Strom offen", from: probe.occupancyOpened)
        probe.deliver(foreignStart: at(50))
        await recordDisplacement("Verdrängung")

        // 3. B1 endet: idle, der Abonnent sieht wieder nil.
        probe.setClock(at(30))
        publisher.holdDidEnd(sourceID: source)
        await recordClaim("idle nach B1")
        await recordDisplacement("abschließendes nil")

        // 4. B2 hängt nachweislich im Konto-Lookup (Nummer 2) ...
        probe.gatedLookup.withLock { $0 = 2 }
        probe.setClock(at(secondBeginAt))
        publisher.holdDidBegin(sourceID: source)
        let secondLookup = await expectNext("Lookup von B2 betreten", from: probe.lookupEntered)
        #expect(secondLookup == 2)

        // 5. ... und DANACH werden E2 und B3 eingereiht, beide hinter dem hängenden Lookup.
        let claimsBefore = probe.claimCount.withLock { $0 }
        probe.setClock(at(35))
        publisher.holdDidEnd(sourceID: source)
        probe.setClock(at(thirdBeginAt))
        publisher.holdDidBegin(sourceID: source)
        probe.setClock(at(clockWhenOpening))
        #expect(probe.claimCount.withLock { $0 } == claimsBefore, "Solange B2 im Lookup hängt, überholt ihn nichts.")

        // 6. Tor auf: C(B2), idle (E2), C(B3) — in genau dieser Reihenfolge.
        await probe.gate.open()
        await recordClaim("Claim von B2")
        await recordClaim("idle nach B2")
        await recordClaim("Claim von B3")
        return outcome
    }

    @Test func claimsStayInOrderBehindAHangingLookupAndTheTakeoverFloorLiftsTheNewStart() async {
        // B2 bei 40 s liegt vor dem Start des Verdrängers (50 s): Die Untergrenze hebt ihn auf 51 s. B3 hat keine mehr.
        let result = await runScenario(secondBeginAt: 40, thirdBeginAt: 300, clockWhenOpening: 900)
        #expect(result.claims.count == 5)
        guard result.claims.count == 5 else { return }
        #expect(result.claims[0]?.startedAt(for: Self.account) == at(0))
        #expect(result.claims[1] == nil)
        #expect(result.claims[2]?.startedAt(for: Self.account) == at(51))
        #expect(result.claims[3] == nil)
        #expect(result.claims[4]?.startedAt(for: Self.account) == at(300))
    }

    @Test func theStartTimeCapturedSynchronouslyIsTheOneThatIsTransported() async {
        // B2 bei 200 s (über der Untergrenze); beim Öffnen des Lookups steht die Uhr bei 900 s.
        let result = await runScenario(secondBeginAt: 200, thirdBeginAt: 300, clockWhenOpening: 900)
        #expect(result.claims.count == 5)
        guard result.claims.count == 5 else { return }
        #expect(result.claims[2]?.startedAt(for: Self.account) == at(200))
        #expect(result.claims[4]?.startedAt(for: Self.account) == at(300))
    }

    @Test func theSubscriberAcknowledgesEveryValueInOrder() async {
        let result = await runScenario(secondBeginAt: 40, thirdBeginAt: 300, clockWhenOpening: 900)
        let expected = PlaybackDisplacement(deviceName: "iPad", foreignStartedAt: at(50))
        #expect(result.displacements.count == 3)
        guard result.displacements.count == 3 else { return }
        #expect(result.displacements[0] == nil)
        #expect(result.displacements[1] == expected)
        #expect(result.displacements[2] == nil)
    }
}

// MARK: - B-860 PR 3a: Hinweis vor dem Start

/// In einer Erweiterung, damit der Strukturkörper der Suite unter dem Längengrenzwert bleibt.
extension PlaybackPresencePublisherHostedTests {
    /// Führt `work` aus und wartet höchstens `timeout` auf das Ergebnis — **außerhalb** der Arbeit.
    ///
    /// Das Ergebnis kommt über einen abbrechbaren Strom, nicht über eine Aufgabengruppe um `work`: Deren
    /// Bereich wartete auch nach `cancelAll()` auf eine Arbeit, die an einem nicht abbrechbaren Tor hängt.
    /// Läuft die Frist ab, werden **zuerst alle übergebenen Tore geöffnet**, dann wird
    /// (begrenzt) auf das Ende der Arbeit gewartet; erst danach kehrt die Hilfe mit `nil` zurück.
    private func within<T: Sendable>(
        _ what: String, opening gates: [Gate] = [], timeout: Duration = .seconds(10),
        recordsIssue: Bool = true, sourceLocation: SourceLocation = #_sourceLocation,
        _ work: @escaping @Sendable () async -> T
    ) async -> T? {
        let box = OSAllocatedUnfairLock<T?>(initialState: nil)
        let (done, signal) = AsyncStream<Void>.makeStream()
        let task = Task {
            let result = await work()
            box.withLock { $0 = result }
            signal.finish()
        }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { for await _ in done {} }
            group.addTask { try? await Task.sleep(for: timeout) }
            await group.next()
            group.cancelAll()
        }
        if let result = box.withLock({ $0 }) { return result }
        if recordsIssue { Issue.record("\(what) kehrte nicht zurück", sourceLocation: sourceLocation) }
        for gate in gates { await gate.open() }
        // Die geöffneten Tore lassen die Arbeit enden; das Warten darauf ist selbst begrenzt.
        _ = await DeadlineRace.start({ await task.value }, waitingAtMost: .seconds(5))
        return nil
    }

    /// Gemeinsames Aufräumen der blockierenden Tests: Tor öffnen, dann jeden gestarteten Fake-Abruf bis zu
    /// seiner Endquittung abwarten (begrenzt). Ohne gestarteten Abruf tut es nichts.
    private func releaseStartFetches(_ probe: Probe) async {
        await probe.startFetchGate.open()
        for _ in 0..<probe.startFetchCalls.withLock({ $0 }) {
            _ = await expectNext("Ende des Fake-Abrufs", from: probe.startFetchFinished)
        }
    }

    @Test func theTimeoutHelperReturnsPromptlyAndReleasesAHangingFake() async {
        let gate = Gate()
        let finished = OSAllocatedUnfairLock<Bool>(initialState: false)
        let clock = ContinuousClock()
        let started = clock.now
        // Die Arbeit hängt an einem nicht abbrechbaren Tor; die Hilfe darf trotzdem nicht mithängen.
        let result: Int? = await within(
            "hängende Arbeit", opening: [gate], timeout: .milliseconds(200), recordsIssue: false
        ) {
            await gate.wait()
            finished.withLock { $0 = true }
            return 1
        }
        #expect(result == nil)
        #expect(clock.now - started < .seconds(3), "Die Hilfe kehrt zeitnah zurück.")
        #expect(finished.withLock { $0 }, "Das Tor wurde geöffnet und die Arbeit ist beendet.")
    }

    @Test func startConflictIsNilWithoutASingleAccountAndNeverWaits() async {
        let probe = Probe()
        probe.startFetchBlocks.withLock { $0 = true }   // Ein Abruf würde hängen: ein Verstoß fiele sofort auf.
        probe.occupancy.withLock { $0 = probe.foreignSnapshot(kind: .playback, name: "iPad") }
        let publisher = PlaybackPresencePublisher(ports: probe.makePorts(startDeadline: .seconds(30)))
        let source = UUID()

        // 1. Keine Grenze 1: weder Abruf noch Lesen des Stands, kein Treffer.
        probe.accountResult.withLock { $0 = nil }
        // (Eigene Quelle: Der Lookup merkt sich sein Konto für den folgenden Beginn dieser Quelle.)
        let withoutLimit = await within("Lookup ohne Grenze 1", opening: [probe.startFetchGate]) { await publisher.startLookup(forSource: UUID()) }
        #expect(withoutLimit == .init(account: nil, ownHoldCount: 0, foreign: nil))

        // 2. Grenze 1, aber der Aufrufer weiß schon, dass kein Hinweis folgen kann: ebenfalls kein Abruf.
        let skipped = await within("Lookup mit skipForeign", opening: [probe.startFetchGate]) {
            await publisher.startLookup(forSource: source, knownAccount: Self.account, skipForeign: true)
        }
        #expect(skipped == .init(account: Self.account, ownHoldCount: 0, foreign: nil))

        // 3. Grenze 1, aber das Konto hält schon eine eigene Sperre (Zappen, nächste Folge): kein Abruf.
        probe.accountResult.withLock { $0 = Self.account }
        publisher.holdDidBegin(sourceID: source)
        _ = await expectNext("Claim der eigenen Sperre", from: probe.claims)
        let held = await within("Lookup mit eigener Sperre", opening: [probe.startFetchGate]) { await publisher.startLookup(forSource: source) }
        #expect(held == .init(account: Self.account, ownHoldCount: 1, foreign: nil))

        #expect(probe.startFetchCalls.withLock { $0 } == 0, "Ohne Grenze 1 (und ohne Anlass) gibt es keinen Abruf.")
        #expect(probe.occupancyReads.withLock { $0 } == 0)
        await releaseStartFetches(probe)   // unabhängig vom Ergebnis: auch ein unerlaubter Abruf wird beendet
    }

    @Test func startConflictWaitsAtMostTheDeadlineForTheFetch() async {
        let probe = Probe()
        probe.startFetchBlocks.withLock { $0 = true }   // Der Abruf kehrt nie zurück ...
        probe.occupancy.withLock { $0 = probe.foreignSnapshot(kind: .playback, name: "iPad") }
        let publisher = PlaybackPresencePublisher(ports: probe.makePorts(startDeadline: .milliseconds(100)))

        // ... trotzdem kommt der Lookup zurück (spätestens nach der Frist) und liest den bisherigen Stand.
        let clock = ContinuousClock()
        let started = clock.now
        let result = await within("Lookup trotz hängendem Abruf", opening: [probe.startFetchGate]) {
            await publisher.startLookup(forSource: UUID())
        }
        let elapsed = clock.now - started
        #expect(result?.foreign == .init(kind: .playback, deviceName: "iPad"))
        #expect(result?.account == Self.account)
        #expect(probe.startFetchCalls.withLock { $0 } == 1, "Bei Grenze 1 wird genau einmal abgerufen.")
        // Die injizierte Frist ist 100 ms; eine volle Sekunde lässt nur Planungsspielraum, nicht mehrere Sekunden.
        #expect(elapsed < .seconds(1), "Die Frist, nicht der hängende Abruf, bestimmt die Rückkehr.")
        await releaseStartFetches(probe)   // den losgelösten Abruf aufräumen und sein Ende abwarten
    }

    @Test func startConflictReadsTheOccupancyAfterTheFetchCompleted() async {
        let probe = Probe()
        probe.occupancyAfterFetch.withLock { $0 = probe.foreignSnapshot(kind: .download, name: "iPhone") }
        let publisher = PlaybackPresencePublisher(ports: probe.makePorts(startDeadline: .seconds(30)))

        // Vor dem Abruf ist nichts bekannt; der Abruf veröffentlicht den Stand, danach wird gelesen.
        #expect(probe.occupancy.withLock { $0 } == nil)
        let clock = ContinuousClock()
        let started = clock.now
        let result = await within("Lookup mit schnellem Abruf") { await publisher.startLookup(forSource: UUID()) }
        #expect(result?.foreign == .init(kind: .download, deviceName: "iPhone"))
        #expect(clock.now - started < .seconds(8), "Ein fertiger Abruf wartet nicht die volle Frist ab.")
    }

    @Test func beginReusesTheAccountReadForTheHintInsteadOfAskingAgain() async {
        let probe = Probe()
        let publisher = PlaybackPresencePublisher(ports: probe.makePorts())
        let source = UUID()

        // Der Hinweis liest das Konto (Apple TV: eine budgetierte Anbieter-Abfrage) ...
        _ = await within("Lookup") { await publisher.startLookup(forSource: source, skipForeign: true) }
        #expect(probe.lookupCalls.withLock { $0 } == 1)

        // ... der folgende Beginn verbraucht es, statt den Anbieter ein zweites Mal zu fragen.
        publisher.holdDidBegin(sourceID: source)
        _ = await expectNext("Claim nach dem Hinweis", from: probe.claims)
        #expect(probe.lookupCalls.withLock { $0 } == 1, "Kein zweiter Lookup für denselben Start.")

        // Genau einmal: Ein weiterer Beginn ohne vorherigen Hinweis fragt wieder.
        publisher.holdDidEnd(sourceID: source)
        _ = await expectNext("idle", from: probe.claims)
        publisher.holdDidBegin(sourceID: source)
        _ = await expectNext("Claim ohne Hinweis", from: probe.claims)
        #expect(probe.lookupCalls.withLock { $0 } == 2)
    }
}

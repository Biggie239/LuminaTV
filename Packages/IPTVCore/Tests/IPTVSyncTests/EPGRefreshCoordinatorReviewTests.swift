import Foundation
import os
import SwiftData
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// Löst beim ersten Lesen der Uhr einen Reset aus, der sofort wieder endet (Epoche steigt, Sperre frei).
final class ClockHook: @unchecked Sendable {
    private let lock = NSLock()
    private let gate: ActivityQuiesce
    private var fired = false
    init(_ gate: ActivityQuiesce) { self.gate = gate }
    var didFire: Bool { lock.withLock { fired } }
    func tick() {
        let first = lock.withLock { () -> Bool in
            defer { fired = true }
            return !fired
        }
        guard first else { return }
        gate.engage()
        gate.release()
    }
}

/// B-905 PR 5b: vier Fehlerklassen des Koordinators.
/// 1. Ein überholtes oder gelöschtes Ziel endet überall `.superseded` und hinterlässt keinen Statuseintrag.
/// 2. Ein echter Lesefehler ist `.failed` (Handstart), nie `.superseded` oder `.nothingToWrite`.
/// 3. Der Koordinator hält keinen Container über den Containerwechsel hinaus fest.
/// 4. Ein Reset beendet jeden Durchlauf und verwirft jedes Ergebnis, auch wenn er schon wieder freigegeben ist.
@Suite(.timeLimit(.minutes(3))) struct EPGRefreshCoordinatorReviewTests {
    private let now = CoordinatorWorld.now
    private static let derivable = "https://provider.example/get.php?username=u&password=p&type=m3u"
    private static let feed = CoordinatorSelectionFixtures.providerFeed

    // MARK: - Klasse 1: gelöschtes Ziel

    enum Phase: String, Sendable, CaseIterable { case beforeRegistration, duringDownload }

    private struct ProviderRig {
        let world: CoordinatorWorld
        let credentials = HookedCredentialStore()
        let source: SourceSnapshot
        let latch = CoordinatorLatch()
        let transportEntered = CoordinatorLatch()
        let phase: Phase

        init(kind: SourceKind, phase: Phase) throws {
            self.phase = phase
            world = try CoordinatorWorld()
            let reference = UUID()
            source = SourceSnapshot(id: UUID(), kind: kind, displayName: "Q", credentialRef: reference, createdAt: Date())
            try seedSource(source, in: world.container)
            if kind == .m3uURL {
                try credentials.save(credentialRef: reference, secret: Data(EPGRefreshCoordinatorReviewTests.derivable.utf8))
            } else {
                try credentials.save(credentialRef: reference, secret: try XtreamCredentialPayload(
                    host: "provider.example", port: 8080, username: "u", password: "p", https: false
                ).encoded())
            }
            let container = world.container
            let id = source.id
            if phase == .beforeRegistration {
                credentials.onFirstRead { ProviderRig.deletePlaylist(id, in: container) }
            }
        }

        static func deletePlaylist(_ id: UUID, in container: ModelContainer) {
            let context = ModelContext(container)
            try? context.delete(model: Source.self, where: #Predicate { $0.id == id })
            try? context.save()
        }

        func coordinator() -> EPGRefreshCoordinator {
            let cache = world.cache
            let credentials = credentials
            let source = source
            let latch = latch
            let transportEntered = transportEntered
            let phase = phase
            let provider: @Sendable (UUID, Bool) async throws -> ProgrammeRefreshOutcome = { _, _ in
                let transport = HTTPTransport { _ in
                    if phase == .duringDownload {
                        transportEntered.openUp()
                        try await latch.wait()
                    }
                    return Data(EPGRefreshCoordinatorReviewTests.feed.utf8)
                }
                return try await SourceImporter(transport: transport, store: credentials, cache: cache).refreshProgrammes(source)
            }
            return world.coordinator(provider: provider)
        }
    }

    @Test(arguments: [SourceKind.m3uURL, .xtream], Phase.allCases)
    func aDeletedPlaylistDuringAProviderRunEndsSupersededAndItsStatusDisappears(_ kind: SourceKind, _ phase: Phase) async throws {
        let rig = try ProviderRig(kind: kind, phase: phase)
        let coordinator = rig.coordinator()
        let target = EPGRefreshTarget.provider(playlist: rig.source.id)
        let run = Task { await coordinator.syncNow(target) }
        if phase == .duringDownload {
            // Ereignisbasiert auf den Eintritt in den HTTP-Transport warten statt 150-ms-Pause (B-961).
            defer { rig.latch.openUp() }
            await rig.transportEntered.waitIgnoringCancellation()
            #expect(rig.transportEntered.isOpen, "Transport wurde vor dem Löschen betreten")
            ProviderRig.deletePlaylist(rig.source.id, in: rig.world.container)
            rig.latch.openUp()
        }

        #expect(await run.value == .superseded, "\(kind) / \(phase)")
        #expect(await coordinator.status()[target] == nil, "\(kind) / \(phase)")
        #expect(try rig.world.attempt(of: rig.source.id).word == nil)
    }

    @Test func aDeletedPlaylistEndsTheAutomaticProviderRunSupersededToo() async throws {
        let rig = try ProviderRig(kind: .xtream, phase: .beforeRegistration)
        let coordinator = rig.coordinator()
        let nowCopy = now
        let reports = await coordinator.runAutomaticPass(activePlaylist: rig.source.id, network: .unmetered, now: nowCopy)

        #expect(reports.map(\.result) == [.superseded])
        #expect(await coordinator.status().isEmpty)
    }

    @Test func anExternalSourceDeletedBeforeItsAdmissionEndsSupersededWithoutStatus() async throws {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        let latch = CoordinatorLatch()
        let other = try await world.addExternal(name: "Zweite", host: "zweite.example.test")
        let coordinator = world.coordinator(download: world.download(latch: latch, latchedHost: "epg.example.test"))
        let holder = Task { await coordinator.syncNow(.external(entryID: entry)) }
        #expect(await coordinatorWaitUntil { world.recorder.downloadCount == 1 })
        let waiting = Task { await coordinator.syncNow(.external(entryID: other)) }
        #expect(await coordinatorWaitUntil { await coordinator.wishCount(for: .external(entryID: other)) == 1 })

        try await world.device.repository.delete(entryID: other)
        latch.openUp()
        _ = await holder.value

        #expect(await waiting.value == .superseded)
        #expect(await coordinator.status()[.external(entryID: other)] == nil)
        #expect(try world.attempt(of: other).word == nil)
    }

    // MARK: - Klasse 2: Lesefehler

    @Test(arguments: ["extern", "anbieter"])
    func syncNowReportsAnUnreadableTableAsFailedNotSuperseded(_ kind: String) async throws {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        let playlist = UUID()
        try world.device.addPlaylist(playlist)
        let coordinator = world.coordinator()
        world.cache.setChangeRowReadFailureForTesting(TransportFailure())

        let result = await coordinator.syncNow(kind == "extern" ? .external(entryID: entry) : .provider(playlist: playlist))

        #expect(result == .failed(nil))
        #expect(world.recorder.downloadCount == 0)
        #expect(world.recorder.providerCalls.isEmpty)
        #expect(await coordinator.status().isEmpty)
    }

    @Test func syncAllNowThrowsOnAnUnreadablePlan() async throws {
        let world = try CoordinatorWorld()
        try await world.addExternal()
        let coordinator = world.coordinator()
        world.cache.setChangeRowReadFailureForTesting(TransportFailure())

        var thrown: EPGRefreshError?
        do { _ = try await coordinator.syncAllNow(activePlaylist: nil) } catch let error as EPGRefreshError { thrown = error }

        #expect(thrown == .unreadable)
        #expect(world.recorder.downloadCount == 0)
    }

    @Test func theAutomaticPassSkipsAnUnreadableTableWithoutAWord() async throws {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        let coordinator = world.coordinator()
        world.cache.setChangeRowReadFailureForTesting(TransportFailure())

        let reports = await coordinator.runAutomaticPass(activePlaylist: nil, network: .unmetered, now: now)

        #expect(reports.isEmpty)
        world.cache.setChangeRowReadFailureForTesting(nil)
        #expect(try world.attempt(of: entry).word == nil)
        #expect(try world.attempt(of: entry).at == nil)
    }

    @Test func syncNowReportsAnUnreadableKeychainOfAProxyAsFailed() async throws {
        let derivable = "https://provider.example/get.php?username=u&password=p&type=m3u"
        let fx = try AdoptionFixture(address: "https://epg.example.test/guide.xml", playlistURL: derivable)
        try await fx.seedOwnStore([("das.de", "Alt")], origin: .custom)
        try await fx.adoption.adopt(playlist: fx.playlist, action: .setProviderEnabled(true))
        let world = try CoordinatorWorld(device: fx.device)
        world.cache.setEPGAddressStoreForTesting(UnreadableVersionsStore(base: fx.device.store))

        let result = await world.coordinator().syncNow(.provider(playlist: fx.playlist.id))

        #expect(result == .failed(nil), "der Schlüsselbund ist beim Stellvertreter-Test nicht lesbar")
        #expect(world.recorder.providerCalls.isEmpty)
    }

    @Test func aRecheckThatCannotReadFailsInsteadOfSuperseding() async throws {
        let pair = try await CoordinatorPair()
        try await pair.world.device.repository.setInterval(entryID: pair.first, hours: 0)
        let coordinator = pair.coordinator()
        let holding = EPGRefreshTarget.external(entryID: pair.first)
        let planned = EPGRefreshTarget.external(entryID: pair.second)
        let nowCopy = now
        let holder = Task { await coordinator.syncNow(holding) }
        // Auf den begonnenen Abruf warten, nicht nur auf `running` (B-961): Sonst trifft der Lesefehler den Halter selbst.
        #expect(await coordinatorWaitUntil { pair.world.recorder.downloadCount == 1 })
        let passCompleted = OSAllocatedUnfairLock<[EPGRunReport]?>(initialState: nil)
        let pass = Task {
            let reports = await coordinator.runAutomaticPass(activePlaylist: nil, network: .unmetered, now: nowCopy)
            passCompleted.withLock { $0 = reports }
            return reports
        }
        #expect(await coordinatorAwaitWishes(coordinator, planned, 1))

        // Quellentor von `pair.second` halten: Begrenztes Warten innerhalb des Tors
        // bricht bei übersprungener Neuprüfung sofort ab, statt auf die eigene Sperre zu warten; das Tor wird
        // in jedem Fall vor `pass.value` freigegeben.
        // Gezielter Lese-Probe: Aufruf 1 ist `finish(holder) → targetExists`, Aufruf 2 ist `recheck(planned)`.
        let failure = ScheduledRowReadFailure()
        failure.install(on: pair.world.cache)
        try await SourceWriteGate.withExclusiveAccess(sourceID: pair.second, on: pair.world.cache.sourceWriteGate) {
            failure.arm(failAt: 2)
            pair.latch.openUp()
            #expect(await holder.value == .updated(count: 2, truncated: false), "der Halter schließt regulär ab")
            let finishedBeforeGate = await coordinatorWaitUntil(timeout: .seconds(5)) {
                if passCompleted.withLock({ $0 != nil }) { return true }
                return await pair.world.cache.sourceWriteGate.state(sourceID: pair.second).waiting > 0
            }
            #expect(finishedBeforeGate, "die Automatik endete oder erreichte das Quellentor")
            #expect(passCompleted.withLock { $0 != nil },
                    "die Automatik endet noch unter dem Quellentor (in recheck, vor registerExternalOrder)")
        }
        let reports = await pass.value
        #expect(reports.first?.result == .failed(nil), "ein Lesefehler ist kein überholter Auftrag")
        #expect(failure.didFail, "genau die Neuprüfung des geplanten Ziels traf den Lesefehler")
        #expect(pair.world.recorder.downloads.map(\.host) == [CoordinatorPair.firstHost])
        failure.disarm()
    }

    // MARK: - Klasse 4: Reset

    @Test func aResetThatBeginsAndEndsDuringARunDropsItsResult() async throws {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        let latch = CoordinatorLatch()
        let coordinator = world.coordinator(download: world.download(latch: latch))
        let gate = ActivityQuiesce()
        let target = EPGRefreshTarget.external(entryID: entry)
        let run = Task { await ActivityQuiesce.$current.withValue(gate) { await coordinator.syncNow(target) } }
        #expect(await coordinatorWaitUntil { world.recorder.downloadCount == 1 })

        gate.engage()
        gate.release()
        latch.openUp()

        #expect(await run.value == nil, "die Epoche ist gestiegen, obwohl der Reset schon frei gab")
        #expect(await coordinator.status()[target] == nil)
        // Was der Abruf vor dem Rücklauf schrieb, räumt der Nachlauf des Resets (`AppResetStep.sweep`); hier zählt der Status.
    }

    @Test(arguments: [true, false])
    func aResetBetweenTwoTargetsEndsThePass(_ released: Bool) async throws {
        let pair = try await CoordinatorPair()
        let coordinator = pair.coordinator()
        let gate = ActivityQuiesce()
        let nowCopy = now
        let pass = Task {
            await ActivityQuiesce.$current.withValue(gate) {
                await coordinator.runAutomaticPass(activePlaylist: nil, network: .unmetered, now: nowCopy)
            }
        }
        #expect(await coordinatorWaitUntil { pair.world.recorder.downloadCount == 1 })

        gate.engage()
        if released { gate.release() }
        pair.latch.openUp()
        let reports = await pass.value

        #expect(reports.count == 1, "das zweite Ziel wird weder geplant noch gestartet")
        #expect(reports.first?.result == nil)
        #expect(pair.world.recorder.downloads.map(\.host) == [CoordinatorPair.firstHost])
        #expect(await coordinator.status().isEmpty, "kein Statuszyklus für das zweite Ziel")
    }

    @Test func aSyncAllNowEndsWhenAResetBeginsBetweenTargets() async throws {
        let pair = try await CoordinatorPair()
        let coordinator = pair.coordinator()
        let gate = ActivityQuiesce()
        let all = Task {
            await ActivityQuiesce.$current.withValue(gate) { try? await coordinator.syncAllNow(activePlaylist: nil) }
        }
        #expect(await coordinatorWaitUntil { pair.world.recorder.downloadCount == 1 })

        gate.engage()
        gate.release()
        pair.latch.openUp()
        let reports = await all.value

        #expect(reports?.count == 1)
        #expect(pair.world.recorder.downloads.map(\.host) == [CoordinatorPair.firstHost])
    }
}

/// Nur diese Suite ruft `shared`; sie läuft nacheinander, weil ein Containerwechsel das Register leert.
@Suite(.serialized, .timeLimit(.minutes(3))) struct EPGRefreshCoordinatorRegistryTests {
    private final class Weak<T: AnyObject>: @unchecked Sendable {
        weak var value: T?
        init(_ value: T) { self.value = value }
    }

    private func registered() throws -> (container: Weak<ModelContainer>, coordinator: Weak<EPGRefreshCoordinator>) {
        let world = try CoordinatorWorld()
        let coordinator = EPGRefreshCoordinator.shared(container: world.container, dependencies: world.dependencies())
        return (Weak(world.container), Weak(coordinator))
    }

    @Test func aSwitchToAnotherContainerReleasesTheOldCoordinatorAndItsContainer() async throws {
        let old = try registered()
        let next = try CoordinatorWorld()
        _ = EPGRefreshCoordinator.shared(container: next.container, dependencies: next.dependencies())

        #expect(await coordinatorWaitUntil { old.coordinator.value == nil && old.container.value == nil },
                "der alte Koordinator und sein Container sind frei")
    }

    @Test func aSecondLookupForTheSameContainerKeepsTheCoordinator() throws {
        let world = try CoordinatorWorld()
        let first = EPGRefreshCoordinator.shared(container: world.container, dependencies: world.dependencies())
        let second = EPGRefreshCoordinator.shared(container: world.container, dependencies: world.dependencies())
        #expect(first === second)
    }

    @Test func aLateCompletionOfAnOldContainerWritesNothing() async throws {
        let old = try CoordinatorWorld()
        let entry = try await old.addExternal()
        let latch = CoordinatorLatch()
        let oldCoordinator = EPGRefreshCoordinator.shared(
            container: old.container, dependencies: old.dependencies(download: old.download(latch: latch))
        )
        let target = EPGRefreshTarget.external(entryID: entry)
        let run = Task { await oldCoordinator.syncNow(target) }
        #expect(await coordinatorWaitUntil { old.recorder.downloadCount == 1 })

        let next = try CoordinatorWorld()
        _ = EPGRefreshCoordinator.shared(container: next.container, dependencies: next.dependencies())
        latch.openUp()

        #expect(await run.value == nil, "der Containerwechsel beendet die Läufe des alten Koordinators")
        #expect(try await old.titles(entry).isEmpty)
        #expect(await oldCoordinator.status().isEmpty)
        #expect(try old.attempt(of: entry).word == nil)
    }

    /// Ein Abruf, der einen Abbruch ignoriert und erst mit dem Riegel endet (mit Frist) — wie ein Netzabruf mitten im Byte.
    private func stubbornDownload(_ world: CoordinatorWorld, latch: CoordinatorLatch) -> @Sendable (URL, Int, Bool) async throws -> URL {
        let recorder = world.recorder
        return { url, _, expensive in
            recorder.noteDownload(url, allowsExpensive: expensive)
            recorder.enter()
            defer { recorder.leave() }
            let deadline = ContinuousClock.now + .seconds(30)
            while !latch.isOpen, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
            return try EPGExternalFixtures.downloaded(EPGExternalFixtures.xmltv(count: 2, titlePrefix: "Extern"))
        }
    }

    enum Way: String, Sendable, CaseIterable { case switchedAway, released }

    /// A1 hält im Abruf; der Zugriff verlässt A (Wechsel zu B oder `release`) und kehrt zurück: Es ist derselbe Koordinator,
    /// und ein zweiter Wunsch für A beginnt keinen zweiten Abruf, bis der erste endet (K2).
    @Test(arguments: Way.allCases)
    func returningToAContainerWhileItsRunEndsNeverStartsASecondFetch(_ way: Way) async throws {
        let world = try CoordinatorWorld()
        let first = try await world.addExternal(name: "Erste", host: "erste.example.test")
        let second = try await world.addExternal(name: "Zweite", host: "zweite.example.test")
        let latch = CoordinatorLatch()
        let download = stubbornDownload(world, latch: latch)
        let one = EPGRefreshCoordinator.shared(container: world.container, dependencies: world.dependencies(download: download))
        let run = Task { await one.syncNow(.external(entryID: first)) }
        #expect(await coordinatorWaitUntil { world.recorder.downloadCount == 1 })

        switch way {
        case .switchedAway:
            let other = try CoordinatorWorld()
            _ = EPGRefreshCoordinator.shared(container: other.container, dependencies: other.dependencies())
        case .released:
            EPGRefreshCoordinator.release(container: world.container)
        }
        let again = EPGRefreshCoordinator.shared(container: world.container, dependencies: world.dependencies(download: download))
        #expect(again === one, "derselbe Koordinator, nicht ein Nachfolger neben dem alten Lauf")
        let next = Task { await again.syncNow(.external(entryID: second)) }
        #expect(await coordinatorWaitUntil { await again.wishCount(for: .external(entryID: second)) == 1 })
        try await Task.sleep(for: .milliseconds(150))
        #expect(world.recorder.downloadCount == 1, "kein zweiter Abruf, solange der erste läuft")

        latch.openUp()
        _ = await run.value
        #expect(await next.value == .updated(count: 2, truncated: false))
        #expect(world.recorder.maxInFlight == 1)
        #expect(world.recorder.downloadCount == 2)
    }

    /// Ein Ergebnis, das ein Test-Task meldet, sobald er fertig ist.
    private final class Outcome: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: EPGRunResult??
        var isDone: Bool { lock.withLock { stored != nil } }
        var value: EPGRunResult? { lock.withLock { stored ?? nil } }
        func set(_ result: EPGRunResult?) { lock.withLock { stored = .some(result) } }
    }

    /// Ein ersetzter Koordinator nimmt für ein **anderes** Ziel sofort nichts mehr an — er reiht es nicht hinter dem
    /// noch laufenden Abruf ein (der hielte es bis zum Ende dieses Abrufs fest).
    @Test func aRetiredCoordinatorTakesNoNewWork() async throws {
        let world = try CoordinatorWorld()
        let first = try await world.addExternal(name: "Erste", host: "erste.example.test")
        let second = try await world.addExternal(name: "Zweite", host: "zweite.example.test")
        let latch = CoordinatorLatch()
        let retired = EPGRefreshCoordinator.shared(
            container: world.container, dependencies: world.dependencies(download: stubbornDownload(world, latch: latch))
        )
        let run = Task { await retired.syncNow(.external(entryID: first)) }
        #expect(await coordinatorWaitUntil { world.recorder.downloadCount == 1 })
        EPGRefreshCoordinator.release(container: world.container)

        let manual = Outcome()
        let manualTask = Task { manual.set(await retired.syncNow(.external(entryID: second))) }
        let pass = Outcome()
        let passTask = Task {
            let reports = await retired.runAutomaticPass(activePlaylist: nil, network: .unmetered, now: CoordinatorWorld.now)
            pass.set(reports.allSatisfy { $0.result == nil } ? nil : .unavailable)
        }
        #expect(await coordinatorWaitUntil(timeout: .seconds(3)) { manual.isDone && pass.isDone },
                "ersetzt: Beide enden sofort, ohne auf den laufenden Abruf zu warten")
        #expect(manual.value == nil)
        #expect(pass.value == nil)
        #expect(world.recorder.downloadCount == 1, "kein zweiter Abruf")

        latch.openUp()
        _ = await run.value
        _ = await (manualTask.value, passTask.value)
        #expect(world.recorder.downloadCount == 1)
    }
}

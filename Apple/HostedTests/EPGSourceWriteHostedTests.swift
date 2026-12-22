import Foundation
import Security
import Synchronization
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

/// Hält einen Aufruf an, bis der Test ihn freigibt; zählt Ankünfte. Die Wartezeit ist gedeckelt.
private actor Hold {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    private(set) var arrived = 0

    func pass() async {
        arrived += 1
        if !isOpen { await withCheckedContinuation { waiters.append($0) } }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }

    func waitUntilArrived(_ count: Int) async -> Bool {
        for _ in 0..<400 {
            if arrived >= count { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }
}

/// Schreibt auf, welche Handlungen das Modell über seine Anschlüsse ausgelöst hat.
private actor Calls {
    private(set) var names: [String] = []
    func note(_ name: String) { names.append(name) }
}

private func legacyRow(_ playlist: UUID = UUID()) -> EPGSourceRow {
    EPGSourceRow(
        id: EPGLegacyAdoption.entryID(forPlaylist: playlist), kind: .legacy, playlistID: playlist, name: "P", position: 0,
        isOn: true, isEffective: true, address: .local, note: nil, target: .provider(playlist: playlist),
        lastRefreshAt: nil, storedFailure: nil
    )
}

private func ownRow(_ id: UUID = UUID()) -> EPGSourceRow {
    EPGSourceRow(
        id: id, kind: .own, playlistID: nil, name: "Q", position: 1, isOn: true, isEffective: true, address: .local,
        note: nil, target: .external(entryID: id), lastRefreshAt: nil, storedFailure: nil
    )
}

@MainActor private func waitUntil(_ condition: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<400 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}

@MainActor private func waitUntilQueued(_ coordinator: EPGRefreshCoordinator, _ queued: [EPGRefreshTarget]) async -> Bool {
    for _ in 0..<400 {
        if await coordinator.queueSnapshot().queued == queued { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return false
}

@MainActor private func ports(
    calls: Calls = Calls(), hold: Hold? = nil,
    reorder: @escaping @Sendable () async throws -> EPGReorderOutcome = { .changed },
    syncAll: @escaping @Sendable () async throws -> Void = {}
) -> EPGSourceWriteModel.Ports {
    .init(
        setEnabled: { _, _, _ in await calls.note("setEnabled"); await hold?.pass() },
        setProviderEnabled: { _, _, _ in await calls.note("provider"); await hold?.pass() },
        reorder: { _, _ in await calls.note("reorder"); await hold?.pass(); return try await reorder() },
        syncAll: { _ in await calls.note("syncAll"); try await syncAll() }
    )
}

/// B-905 PR 6b, Plan §24.5 W-10 bis W-19, W-21: das Schreibmodell der Seite „TV-Programm“.
@Suite @MainActor struct EPGSourceWriteHostedTests {
    // MARK: - W-10, W-11, A-5: die vorläufige Reihenfolge

    @Test func pendingOrderEndsWithTheNextRowChange() async {
        let rows = [ownRow(), ownRow()]
        let model = EPGSourceWriteModel(ports: ports())

        model.moveDown(rows: rows, id: rows[0].id)
        #expect(model.pendingOrder == [rows[1].id, rows[0].id])
        #expect(await waitUntil { !model.isBusy })
        #expect(model.pendingOrder != nil, "bestätigt, aber die Abfrage hat die neue Folge noch nicht geliefert")

        model.rowsDidChange()
        #expect(model.pendingOrder == nil)
    }

    @Test func aRowChangeBeforeTheResultEndsThePendingOrderAtTheResult() async {
        let rows = [ownRow(), ownRow()]
        let hold = Hold()
        let model = EPGSourceWriteModel(ports: ports(hold: hold))

        model.moveDown(rows: rows, id: rows[0].id)
        model.rowsDidChange()
        #expect(model.pendingOrder != nil, "der Auftrag läuft noch")
        await hold.open()

        #expect(await waitUntil { !model.isBusy })
        #expect(model.pendingOrder == nil, "die Abfrage war dem Ergebnis zuvorgekommen")
    }

    @Test func aFailedReorderDropsThePendingOrder() async {
        let rows = [ownRow(), ownRow()]
        let model = EPGSourceWriteModel(ports: ports(reorder: { throw EPGSourceActionError.interrupted }))

        model.moveDown(rows: rows, id: rows[0].id)

        #expect(await waitUntil { !model.isBusy })
        #expect(model.pendingOrder == nil, "ein Fehlschlag beendet sie sofort")
        #expect(model.notice == .init(message: .saveFailed, scope: .ownSources))
    }

    @Test func aReorderWithoutChangeEndsThePendingOrder() async {
        let rows = [ownRow(), ownRow()]
        let model = EPGSourceWriteModel(ports: ports(reorder: { .unchanged }))

        model.moveDown(rows: rows, id: rows[0].id)

        #expect(await waitUntil { !model.isBusy })
        #expect(model.pendingOrder == nil, "„unverändert“ ist ein bestätigtes Ergebnis")
        #expect(model.notice == nil)
    }

    @Test func aRemoteReorderWinsOverAFinishedPendingOrder() async {
        let rows = [ownRow(), ownRow()]
        let model = EPGSourceWriteModel(ports: ports())
        model.moveDown(rows: rows, id: rows[0].id)
        #expect(await waitUntil { !model.isBusy })
        model.rowsDidChange()

        // Ein zweites Gerät sortiert um: Die Seite zeigt, was die Abfrage liefert.
        let remote = [rows[0], rows[1]]
        #expect(EPGSourceReorderPlan.applying(pending: model.pendingOrder, to: remote).map(\.id) == remote.map(\.id))
    }

    @Test func aConfirmedAdoptionEndsThePendingOrderEvenWithoutAnIDChange() async throws {
        // [ownA, ownB, L1, L2], L1 hinter L2: Nach der Übernahme stehen dieselben Kennungen in derselben Folge da.
        let playlists = [Source(kind: .m3uURL, displayName: "P1"), Source(kind: .m3uURL, displayName: "P2")]
        for playlist in playlists { playlist.epgOverrideSetAt = Date(timeIntervalSince1970: 1) }
        let ownIDs = [UUID(), UUID()]
        func create(_ id: UUID, _ index: Int) -> EPGSourceChange {
            EPGChangeRow(
                changeID: UUID(), entryID: id, kindRaw: EPGChangeKind.create.rawValue, counter: 0,
                createdAt: Date(timeIntervalSince1970: 1), displayName: "Q", addressVersionID: UUID(), flag: true,
                intervalHours: nil, sortIndex: index, legacyPlaylistSourceID: nil
            ).makeModel()
        }
        let created = [create(ownIDs[0], 0), create(ownIDs[1], 1)]
        let before = EPGSourceListState.build(sources: playlists, changes: created, metas: [], addresses: nil)
        let firstLegacy = try #require(before.ownRows.first { $0.kind == .legacy })
        let adopt = EPGChangeRow(
            changeID: UUID(), entryID: firstLegacy.id, kindRaw: EPGChangeKind.adopt.rawValue, counter: 0,
            createdAt: Date(timeIntervalSince1970: 2), displayName: "N", addressVersionID: UUID(), flag: true,
            intervalHours: nil, sortIndex: 2, legacyPlaylistSourceID: firstLegacy.playlistID
        ).makeModel()
        let after = EPGSourceListState.build(sources: playlists, changes: created + [adopt], metas: [], addresses: nil)
        #expect(after.rowIDs == before.rowIDs, "die Kennungen ändern sich bei der Übernahme nicht")

        let model = EPGSourceWriteModel(ports: ports())
        model.moveDown(rows: before.ownRows, id: firstLegacy.id)
        #expect(model.pendingOrder != nil)
        #expect(await waitUntil { !model.isBusy })
        #expect(model.pendingOrder != nil, "bestätigt, aber noch nicht sichtbar")

        // Wie die Seite: `.onChange(of: pendingOrderTrigger(of: state))` ruft bei einer Änderung `rowsDidChange()`.
        if EPGSourceWriteModel.pendingOrderTrigger(of: after) != EPGSourceWriteModel.pendingOrderTrigger(of: before) {
            model.rowsDidChange()
        }
        #expect(model.pendingOrder == nil, "der Auslöser der Seite sah die Übernahme")
    }

    @Test func aNextDropReplacesAConfirmedPendingOrderThatNeverShowed() async {
        let rows = [ownRow(), ownRow(), ownRow()]
        let model = EPGSourceWriteModel(ports: ports())
        model.moveDown(rows: rows, id: rows[0].id)
        #expect(await waitUntil { !model.isBusy })
        #expect(model.pendingOrder == [rows[1].id, rows[0].id, rows[2].id])

        // Wie die Seite: Der nächste Zug geht von der **angezeigten** Folge aus, nicht von der Abfrage.
        let shown = EPGSourceReorderPlan.applying(pending: model.pendingOrder, to: rows)
        #expect(shown.map(\.id) == [rows[1].id, rows[0].id, rows[2].id])
        model.moveDown(rows: shown, id: rows[0].id)

        #expect(model.pendingOrder == [rows[1].id, rows[2].id, rows[0].id], "der Zug bezieht sich auf die angezeigte Folge")
        #expect(await waitUntil { !model.isBusy })
    }

    @Test func leavingThePageEndsAConfirmedPendingOrder() async {
        let rows = [ownRow(), ownRow()]
        let model = EPGSourceWriteModel(ports: ports())
        model.moveDown(rows: rows, id: rows[0].id)
        #expect(await waitUntil { !model.isBusy })
        #expect(model.pendingOrder != nil)

        model.stop()

        #expect(model.pendingOrder == nil)
    }

    @Test func aMoveThatChangesNothingStartsNoJob() async {
        let calls = Calls()
        let rows = [ownRow(), ownRow()]
        let model = EPGSourceWriteModel(ports: ports(calls: calls))

        model.moveUp(rows: rows, id: rows[0].id)
        model.drop(rows: rows, from: IndexSet(integer: 0), to: 1)

        #expect(model.isBusy == false)
        #expect(model.pendingOrder == nil)
        #expect(await calls.names.isEmpty)
    }

    @Test func movingALegacyRowCarriesTheLocalisedAdoptionName() async {
        let seen = Seen()
        let model = EPGSourceWriteModel(ports: .init(
            setEnabled: { _, _, _ in }, setProviderEnabled: { _, _, _ in },
            reorder: { plan, name in await seen.set(name); _ = plan; return .changed }, syncAll: { _ in }
        ))
        let rows = [ownRow(), legacyRow()]

        model.moveUp(rows: rows, id: rows[1].id)

        #expect(await waitUntil { !model.isBusy })
        #expect(await seen.value == rows[1].adoptionName)
        #expect(await seen.value.isEmpty == false)
    }

    // MARK: - W-18, W-19: Auftrag

    @Test func aLateWriteReturnAfterTeardownAssignsNothing() async {
        let hold = Hold()
        var model: EPGSourceWriteModel? = EPGSourceWriteModel(ports: ports(hold: hold))
        weak var probe = model

        model?.setEnabled(row: ownRow(), enabled: false)
        #expect(await hold.waitUntilArrived(1))
        model = nil
        #expect(probe == nil, "der laufende Auftrag hält das Modell nicht fest")
        await hold.open()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(probe == nil)
    }

    @Test func aSecondWriteDuringAWriteIsIgnored() async {
        let calls = Calls()
        let hold = Hold()
        let model = EPGSourceWriteModel(ports: ports(calls: calls, hold: hold))

        model.setEnabled(row: ownRow(), enabled: false)
        #expect(model.isBusy)
        model.setEnabled(row: ownRow(), enabled: false)
        model.setProviderEnabled(row: legacyRow(), enabled: false)
        #expect(await hold.waitUntilArrived(1))
        #expect(await calls.names == ["setEnabled"], "nur die erste Handlung läuft")

        await hold.open()
        #expect(await waitUntil { !model.isBusy })
        model.setEnabled(row: ownRow(), enabled: false)
        #expect(await waitUntil { !model.isBusy })
        #expect(await calls.names == ["setEnabled", "setEnabled"], "danach geht es wieder")
    }

    @Test func theSlotStaysTakenUntilTheCallReturnsEvenAfterThePageLeft() async {
        let hold = Hold()
        let model = EPGSourceWriteModel(ports: ports(hold: hold))
        model.setEnabled(row: ownRow(), enabled: false)
        #expect(await hold.waitUntilArrived(1))

        model.stop()

        #expect(model.isBusy, "Verlassen der Seite gibt den Platz nicht frei")
        await hold.open()
        #expect(await waitUntil { !model.isBusy })
    }

    @Test func aFailureShowsAFixedMessageInTheSectionOfTheAction() async {
        let model = EPGSourceWriteModel(ports: .init(
            setEnabled: { _, _, _ in throw EPGSourceError.limitReached },
            setProviderEnabled: { _, _, _ in throw EPGAdoptionError.credentialUnavailable },
            reorder: { _, _ in .changed }, syncAll: { _ in }
        ))

        model.setEnabled(row: ownRow(), enabled: true)
        #expect(await waitUntil { !model.isBusy })
        #expect(model.notice == .init(message: .limitReached, scope: .ownSources))

        model.setProviderEnabled(row: legacyRow(), enabled: false)
        #expect(await waitUntil { !model.isBusy })
        #expect(model.notice == .init(message: .keychainUnreadable, scope: .playlists), "die nächste Handlung ersetzt die Meldung")
    }

    @Test func everyErrorMapsToAFixedMessage() {
        typealias Model = EPGSourceWriteModel
        #expect(Model.message(for: EPGSourceError.unknownSource) == .unknownSource)
        #expect(Model.message(for: EPGAdoptionError.unknownPlaylist) == .unknownSource)
        #expect(Model.message(for: ImportError.sourceRemoved) == .unknownSource)
        #expect(Model.message(for: EPGAdoptionError.addressMissingOnDevice) == .addressMissing)
        #expect(Model.message(for: EPGSourceActionError.parentalLocked) == .parentalLocked)
        #expect(Model.message(for: EPGSourceActionError.interrupted) == .saveFailed)
        #expect(Model.message(for: ActivityQuiesced()) == .saveFailed)
        #expect(Model.message(for: CancellationError()) == .saveFailed)
    }

    // MARK: - W-17, W-21: Hintergrund

    @Test func theAppBackgroundHookReachesTheCoordinator() async throws {
        let service = "de.lokalwerk.iptv.tests.b905.pr6b.\(UUID().uuidString)"
        defer {
            SecItemDelete([
                kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
            ] as CFDictionary)
        }
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let store = EPGAddressStore(backend: KeychainEPGAddressAccounts(service: service, synchronizable: true))
        let cache = ChannelCacheRepository.make(modelContainer: container)
        cache.setSourcesGateForTesting(true)
        cache.setEPGAddressStoreForTesting(store)
        defer { EPGRefreshCoordinator.release(container: container) }
        let entry = try await EPGSourceRepository(modelContainer: container, addressStore: store)
            .create(name: "Q", address: "https://epg.example.test/guide.xml")
        let hold = Hold()
        let coordinator = EPGCoordinatorEntry.coordinator(container: container, cache: cache, download: { _, _, _ in
            await hold.pass()
            throw CancellationError()
        })
        let run = Task { await coordinator.syncNow(.external(entryID: entry)) }
        #expect(await hold.waitUntilArrived(1))
        let epoch = coordinator.backgroundEpoch

        // Geschlossen: ein Nichts.
        await EPGCoordinatorEntry.appDidEnterBackground(container: container, gateIsOpen: false)
        #expect(coordinator.backgroundEpoch == epoch)
        #expect(await coordinator.queueSnapshot().running == .external(entryID: entry))

        // Offen: Die Meldung erreicht den Koordinator, der Lauf endet.
        await EPGCoordinatorEntry.appDidEnterBackground(container: container, gateIsOpen: true)
        #expect(coordinator.backgroundEpoch == epoch + 1)
        await hold.open()
        _ = await run.value
        #expect(await coordinator.queueSnapshot().running == nil)
    }

    @Test func closedGateActionsWriteNothing() async {
        let model = EPGSourceWriteModel()

        model.setEnabled(row: ownRow(), enabled: false)

        #expect(await waitUntil { !model.isBusy })
        #expect(model.notice == .init(message: .saveFailed, scope: .ownSources), "ohne Anschluss lehnt jede Handlung ab")
        #expect(EPGSourcesReleaseGate.isOfferedInThisBuild == true)
    }
}

/// B-905 PR 6b, Plan §24.5 W-15, W-16 und N-11: „Alle jetzt synchronisieren“ am Schreibmodell.
@Suite @MainActor struct EPGSourceWriteSyncHostedTests {
    // MARK: - W-15, W-16, N-11: „Alle jetzt“

    @Test func anUnreadablePlanReportsWithoutState() async {
        let model = EPGSourceWriteModel(ports: ports(syncAll: { throw EPGRefreshError.unreadable }))

        model.syncAll(activePlaylist: nil)

        #expect(await waitUntil { model.notice != nil })
        #expect(model.notice == .init(message: .syncFailed, scope: .actions))
        #expect(model.isBusy == false)
        #expect(model.pendingOrder == nil)
    }

    @Test func leavingThePageNeverCancelsARun() async {
        let hold = Hold()
        let flag = Seen()
        let model = EPGSourceWriteModel(ports: ports(syncAll: {
            await hold.pass()
            await flag.set(Task.isCancelled ? "cancelled" : "alive")
        }))

        model.syncAll(activePlaylist: nil)
        #expect(await hold.waitUntilArrived(1))
        model.stop()
        await hold.open()

        for _ in 0..<200 where await flag.value.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(await flag.value == "alive", "G-3: Der Durchlauf läuft nach Verlassen der Seite weiter")
    }

    @Test func syncingALegacyRowNeverAdopts() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let playlist = Source(kind: .m3uURL, displayName: "Alt")
        playlist.epgOverrideSetAt = .now
        let context = ModelContext(container)
        context.insert(playlist)
        try context.save()
        let id = playlist.id
        let cache = ChannelCacheRepository.make(modelContainer: container)
        cache.setSourcesGateForTesting(true)
        let recorder = Seen()
        let coordinator = EPGRefreshCoordinator(
            container: container,
            dependencies: EPGRefreshDependencies(
                cache: cache,
                refreshProvider: { playlist, _ in await recorder.set(playlist.uuidString); return .refreshed(programmeCount: 1) },
                loadAddress: { _ in nil }, download: { _, _, _ in throw CancellationError() }
            )
        )
        let calls = Calls()
        let model = EPGSourceWriteModel(ports: .init(
            setEnabled: { _, _, _ in await calls.note("setEnabled") },
            setProviderEnabled: { _, _, _ in await calls.note("provider") },
            reorder: { _, _ in await calls.note("reorder"); return .changed },
            syncAll: { active in
                await calls.note("syncAll")
                _ = try await coordinator.syncAllNow(activePlaylist: active)
            }
        ))

        model.syncAll(activePlaylist: id)
        for _ in 0..<400 where await recorder.value.isEmpty { try await Task.sleep(for: .milliseconds(5)) }

        #expect(await recorder.value == id.uuidString, "nur geladen")
        #expect(await calls.names == ["syncAll"], "Laden ruft keine Handlung der Liste auf")
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<EPGSourceChange>()) == 0, "nichts übernommen")
    }

    /// R-6 (Klasse R, PR #900): Der Fehler eines älteren Laufs von „Alle jetzt“ überschreibt nie den Stand eines neueren.
    @Test func aLateSyncAllFailureOfAnOlderRunIsDropped() async {
        let hold = Hold()
        let attempts = Calls()
        let model = EPGSourceWriteModel(ports: ports(syncAll: {
            await attempts.note("try")
            if await attempts.names.count == 1 {
                await hold.pass()
                throw EPGRefreshError.unreadable
            }
        }))
        model.syncAll(activePlaylist: nil)
        #expect(await hold.waitUntilArrived(1))
        model.syncAll(activePlaylist: nil)
        for _ in 0..<200 where await attempts.names.count < 2 { try? await Task.sleep(for: .milliseconds(5)) }

        await hold.open()
        try? await Task.sleep(for: .milliseconds(60))

        #expect(model.notice == nil, "der ältere Lauf meldet nichts mehr")
    }

    @Test func anOldSyncMessageEndsWithTheNextAttempt() async {
        let attempts = Calls()
        let model = EPGSourceWriteModel(ports: ports(syncAll: {
            await attempts.note("try")
            if await attempts.names.count == 1 { throw EPGRefreshError.unreadable }
        }))
        model.syncAll(activePlaylist: nil)
        #expect(await waitUntil { model.notice != nil })

        model.syncAll(activePlaylist: nil)

        #expect(model.notice == nil, "der neue Versuch löscht die alte Meldung sofort")
        for _ in 0..<200 where await attempts.names.count < 2 { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(await attempts.names.count == 2)
        #expect(model.notice == nil, "und sie kommt nach dem Erfolg nicht wieder")
    }
}

private actor Seen {
    private(set) var value = ""
    func set(_ new: String) { value = new }
}

/// B-905 PR 9, Plan §26.5 G-14 und G-18: der Systemauftrag für „Jetzt synchronisieren“ und seine Verdrahtung.
@Suite @MainActor struct EPGSourceWriteCarrierHostedTests {
    /// G-14: Ein voller Lauf des EPG-Trägers (anmelden, vom System gestartet, Schein offen) öffnet nie die Vordergrund-Schranke
    /// des Playlist-Imports (B-744): Sie hängt allein an `ImportBackgroundRuntime.isCarrierActive`.
    @Test func theEPGCarrierNeverOpensThePlaylistGate() async {
        let carrier = EPGSyncCarrier(isOffered: { true })
        let submitted = Mutex<String?>(nil)
        carrier.install(EPGSyncCarrier.Hooks(
            submit: { id in submitted.withLock { $0 = id }; return true },
            complete: { _, _ in }, publish: { _, _ in }, raiseEpochs: { _ in }, notifyBackground: { _ in }
        ))
        let hold = Hold()
        let lease = Task.detached { _ = await carrier.carry { await hold.pass() } }
        #expect(await hold.waitUntilArrived(1))
        let id = submitted.withLock { $0 }
        #expect(id?.hasPrefix(EPGSyncCarrier.identifierPrefix) == true)

        #expect(carrier.systemDidStart(id: id ?? "") == true, "der EPG-Auftrag trägt")
        #expect(ImportBackgroundRuntime.shared.isCarrierActive == false, "die Schranke des Playlist-Imports bleibt zu")

        await hold.open()
        await lease.value
        #expect(ImportBackgroundRuntime.shared.isCarrierActive == false)
    }

    /// G-18: Der Einstieg der App reicht den Trägerzustand an den Koordinator durch. Mit Träger enden nur nicht getragene
    /// Läufe, ohne ihn alle; ein geschlossener Schalter ist ein Nichts. (tvOS ruft ohne Parameter und endet wie zuvor.)
    @Test func theBackgroundHookPassesTheCarrierState() async throws {
        let service = "de.lokalwerk.iptv.tests.b905.pr9.\(UUID().uuidString)"
        defer {
            SecItemDelete([
                kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
            ] as CFDictionary)
        }
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let store = EPGAddressStore(backend: KeychainEPGAddressAccounts(service: service, synchronizable: true))
        let cache = ChannelCacheRepository.make(modelContainer: container)
        cache.setSourcesGateForTesting(true)
        cache.setEPGAddressStoreForTesting(store)
        defer { EPGRefreshCoordinator.release(container: container) }
        let repository = EPGSourceRepository(modelContainer: container, addressStore: store)
        let carriedEntry = try await repository.create(name: "A", address: "https://epg.example.test/a.xml")
        let plainEntry = try await repository.create(name: "B", address: "https://epg.example.test/b.xml")
        let hold = Hold()
        let coordinator = EPGCoordinatorEntry.coordinator(container: container, cache: cache, download: { _, _, _ in
            await hold.pass()
            throw CancellationError()
        })
        let carriedTarget = EPGRefreshTarget.external(entryID: carriedEntry)
        let carried = Task {
            await coordinator.syncNow(carriedTarget, since: coordinator.admissionEpoch(carried: true), carried: true)
        }
        #expect(await hold.waitUntilArrived(1))
        let plain = Task { await coordinator.syncNow(.external(entryID: plainEntry)) }
        #expect(await waitUntilQueued(coordinator, [.external(entryID: plainEntry)]))
        let epoch = coordinator.backgroundEpoch

        // Geschlossen: ein Nichts.
        await EPGCoordinatorEntry.appDidEnterBackground(container: container, ending: .uncarriedRuns, gateIsOpen: false)
        #expect(coordinator.backgroundEpoch == epoch)

        // Mit Träger: nur der ungetragene Lauf endet.
        await EPGCoordinatorEntry.appDidEnterBackground(container: container, ending: .uncarriedRuns, gateIsOpen: true)
        #expect(await plain.value == nil)
        #expect(await coordinator.queueSnapshot().running == carriedTarget, "der getragene Lauf läuft weiter")

        // Ohne Träger: alles endet.
        await EPGCoordinatorEntry.appDidEnterBackground(container: container, ending: .allRuns, gateIsOpen: true)
        await hold.open()
        #expect(await carried.value == nil)
        #expect(await coordinator.queueSnapshot().running == nil)
    }
}

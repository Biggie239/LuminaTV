import Foundation
import Security
import SwiftData
import SwiftUI
import Synchronization
import Testing
import UIKit
import IPTVDesignSystem
import IPTVEPG
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

/// B-905 PR 6c, Klasse R (Plan §24.17/§24.18 AR-7, AR-8, Nutzerentscheide R-2 und R-5): Ein asynchroner
/// Rücklauf schreibt in Formularmeldung oder Entwurf nur, wenn er zum **aktuellen Formularvorgang** gehört. Die Tests laufen
/// über die produktiven Verbindungen: das Schreibmodell mit seinen Anschlüssen, und für die Ansichten die eine benannte
/// Entscheidung `EPGSourceFormLogic`, deren Gebrauch ein Quelltext-Beleg festhält.
@Suite @MainActor struct EPGFormSessionHostedTests {
    private struct LateFailure: Error {}

    /// Wartet kurz, damit ein **verworfener** Rücklauf Gelegenheit hätte zu wirken (negative Aussage, gedeckelt).
    private func settle() async { try? await Task.sleep(for: .milliseconds(60)) }

    // MARK: - R-1, R-2, R-3: Meldungen gehören zu ihrem Formularvorgang

    @Test func aLateSyncFailureNeverAppearsInAnotherForm() async {
        let hold = FormHold()
        let model = EPGSourceWriteModel(ports: formPorts(sync: { await hold.pass(); throw LateFailure() }))
        let first = openForm(model)
        model.sync(row: formOwnRow(), session: first)
        #expect(await hold.waitUntilArrived(1))

        // Der Nutzer verlässt die Details und öffnet das Hinzufügen-Formular.
        model.formDidDisappear(first)
        let second = openForm(model)
        await hold.open()
        await settle()

        #expect(model.notice == nil, "der späte Fehler erscheint in keinem Formular")
        #expect(model.formNotice(for: second) == nil)
    }

    @Test func aLateSyncFailureWithoutABoardEntryIsDroppedToo() async {
        // Der Weg `.failed(nil)` ohne Rückwurf: dieselbe Meldestelle.
        let hold = FormHold()
        let model = EPGSourceWriteModel(ports: formPorts(sync: { await hold.pass(); return .failed(nil) }))
        let first = openForm(model)
        model.sync(row: formOwnRow(), session: first)
        #expect(await hold.waitUntilArrived(1))
        model.formDidDisappear(first)
        let second = openForm(model)
        await hold.open()
        await settle()

        #expect(model.notice == nil)
        #expect(model.formNotice(for: second) == nil)
    }

    @Test func aLateSaveFailureOfAClosedFormIsDropped() async {
        let hold = FormHold()
        let model = EPGSourceWriteModel(ports: formPorts(hold: hold, create: { throw LateFailure() }))
        let first = openForm(model)
        model.create(name: "A", address: "https://a.example.test/g.xml", session: first) {}
        #expect(await hold.waitUntilArrived(1))
        model.formDidDisappear(first)
        let second = openForm(model)
        await hold.open()

        #expect(await formWait { !model.isBusy }, "der Platz wird trotzdem frei")
        #expect(model.notice == nil, "keine neue Meldungsfläche: Der Fehler eines geschlossenen Formulars wird verworfen")
        #expect(model.formNotice(for: second) == nil)
    }

    @Test func aFormNoticeDoesNotOutliveItsForm() async {
        let model = EPGSourceWriteModel(ports: formPorts(create: { throw LateFailure() }))
        let first = openForm(model)
        model.create(name: "A", address: "https://a.example.test/g.xml", session: first) {}
        #expect(await formWait { !model.isBusy })
        #expect(model.formNotice(for: first)?.message == .saveFailed, "im eigenen Formular steht sie")

        model.formDidDisappear(first)
        let second = openForm(model)

        #expect(model.notice == nil, "mit dem Formular endet seine Meldung")
        #expect(model.formNotice(for: second) == nil, "das nächste Formular zeigt sie nie")
    }

    // MARK: - AR-7: Detail → Adresse → Detail, beide Reihenfolgen der Ansichts-Rückrufe

    @Test(.serialized, arguments: [true, false]) func aLateErrorOfTheFirstVisitNeverReachesTheReturnVisit(disappearsFirst: Bool) async {
        let hold = FormHold()
        let model = EPGSourceWriteModel(ports: formPorts(sync: { await hold.pass(); throw LateFailure() }))
        let detail = openForm(model)
        model.sync(row: formOwnRow(), session: detail)
        #expect(await hold.waitUntilArrived(1))

        // Hin: Die Adressseite erscheint; das Detail verschwindet davor oder danach.
        let address = EPGFormSession()
        if disappearsFirst {
            model.formDidDisappear(detail)
            model.formDidAppear(address)
        } else {
            model.formDidAppear(address)
            model.formDidDisappear(detail)
        }
        #expect(model.activeForm == address, "das verspätete Verschwinden des Details löscht die Adresse nicht")

        // Zurück: Das Detail erscheint mit **neuer** Kennung; die Adressseite verschwindet davor oder danach.
        let returned = EPGFormSession()
        if disappearsFirst {
            model.formDidDisappear(address)
            model.formDidAppear(returned)
        } else {
            model.formDidAppear(returned)
            model.formDidDisappear(address)
        }
        #expect(model.activeForm == returned, "das verspätete Verschwinden der Adresse löscht den Rückweg nicht")
        await hold.open()
        await settle()

        #expect(model.notice == nil, "der Fehler des ersten Besuchs erscheint im zweiten nicht")
        #expect(model.formNotice(for: returned) == nil)
    }

    @Test func twoSyncAttemptsInOneFormShowOnlyTheLatestOutcome() async {
        let hold = FormHold()
        let calls = FormCalls()
        let model = EPGSourceWriteModel(ports: formPorts(calls: calls, sync: {
            if await calls.names.count == 1 {
                await hold.pass()
                throw EPGSourceActionError.parentalLocked
            }
            return .failed(nil)
        }))
        let form = openForm(model)
        model.sync(row: formOwnRow(), session: form)
        #expect(await hold.waitUntilArrived(1))
        model.sync(row: formOwnRow(), session: form)
        #expect(await formWait { model.formNotice(for: form)?.message == .syncFailed })

        await hold.open()
        await settle()

        #expect(model.formNotice(for: form)?.message == .syncFailed, "der ältere Versuch überschreibt den jüngeren nie")
    }

    @Test func aSuccessAfterTheFormClosedRunsNoFormEffect() async {
        let hold = FormHold()
        let model = EPGSourceWriteModel(ports: formPorts(hold: hold))
        let form = openForm(model)
        var closed = false
        model.create(name: "A", address: "https://a.example.test/g.xml", session: form) { closed = true }
        #expect(await hold.waitUntilArrived(1))
        model.formDidDisappear(form)
        await hold.open()

        #expect(await formWait { !model.isBusy })
        await settle()
        #expect(closed == false, "ein schon verschwundenes Formular schließt und quittiert nichts")
    }

    // MARK: - R-5: Felder gesperrt, der Erfolg quittiert den eingereichten Entwurf

    @Test(arguments: ["create", "rename", "setAddress"]) func theFieldsAreLockedWhileSavingAndOpenAgainAfterwards(
        action: String
    ) async {
        // Hinzufügen (Name und Adresse), Umbenennen (Name), Adresswechsel (Adresse): derselbe Auftragsplatz.
        let hold = FormHold()
        let model = EPGSourceWriteModel(ports: formPorts(hold: hold))
        let form = openForm(model)
        let row = formOwnRow()
        #expect(EPGSourceFormLogic.fieldsAreLocked(isBusy: model.isBusy) == false)

        switch action {
        case "create": model.create(name: "A", address: "https://a.example.test/g.xml", session: form) {}
        case "rename": model.rename(row: row, name: "B", session: form) {}
        default: model.setAddress(row: row, address: "https://b.example.test/g.xml", session: form) {}
        }
        #expect(await hold.waitUntilArrived(1))

        #expect(EPGSourceFormLogic.fieldsAreLocked(isBusy: model.isBusy), "während des Sicherns gesperrt")
        await hold.open()
        #expect(await formWait { !model.isBusy })
        #expect(EPGSourceFormLogic.fieldsAreLocked(isBusy: model.isBusy) == false, "danach wieder frei")
    }

    @Test func everyInputFieldUsesTheOneLockDecision() throws {
        // Die Ansichten sind ohne Oberfläche nicht prüfbar; also steht die Entscheidung in einer Funktion, und dieser Beleg
        // hält fest, dass jedes Feld genau sie benutzt: Hinzufügen (Name, Adresse), Umbenennen (Name), Adresswechsel.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let add = try String(contentsOf: root.appendingPathComponent("iOS/EPGSourceAddScreen.swift"), encoding: .utf8)
        let detail = try String(contentsOf: root.appendingPathComponent("iOS/EPGSourceDetailScreen.swift"), encoding: .utf8)
        func count(_ needle: String, in text: String) -> Int { text.components(separatedBy: needle).count - 1 }
        #expect(count("EPGSourceFormLogic.fieldsAreLocked(isBusy: write.isBusy)", in: add) == 1)
        #expect(count(".disabled(isLocked)", in: add) == 2, "Name und Adressfeld des Hinzufügens")
        #expect(count("EPGAddressFieldsSection(draft: draft, isLocked: isLocked)", in: add) == 1)
        #expect(count("fieldsAreLocked(isBusy: write.isBusy)", in: detail) == 2, "Name des Details und Adressseite")
        #expect(count("EPGAddressFieldsSection(draft: draft, isLocked: EPGSourceFormLogic.fieldsAreLocked", in: detail) == 1)
    }

    @Test func aSuccessAcknowledgesExactlyTheSubmittedDraft() {
        let draft = EPGSourceDetailDraft()
        draft.editName("  Erster Name ")
        draft.nameSaved(submitted: "Erster Name")
        #expect(draft.editedName == nil, "der eingereichte Entwurf ist quittiert")

        draft.editName("Zweiter Name")
        draft.nameSaved(submitted: "Erster Name")
        #expect(draft.editedName == "Zweiter Name", "ein anderer Entwurf bleibt stehen")
    }

    // MARK: - AR-8: deletedHere

    @Test func aRefusedDeleteRevertsTheDeletedHereMark() async {
        let model = EPGSourceWriteModel(ports: {
            var ports = formPorts()
            ports.delete = { _, _ in throw EPGSourceActionError.parentalLocked }
            return ports
        }())
        let form = openForm(model)
        var deletedHere = true
        var closed = false

        model.delete(row: formOwnRow(), session: form, onSuccess: { closed = true }, onFailure: { deletedHere = false })

        #expect(await formWait { !model.isBusy })
        #expect(closed == false)
        #expect(deletedHere == false, "die Vormerkung „hier gelöscht“ ist zurückgenommen")
        #expect(
            EPGSourceFormLogic.closure(isGone: true, hasSeenRow: true, deletedHere: deletedHere) == .closeAndReport,
            "wird die Quelle später anderswo gelöscht, nennt die Liste es wieder"
        )
        #expect(model.formNotice(for: form)?.message == .parentalLocked)
    }
}

// MARK: - Integrierter offener Ablauf 5b + 5c + 5d über den echten App-Einstieg (Plan §23.11)

/// **Integrierter Nachweis vor Schalter-Freigabe** (Plan §23.11): prüft 5b (Koordinator), 5c (Abgleich über den
/// produktiven Einhängepunkt `.autoRefreshTriggerWatch` + `AppResetController.buildEngine`) und 5d
/// (`NowNextViewStore` / `SourceSignalGate` unter `EPGConsumerGuard.current`) mit geöffnetem Freigabeschalter.
@Suite(.serialized) @MainActor struct EPGOpenFlowIntegrationHostedTests {
    private func makeService() -> String { "de.lokalwerk.iptv.tests.b905.openflow.\(UUID().uuidString)" }
    private func cleanUp(_ service: String) { openFlowCleanUp(service) }
    private func writeXMLTV(channel: String, title: String) throws -> URL { try openFlowWriteXMLTV(channel: channel, title: title) }
    private func waitUntil(_ condition: @MainActor () async -> Bool) async -> Bool { await openFlowWaitUntil(condition) }

    private func makeResetLocation() throws -> (URL, AppResetMarkerLocation) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reset-openflow-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let markerURL = dir.appendingPathComponent("reset-marker.json")
        let cursorURL = dir.appendingPathComponent("reset-cursor.json")
        return (dir, AppResetMarkerLocation(
            store: FileAppResetStateStore(fileURL: markerURL, installID: "b905-openflow-test"),
            cursorStore: FileResetSignalCursorStore(fileURL: cursorURL, installID: "b905-openflow-test"),
            protectedFileURL: markerURL, protectedCursorFileURL: cursorURL
        ))
    }

    private func makeResetEngine(
        location: AppResetMarkerLocation, container: ModelContainer, keychain: OpenFlowSpyKeychain, addresses: EPGAddressStore
    ) throws -> AppResetEngine {
        try AppResetController().buildEngine(
            location: location, container: container, participants: [],
            files: OpenFlowNoOpFiles(), keychain: keychain, userDefaults: OpenFlowNoOpDefaults(),
            parentalControl: OpenFlowNoOpParental(), epgAddressStore: addresses
        )
    }

    private func waitForReconcile(_ coordinator: EPGRefreshCoordinator, after runsBefore: Int) async throws {
        try #require(await waitUntil {
            let runs = await coordinator.reconcileRunCount
            let idle = await coordinator.isReconcileIdle
            return runs > runsBefore && idle
        })
    }

    /// 1) iCloud-Änderung über den produktiven Einhängepunkt (`.autoRefreshTriggerWatch`, kein manueller Abgleich):
    /// schaltet Quelle A ab, Verbraucher wechselt über die echte Epoche sichtbar auf Quelle B („Heute Journal“).
    @Test(arguments: [true, false])
    func iCloudChangeReconcilesViaMountedWatcherAndSwitchesConsumerToSecondSource(usesExpectedScope: Bool) async throws {
        #expect(EPGSourcesReleaseGate.isOfferedInThisBuild && EPGConsumerGuard.current.isEnforced)
        let service = makeService(), container = try ModelContainerFactory.makeInMemoryContainer()
        defer { cleanUp(service); EPGRefreshCoordinator.release(container: container) }
        let addresses = EPGAddressStore(backend: KeychainEPGAddressAccounts(service: service, synchronizable: true))
        let cache = ChannelCacheRepository.make(modelContainer: container)
        cache.setEPGAddressStoreForTesting(addresses)
        let playlist = Source(kind: .m3uURL, displayName: "Hauptliste")
        let playlistID = playlist.id
        let ctx = ModelContext(container)
        ctx.insert(playlist)
        try ctx.save()
        let repo = EPGSourceRepository(modelContainer: container, addressStore: addresses)
        let sourceA = try await repo.create(name: "Quelle A", address: "https://epg.example.test/a.xml")
        let sourceB = try await repo.create(name: "Quelle B", address: "https://epg.example.test/b.xml")
        let download: @Sendable (URL, Int, Bool) async throws -> URL = { [self] url, _, _ in
            try await MainActor.run { try self.writeXMLTV(channel: "ard.de", title: url.path.contains("a.xml") ? "Tagesschau" : "Heute Journal") }
        }
        let reports = await EPGCoordinatorEntry.runAutomaticPass(
            container: container, activePlaylist: playlistID, network: .unmetered, now: .now, cache: cache, download: download
        )
        #expect(reports.filter { $0.result == .updated(count: 1, truncated: false) }.count == 2 && sourceA != sourceB)
        let lookup = try #require(LiveProgrammeLayout.channelLookup(tvgID: "ard.de", name: "Das Erste", shiftSeconds: 0))
        let listStore = NowNextViewStore(container: container, sourceID: playlistID)
        await listStore.rowAppeared(lookup, at: .now)
        #expect(await waitUntil { listStore.entry(for: lookup)?.now?.title == "Tagesschau" })
        let orphanID = UUID(), orphanVersion = UUID()
        try addresses.markPending(entryID: orphanID, version: orphanVersion)
        try addresses.save(entryID: orphanID, address: "https://epg.example.test/orphan.xml", version: orphanVersion)
        let change = EPGSourceChange(
            entryID: sourceA, kindRaw: EPGChangeKind.enabled.rawValue,
            counter: 1, createdAt: .now.addingTimeInterval(5), flag: false
        )
        let cloudChange = CloudReconcileChange(
            row: change, existingRows: try ctx.fetch(FetchDescriptor<EPGSourceChange>()), playlist: playlist
        )
        let seams = EPGAutoRefreshSeams(cache: cache, addressStore: addresses, download: download, network: .offline)
        let publishedOwnEvent = try await observeCloudReconcile(
            container: container, playlistID: playlistID, seams: seams, change: cloudChange,
            usesExpectedScope: usesExpectedScope
        )
        #expect(addresses.versionState(entryID: orphanID, version: orphanVersion) == .absent)
        try #require(publishedOwnEvent == usesExpectedScope)
        listStore.suspend()
        listStore.resume()
        #expect(await waitUntil { listStore.entry(for: lookup)?.now?.title == "Heute Journal" })
    }

    /// 2) C24: Aktive Playlist mit eigenem Cache etablieren, über den produktiven Einhängepunkt (`autoRefreshTriggerWatch`)
    /// löschen → Altbestand geräumt und die App-Automatik lädt die externe Quelle bei alter Auswahl & ohne Startseite.
    @Test func lastDeletedPlaylistCleansProviderCacheViaWatcherAndStillRefreshesExternal() async throws {
        #expect(EPGSourcesReleaseGate.isOfferedInThisBuild)
        let service = makeService()
        defer { cleanUp(service) }
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let addresses = EPGAddressStore(backend: KeychainEPGAddressAccounts(service: service, synchronizable: true))
        let cache = ChannelCacheRepository.make(modelContainer: container)
        cache.setEPGAddressStoreForTesting(addresses)
        defer { EPGRefreshCoordinator.release(container: container) }

        let playlist = Source(kind: .m3uURL, displayName: "Letzte")
        let playlistID = playlist.id
        let ctx = ModelContext(container)
        ctx.insert(playlist)
        try ctx.save()
        let seed = CachedProgrammeDTO(
            channelTvgID: "ard.de", title: "Altbestand",
            start: .now.addingTimeInterval(-300), stop: .now.addingTimeInterval(1800)
        )
        try await cache.replaceProgrammes(sourceID: playlistID, [seed])
        let store = ProgrammeStore(modelContainer: container)
        #expect(try await store.hasVisibleProgrammes(sourceID: playlistID))

        let entry = try await EPGSourceRepository(modelContainer: container, addressStore: addresses)
            .create(name: "Übernommen", address: "https://epg.example.test/c24.xml")
        let downloads = Mutex(0)
        let download: @Sendable (URL, Int, Bool) async throws -> URL = { [self] _, _, _ in
            downloads.withLock { $0 += 1 }
            return try await MainActor.run { try self.writeXMLTV(channel: "zdf.de", title: "heute") }
        }
        let coordinator = EPGCoordinatorEntry.coordinator(container: container, cache: cache, download: download)
        let seams = EPGAutoRefreshSeams(cache: cache, addressStore: addresses, download: download, network: .unmetered)
        let window = try openFlowMountWatcher(
            container: container, committedSourceID: playlistID, isHomePrepared: false, seams: seams
        )
        defer { HostedWindowTeardown.abandonIfOpen(window, retaining: [container]) }
        try await waitForReconcile(coordinator, after: 0)
        #expect(downloads.withLock { $0 } == 0, "solange aktive Playlist existiert und Startseite nicht steht, wartet Automatik")

        // Letzte Playlist löschen (alte Auswahl bleibt stehen, Startseite weiter unvorbereitet) → Watcher räumt Cache,
        // `ProgrammeRefreshTriggerID` startet die App-Automatik neu und lädt die externe Quelle ohne manuellen Aufruf.
        ctx.delete(playlist)
        try ctx.save()
        #expect(await waitUntil { (try? await store.hasVisibleProgrammes(sourceID: playlistID)) == false })
        #expect(await waitUntil {
            let state = try? await cache.programmeRefreshState(sourceID: entry)
            return state?.lastRefreshAt != nil && downloads.withLock { $0 } == 1
        })
        await HostedWindowTeardown.close(window, retaining: [container])
    }

    private func makeDelayedWorld(service: String) async throws -> OpenFlowDelayedWorld {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let addresses = EPGAddressStore(backend: KeychainEPGAddressAccounts(service: service, synchronizable: true))
        let cache = ChannelCacheRepository.make(modelContainer: container)
        cache.setEPGAddressStoreForTesting(addresses)
        let playlist = Source(kind: .m3uURL, displayName: "P")
        let ctx = ModelContext(container)
        ctx.insert(playlist)
        try ctx.save()
        let entry = try await EPGSourceRepository(modelContainer: container, addressStore: addresses)
            .create(name: "Alt", address: "https://epg.example.test/stale.xml")
        let download: @Sendable (URL, Int, Bool) async throws -> URL = { [self] _, _, _ in
            try await MainActor.run { try self.writeXMLTV(channel: "ard.de", title: "Live") }
        }
        let coordinator = EPGCoordinatorEntry.coordinator(container: container, cache: cache, download: download)
        _ = await EPGCoordinatorEntry.runAutomaticPass(
            container: container, activePlaylist: playlist.id, network: .unmetered, now: .now, cache: cache, download: download
        )
        await EPGCoordinatorEntry.requestReconcile(container: container, playlists: [SourceSnapshot(copying: playlist)], cache: cache)
        try await waitForReconcile(coordinator, after: 0)
        return OpenFlowDelayedWorld(container: container, cache: cache, playlist: playlist, entry: entry, coordinator: coordinator)
    }

    /// 3) Verspätete Zustellung: echte `ProgrammeStore`-Lesung (`true`) wird an dauerhafter Schranke gehalten,
    /// konkretes Abgleich-Ereignis wird über Test-Scope zugeordnet, veraltete Antwort verworfen und neu gelesen.
    @Test func delayedDeliveryAcrossReconcileEventIsDiscardedAndRefreshedFromRealStore() async throws {
        #expect(EPGConsumerGuard.current.isEnforced)
        let service = makeService(), testScope = UUID()
        defer { cleanUp(service) }
        let world = try await makeDelayedWorld(service: service)
        defer { EPGRefreshCoordinator.release(container: world.container) }
        let playlistID = world.playlist.id, store = ProgrammeStore(modelContainer: world.container)
        let barrier = OpenFlowBarrier()
        let calls = Mutex(0), firstRead = Mutex<Bool?>(nil)
        var assigned: [SourceProgrammeSignal] = []
        let delayed = Task { @MainActor in
            await SourceSignalGate().refresh(
                read: {
                    let hasData = try await store.hasVisibleProgrammes(sourceID: playlistID)
                    if calls.withLock({ v -> Int in v += 1; return v }) == 1 {
                        firstRead.withLock { $0 = hasData }
                        await barrier.wait()
                    }
                    return hasData
                },
                consumerGuard: .current, onFailure: { _ in }, assign: { assigned.append($0) }
            )
        }
        defer {
            delayed.cancel()
            barrier.open()
        }
        try #require(await waitUntil { barrier.hasArrived })
        try #require(firstRead.withLock { $0 } == true, "angehaltene Erstlesung sah echten Bestand")
        let stream = ProgrammeGenerationEvents.events()
        let sawScopedEvent = Mutex(false)
        let eventTask = Task {
            for await event in stream where event.scope == testScope && event.sourceID == nil {
                sawScopedEvent.withLock { $0 = true }; break
            }
        }
        defer { eventTask.cancel() }
        let remote = ModelContext(world.container)
        remote.insert(EPGSourceChange(entryID: world.entry, kindRaw: EPGChangeKind.delete.rawValue, counter: 1, createdAt: .now.addingTimeInterval(5)))
        try remote.save()
        let playlists = [SourceSnapshot(copying: world.playlist)]
        await ProgrammeGenerationEvents.$currentScope.withValue(testScope) {
            await EPGCoordinatorEntry.requestReconcile(container: world.container, playlists: playlists, cache: world.cache)
        }
        try #require(await waitUntil {
            let idle = await world.coordinator.isReconcileIdle
            return sawScopedEvent.withLock { $0 } && idle
        })
        barrier.open()
        _ = await delayed.value
        #expect(calls.withLock { $0 } == 2 && assigned == [.absent])
    }

    @Test func barrierOpenedBeforeWaitNeverHangs() async {
        let barrier = OpenFlowBarrier()
        barrier.open()
        await barrier.wait()
        #expect(barrier.hasArrived)
    }

    /// 4) Produktive Reset-Komposition (`AppResetController.buildEngine`): Löschfehler hält `.deleteLocalKeychain`
    /// wiederholbar an (ohne lokale Löschung), Neuaufbau setzt am Zettel fort und bewahrt gültige synchronisierte Fassungen.
    @Test func resetRetryThroughProductiveCompositionHaltsOnFailureThenResumesCleanly() async throws {
        let service = makeService()
        defer { cleanUp(service) }
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let flaky = OpenFlowFailRemoveBackend(inner: KeychainEPGAddressAccounts(service: service, synchronizable: true), failRemove: false)
        let addresses = EPGAddressStore(backend: flaky)

        let controlEntry = try await EPGSourceRepository(modelContainer: container, addressStore: addresses)
            .create(name: "Bleibt", address: "https://epg.example.test/keep.xml")
        let controlVersion = try #require(try addresses.versions(entryID: controlEntry).first)
        let orphanEntry = UUID(), orphanVersion = UUID()
        try addresses.markPending(entryID: orphanEntry, version: orphanVersion)
        try addresses.save(entryID: orphanEntry, address: "https://verwaist.example.test/retry.xml", version: orphanVersion)
        flaky.setFailRemove(true)

        let (dir, location) = try makeResetLocation()
        defer { try? FileManager.default.removeItem(at: dir) }
        let spyKeychain = OpenFlowSpyKeychain(service: service)
        let quiesce = ActivityQuiesce()

        await #expect(throws: AppResetError.self) {
            try await ActivityQuiesce.$current.withValue(quiesce) {
                try await makeResetEngine(location: location, container: container, keychain: spyKeychain, addresses: addresses).run(scope: .ownLocal)
            }
        }
        #expect(spyKeychain.localDeletes == 0)
        if case .stepFailed(let step, _, _) = try location.store.load().lastFailure {
            #expect(step == .deleteLocalKeychain)
        } else {
            Issue.record("erwartet: stepFailed(.deleteLocalKeychain)")
        }
        #expect(addresses.versionState(entryID: orphanEntry, version: orphanVersion) == .present)
        #expect(try addresses.pendingWrites().count == 1)
        #expect(addresses.versionState(entryID: controlEntry, version: controlVersion) == .present)

        flaky.setFailRemove(false)
        let resumed = try await ActivityQuiesce.$current.withValue(quiesce) {
            try await makeResetEngine(location: location, container: container, keychain: spyKeychain, addresses: addresses).resumeIfNeeded()
        }
        #expect(resumed && spyKeychain.localDeletes == 1)
        #expect(addresses.versionState(entryID: orphanEntry, version: orphanVersion) == .absent)
        #expect(try addresses.pendingWrites().isEmpty)
        #expect(addresses.versionState(entryID: controlEntry, version: controlVersion) == .present)
    }
}

extension EPGOpenFlowIntegrationHostedTests {
    private struct CloudReconcileChange {
        let row: EPGSourceChange
        let before: EPGReconcileTriggerID
        let after: EPGReconcileTriggerID

        init(row: EPGSourceChange, existingRows: [EPGSourceChange], playlist: Source) {
            self.row = row
            before = .make(changes: existingRows, sources: [playlist], isActive: true, isTreeEnabled: true)
            after = .make(changes: existingRows + [row], sources: [playlist], isActive: true, isTreeEnabled: true)
        }
    }

    private func observeCloudReconcile(
        container: ModelContainer, playlistID: UUID, seams: EPGAutoRefreshSeams,
        change: CloudReconcileChange, usesExpectedScope: Bool
    ) async throws -> Bool {
        let ownScope = UUID(), foreignScope = UUID()
        let publishedScope = usesExpectedScope ? ownScope : foreignScope
        var scopedSeams = seams
        let submittedTriggers = Mutex([EPGReconcileTriggerID]())
        scopedSeams.scopeReconcile = { trigger, request in
            if trigger == change.after {
                await ProgrammeGenerationEvents.$currentScope.withValue(publishedScope) { await request() }
            } else {
                await request()
            }
            submittedTriggers.withLock { $0.append(trigger) }
        }
        let coordinator = EPGCoordinatorEntry.coordinator(container: container, cache: seams.cache, download: seams.download)
        // Die vorbereitenden Importe fordern selbst Abgleiche an. Erst deren Ende abwarten, dann den Startabgleich der Ansicht.
        try await waitForReconcile(coordinator, after: 0)
        let runsBeforeMount = await coordinator.reconcileRunCount
        let window = try openFlowMountWatcher(
            container: container, committedSourceID: playlistID, isHomePrepared: false, seams: scopedSeams
        )
        defer { HostedWindowTeardown.abandonIfOpen(window, retaining: [container]) }
        try #require(await waitUntil { (try? seams.addressStore.pendingWrites().isEmpty) == true })
        try #require(await waitUntil { submittedTriggers.withLock { $0.contains(change.before) } })
        try await waitForReconcile(coordinator, after: runsBeforeMount)
        try #require(await coordinator.lastReadState == change.before.readState)
        let runsAtStart = await coordinator.reconcileRunCount
        let stream = ProgrammeGenerationEvents.events()
        let seen = Mutex(Set<UUID>())
        let observation = Task {
            for await event in stream where event.sourceID == nil {
                if let scope = event.scope { seen.withLock { _ = $0.insert(scope) } }
            }
        }
        defer { observation.cancel() }
        let remote = ModelContext(container)
        remote.insert(change.row)
        try remote.save()
        try #require(await waitUntil { submittedTriggers.withLock { $0.contains(change.after) } },
                     "Erwartet: \(change.after); angefordert: \(submittedTriggers.withLock { $0 })")
        try await waitForReconcile(coordinator, after: runsAtStart)
        try #require(await waitUntil { seen.withLock { $0.contains(publishedScope) } })
        let observedOwnScope = seen.withLock { $0.contains(ownScope) }
        await HostedWindowTeardown.close(window, retaining: [container])
        return observedOwnScope
    }

    @Test func appRootMountsTheSameAutoRefreshTriggerAsTheHostedView() throws {
        let apple = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let root = try String(contentsOf: apple.appendingPathComponent("Shared/AppRootView.swift"), encoding: .utf8)
        let wiring = try String(contentsOf: apple.appendingPathComponent("Shared/AppRootView+AutoRefresh.swift"), encoding: .utf8)
        #expect(root.range(of: #"\.autoRefreshTriggerWatch\(\s*on: self,"#, options: .regularExpression) != nil)
        #expect(wiring.contains(".autoRefreshTriggerWatch(AutoRefreshEPGWatchBinding("))
    }
}

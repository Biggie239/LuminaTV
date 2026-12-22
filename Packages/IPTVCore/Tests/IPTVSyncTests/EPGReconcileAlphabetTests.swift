import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-905 PR 5c, Plan §23.5 Alphabet A: A-26 (Abschalttest), A-27 (sechste Quelle), A-28 (C24).
@Suite struct EPGReconcileAlphabetTests {
    // MARK: - A-27

    @Test func theSixthSourceIsNeverLoadedAndNeverDisabled() async throws {
        let world = try CoordinatorWorld()
        for index in 0..<5 { try await world.addExternal(name: "Q\(index)", host: "q\(index).example.test") }
        // Das sechste Gerät hat eine sechste Quelle angelegt (A16): Zeile und Fassung kommen getrennt an.
        let sixth = UUID(), version = UUID()
        world.device.backend.inject(
            account: EPGAddressAccount.version(entryID: sixth, version: version),
            data: Data("https://sechste.example.test/guide.xml".utf8)
        )
        try await world.device.deliver([epgRow(.create, sixth, at: 900, name: "Sechste", version: version, flag: true, index: 99)])
        let rowsBefore = try await world.device.allRows().count
        let entry = try #require(try await world.device.repository.settings().entry(sixth))
        #expect(entry.isEnabled && !entry.isEffective, "eingeschaltet, aber nicht wirksam")
        let coordinator = world.coordinator()

        let reports = await coordinator.runAutomaticPass(activePlaylist: nil, network: .unmetered, now: CoordinatorWorld.now)
        #expect(await reconcile(coordinator))

        #expect(reports.count == 5)
        #expect(!world.recorder.downloads.contains { $0.host == "sechste.example.test" }, "die sechste wird nie geladen")
        #expect(try await world.device.allRows().count == rowsBefore, "und nie abgeschaltet: keine neue Zeile")
        let after = try #require(try await world.device.repository.settings().entry(sixth))
        #expect(after.isEnabled && !after.isEffective)
        #expect(world.device.hasVersion(sixth, version), "auch ihre Fassung bleibt")
    }

    // MARK: - A-28 (C24)

    @Test func c24TheAdoptedSourceLoadsAfterItsPlaylistIsGone() async throws {
        let fx = try await AdoptionFixture.withStore()
        try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("Übernommen"))
        try fx.removePlaylist()
        let coordinator = fx.coordinator()

        let reports = await coordinator.runAutomaticPass(activePlaylist: nil, network: .unmetered, now: EPGExternalFixtures.now)

        #expect(reports.map(\.target) == [.external(entryID: fx.entryID)])
        #expect(reports.first?.result == .updated(count: 2, truncated: false), "E lädt ohne aktive Playlist")
        #expect(try fx.rowCount(sourceID: fx.entryID) == 2)
    }

    // MARK: - A-26 neue Einstiege bei geschlossenem Schalter (der Rest steht in `EPGGateOffAfterExternalDataTests`)

    @Test func theNewEntriesAreInertWhileTheGateIsClosed() async throws {
        let fx = try AdoptionFixture()
        let external = try await fx.device.repository.create(name: "Extern", address: "https://epg.example.test/x.xml")
        try await fx.device.addDeletedSources(count: 2)
        fx.cache.setSourcesGateForTesting(false)
        let steps = ReconcileStepRecorder(backend: fx.device.backend)
        let coordinator = fx.coordinator(beforeReconcileStep: steps.hook)
        let accountCalls = fx.device.backend.accountsCalls

        #expect(await coordinator.runAutomaticPass(activePlaylist: fx.playlist.id, network: .unmetered, now: .now).isEmpty)
        #expect(try await coordinator.syncAllNow(activePlaylist: fx.playlist.id).isEmpty)
        #expect(await coordinator.syncNow(.external(entryID: external)) == .unavailable)
        await coordinator.requestReconcile(playlists: [fx.playlist])

        #expect(await coordinator.isReconcileIdle)
        #expect(steps.steps.isEmpty)
        #expect(await coordinator.reconcileRunCount == 0, "der Abgleich ist untätig")
        #expect(fx.device.backend.accountsCalls == accountCalls, "kein Aufzählen, kein Purge")
        #expect(fx.device.versionAccounts.count == 3, "die Fassungen der gelöschten Quellen bleiben liegen")
        #expect(try fx.rowCount(sourceID: external) == 0, "und es lief kein Abruf")
    }
}

import Foundation
import SwiftData
import Testing
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// B-905 PR 4, Plan §9.3: die Fehlerklasse C für Überlauf, iCloud, Geräte und Gleichzeitigkeit — C18 bis
/// C21, C24 und C25. Die Übernahme, die Räumregeln und C3 bis C11 stehen in `EPGStoreClearingTests`.
@Suite struct EPGAdoptionReadabilityTests {
    // MARK: - C18, C19: Überlauf

    private func fiveSourcesAheadOfTheAdoption(_ fx: AdoptionFixture) async throws {
        // Fünf Quellen, die aus iCloud eintreffen (das Anlegen selbst ist bei fünf gesperrt) und in der
        // Liste vor der Übernahme stehen.
        let rows = (0..<5).map { index in
            epgRow(.create, UUID(), at: Double(index), name: "Fremd \(index)", flag: true, index: -10 + index)
        }
        try await fx.device.deliver(rows)
    }

    @Test func c18AnOverflowNeverMakesANeverLoadedSourceTakeOverTheStore() async throws {
        let fx = try await AdoptionFixture.withStore()
        try await fiveSourcesAheadOfTheAdoption(fx)

        try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("Übernommen"))

        let entry = try #require(try await fx.settings().entry(fx.entryID))
        #expect(entry.isEnabled)
        #expect(entry.isEffective == false, "die sechste Quelle ist unwirksam")
        let facts = try fx.facts()
        #expect(EPGStorePolicy.reads(facts), "Bestandsschutz")
        #expect(EPGStorePolicy.importWrite(facts) == .nothing)
        #expect(try await fx.cache.clearOwnStoreIfDue(playlist: fx.playlist.id) == .notDue)
        #expect(try await fx.readNow("das.de") == "Programm")
    }

    @Test func c19AnOverflowAfterTheReplacementWasLoadedIsTheNamedConsequenceNotAnAutomaticSwitch() async throws {
        let fx = try await AdoptionFixture.withStore()
        try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("Übernommen"))
        #expect(try await fx.refreshSource() == .updated(count: 2, truncated: false))
        #expect(try await fx.cache.clearOwnStoreIfDue(playlist: fx.playlist.id) == .cleared(.r2))
        let rowsBefore = try await fx.rows().count

        try await fiveSourcesAheadOfTheAdoption(fx)

        let entry = try #require(try await fx.settings().entry(fx.entryID))
        #expect(entry.isEffective == false)
        let facts = try fx.facts()
        #expect(facts.adoption == .enabled(effective: false, hasOwnMarker: true))
        #expect(EPGStorePolicy.reads(facts), "Bestandsschutz: Der eigene Bestand wird wieder gelesen …")
        #expect(try await fx.readNow("das.de") == nil, "… ist aber geräumt: kein Programm, die Folge von E4")
        #expect(try await fx.rows().count == rowsBefore + 5, "kein automatisches Umschalten (E17)")
        #expect(try await fx.cache.clearOwnStoreIfDue(playlist: fx.playlist.id) == .notDue)
    }

    // MARK: - C20, C21: iCloud und Geräte

    @Test(arguments: [EPGAdoptionAction.rename("X"), .delete, .setProviderEnabled(false), .setEnabled(false)])
    func c20TheSameChangesFromICloudDecideLikeLocalOnes(_ action: EPGAdoptionAction) async throws {
        let id = UUID()
        let local = try await AdoptionFixture.withStore(origin: .custom, playlistID: id)
        let remote = try await AdoptionFixture.withStore(origin: .custom, playlistID: id)

        try await local.adoption.adopt(playlist: local.playlist, action: action)
        try await remote.device.receiveRows(from: local.device)

        let (localFacts, remoteFacts) = try (local.facts(), remote.facts())
        #expect(localFacts == remoteFacts)
        #expect(EPGStorePolicy.decide(localFacts) == EPGStorePolicy.decide(remoteFacts))
        #expect(try await local.readNow("das.de") == remote.readNow("das.de"))
        let (localClear, remoteClear) = try await (
            local.cache.clearOwnStoreIfDue(playlist: id), remote.cache.clearOwnStoreIfDue(playlist: id)
        )
        #expect(localClear == remoteClear)
    }

    @Test func c21TheReplacementIsVisiblePerDevice() async throws {
        let id = UUID()
        let loaded = try await AdoptionFixture.withStore(playlistID: id)
        let notLoaded = try await AdoptionFixture.withStore(playlistID: id)
        try await loaded.adoption.adopt(playlist: loaded.playlist, action: .rename("Übernommen"))
        try await notLoaded.device.receiveRows(from: loaded.device)
        #expect(try await loaded.refreshSource() == .updated(count: 2, truncated: false))

        #expect(try loaded.facts().adoption.replacementVisible)
        #expect(try notLoaded.facts().adoption.replacementVisible == false)

        #expect(try await loaded.cache.clearOwnStoreIfDue(playlist: id) == .cleared(.r2))
        #expect(try await notLoaded.cache.clearOwnStoreIfDue(playlist: id) == .notDue)
        #expect(try await notLoaded.readNow("das.de") == "Programm", "auf B bleibt der Bestand lesbar")
    }

    // MARK: - C24: die Playlist wird gelöscht

    @Test func c24ADeletedPlaylistLeavesTheAdoptedSourceAliveAndLoadable() async throws {
        let fx = try await AdoptionFixture.withStore()
        try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("Übernommen"))

        try fx.removePlaylist()

        #expect(try await fx.settings().entry(fx.entryID)?.isDeleted == false, "nur eine ausdrückliche Handlung löscht")
        #expect(try epgStoreOwnerExists(fx.entryID, in: ModelContext(fx.container)))
        #expect(try await fx.cache.clearOwnStoreIfDue(playlist: fx.playlist.id) == .notDue)
        #expect(try await fx.refreshSource() == .updated(count: 2, truncated: false), "sie lädt beim nächsten Abruf")
        #expect(try await fx.device.repository.address(entryID: fx.entryID) == AdoptionFixture.legacyAddress)
    }

    // MARK: - C25: Räumen und Lesen gleichzeitig

    @Test func c25AReadDuringClearingRepeatsOverTheReadVersion() async throws {
        let fx = try await AdoptionFixture.withStore(origin: .custom)
        try await fx.adoption.adopt(playlist: fx.playlist, action: .delete)
        let store = ProgrammeStore.make(modelContainer: fx.container)
        await store.setReadScopeGateForTesting(true)
        let snapshotBefore = try await store.readSnapshot(playlist: fx.playlist.id)
        let cache = fx.cache
        let playlistID = fx.playlist.id
        await store.setAfterScopedReadForTesting(OneShot.hook {
            // Der Leser hat gelesen; jetzt räumt R1 — der Umschwenk läuft in der Lücke vor der Nachprüfung.
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                _ = try? await cache.clearOwnStoreIfDue(playlist: playlistID)
                done.signal()
            }
            done.wait()
        })
        let lookup = try #require(LiveProgrammeLayout.channelLookup(tvgID: "das.de", name: "", shiftSeconds: 0))

        let read = try await store.nowNext(lookup: lookup, sourceID: playlistID, at: AdoptionFixture.now)

        #expect(read.now == nil, "das Ergebnis gehört zur neuen Fassung, nicht zu einer gemischten")
        #expect(await store.readAttemptCount == 2, "die Lesung wurde wiederholt")
        #expect(try await store.readSnapshot(playlist: playlistID) != snapshotBefore)
    }
}

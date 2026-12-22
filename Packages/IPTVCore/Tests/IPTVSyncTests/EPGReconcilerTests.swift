import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 5c, Plan §23.5 Alphabet A: die Schritte des Abgleichs (Aufräumen, Purge, Nachzug, Räumen) und der
/// Schalter. Jede Warte-Stelle hat eine Frist (`reconcile`, `coordinatorWaitUntil`).
@Suite struct EPGReconcilerTests {
    // MARK: - A-01 Schalter zu

    @Test func closedGateReconcileDoesNothing() async throws {
        let world = try CoordinatorWorld(gateOpen: false)
        try await world.device.addDeletedSources(count: 3)
        let steps = ReconcileStepRecorder(backend: world.device.backend)
        let coordinator = world.coordinator(beforeReconcileStep: steps.hook)

        await coordinator.requestReconcile(playlists: [])

        #expect(await coordinator.isReconcileIdle)
        #expect(await coordinator.reconcileRunCount == 0)
        #expect(steps.steps.isEmpty)
        #expect(world.device.backend.accountsCalls == 0, "kein Aufzählen des Schlüsselbunds")
        #expect(world.device.versionAccounts.count == 3, "nichts gelöscht")
    }

    // MARK: - A-04 Bestand einer gelöschten Quelle

    @Test func reconcileRemovesTheStoreOfADeletedExternalSourceOnly() async throws {
        let world = try CoordinatorWorld()
        let gone = try await world.addExternal(name: "Weg", host: "weg.example.test")
        let kept = try await world.addExternal(name: "Bleibt", host: "bleibt.example.test")
        let coordinator = world.coordinator()
        #expect(await coordinator.syncNow(.external(entryID: gone)) == .updated(count: 2, truncated: false))
        #expect(await coordinator.syncNow(.external(entryID: kept)) == .updated(count: 2, truncated: false))
        #expect(try world.device.programmeRows(gone) == 2)
        try await world.device.repository.delete(entryID: gone)

        #expect(await reconcile(coordinator))

        #expect(try world.device.programmeRows(gone) == 0, "der Bestand der gelöschten Quelle fällt")
        #expect(try world.device.programmeRows(kept) == 2, "die lebende Quelle behält ihren Bestand")
    }

    // MARK: - A-05 bis A-11 Purge

    @Test func oneEnumerationPerRunRegardlessOf500DeletedSources() async throws {
        let world = try CoordinatorWorld()
        let live = try await world.addExternal(name: "Lebt")
        let deleted = try await world.device.addDeletedSources(count: 500)
        let backend = world.device.backend
        let steps = ReconcileStepRecorder(backend: backend)
        let coordinator = world.coordinator(beforeReconcileStep: steps.hook)

        #expect(await reconcile(coordinator))

        let enumerations = try #require(steps.enumerationsBefore(.catchUp)) - #require(steps.enumerationsBefore(.purge))
        #expect(enumerations == 1, "genau eine Aufzählung für 500 Löschungen")
        let purged = try #require(steps.removalsBefore(.catchUp)) - #require(steps.removalsBefore(.purge))
        #expect(purged == 500, "500 Löschaufrufe im Purge, keiner mehr")
        #expect(deleted.allSatisfy { !world.device.hasVersion($0.entry, $0.versions[0]) })
        #expect(try world.device.versions(of: live).count == 1, "die lebende Quelle verliert nichts")

        // Der zweite Lauf ohne Löschaufruf: Es gibt nichts mehr zu löschen; die Aufzählung bleibt eine.
        #expect(await reconcile(coordinator))
        let again = try #require(steps.removalsBefore(.catchUp)) - #require(steps.removalsBefore(.purge))
        #expect(again == 0, "zweiter Lauf ohne Löschaufruf")
        let second = try #require(steps.enumerationsBefore(.catchUp)) - #require(steps.enumerationsBefore(.purge))
        #expect(second == 1)
    }

    @Test func anEmptyDeletionSetEnumeratesNothing() async throws {
        let world = try CoordinatorWorld()
        try await world.addExternal()
        let steps = ReconcileStepRecorder(backend: world.device.backend)
        let coordinator = world.coordinator(beforeReconcileStep: steps.hook)

        #expect(await reconcile(coordinator))

        let enumerations = try #require(steps.enumerationsBefore(.catchUp)) - #require(steps.enumerationsBefore(.purge))
        #expect(enumerations == 0, "leere Löschmenge: nullmal aufzählen")
    }

    @Test func versionsOfUnknownEntriesSurviveTheReconcile() async throws {
        // A22: Eine Fassung trifft vor ihrer Zeile ein — die Quelle ist (noch) unbekannt.
        let world = try CoordinatorWorld()
        let unknown = UUID()
        let version = world.device.injectVersion(entry: unknown)
        try await world.device.addDeletedSources(count: 2)

        #expect(await reconcile(world.coordinator()))

        #expect(world.device.hasVersion(unknown, version))
    }

    @Test func aLiveSourceNeverLosesVersionsInTheReconcile() async throws {
        // A24: Die Löschung betrifft nur als gelöscht bekannte Quellen; eine lebende mit mehreren Fassungen bleibt.
        let world = try CoordinatorWorld()
        let live = try await world.addExternal()
        let extra = world.device.injectVersion(entry: live)
        try await world.device.repository.setEnabled(entryID: live, enabled: false)
        let before = try world.device.versions(of: live)
        try await world.device.addDeletedSources(count: 3)

        #expect(await reconcile(world.coordinator()))

        #expect(try world.device.versions(of: live) == before)
        #expect(world.device.hasVersion(live, extra))
    }

    @Test func thePurgeLeavesEveryOtherAccountSchemaAlone() async throws {
        // Kopf-Adressen, Vermerke und fremde Zugänge sind keine Fassungen einer gelöschten Quelle.
        let world = try CoordinatorWorld()
        let deleted = try await world.device.addDeletedSources(count: 1)
        let backend = world.device.backend
        let header = EPGHeaderAddressAccount.account(sourceID: deleted[0].entry)
        let credential = UUID().uuidString
        backend.inject(account: header, data: Data("kopf".utf8))
        backend.inject(account: credential, data: Data("zugang".utf8))
        try backend.write(
            account: EPGAddressAccount.pending(entryID: deleted[0].entry, version: UUID()), data: Data("1".utf8), local: true
        )

        #expect(await reconcile(world.coordinator()))

        #expect(!world.device.hasVersion(deleted[0].entry, deleted[0].versions[0]))
        let remaining = Set(try backend.accounts())
        #expect(remaining.contains(header), "epg-header.* bleibt")
        #expect(remaining.contains(credential), "ein fremdes Konto bleibt")
        #expect(remaining.contains { $0.hasPrefix(EPGAddressAccount.pendingPrefix) }, "der Vermerk bleibt")
    }

    @Test func a23ALateVersionOfADeletedSourceFallsOnTheNextRun() async throws {
        // A-07: Gerät B schreibt eine Fassung, nachdem A die Quelle gelöscht hat und der Abgleich schon lief.
        let world = try CoordinatorWorld()
        let deleted = try await world.device.addDeletedSources(count: 1)
        let coordinator = world.coordinator()
        #expect(await reconcile(coordinator))
        #expect(world.device.versionAccounts.isEmpty)

        let late = world.device.injectVersion(entry: deleted[0].entry)
        #expect(world.device.hasVersion(deleted[0].entry, late))
        #expect(await reconcile(coordinator))

        #expect(!world.device.hasVersion(deleted[0].entry, late), "die späte Fassung fällt im nächsten Durchlauf")
    }

    @Test func aFailingEnumerationSkipsOnlyThePurge() async throws {
        let world = try CoordinatorWorld()
        let deleted = try await world.device.addDeletedSources(count: 2)
        world.device.backend.setFailAccounts(true)
        let steps = ReconcileStepRecorder()
        let coordinator = world.coordinator(beforeReconcileStep: steps.hook)

        #expect(await reconcile(coordinator))

        #expect(steps.steps == EPGReconcileStep.allCases, "alle Schritte liefen, auch nach dem gescheiterten")
        world.device.backend.setFailAccounts(false)
        #expect(deleted.allSatisfy { world.device.hasVersion($0.entry, $0.versions[0]) }, "nichts gelöscht")
        #expect(await reconcile(coordinator))
        #expect(world.device.versionAccounts.isEmpty, "der nächste Lauf holt es nach")
    }

    @Test func aFailingRemovalIsRetriedOnTheNextRun() async throws {
        let world = try CoordinatorWorld()
        try await world.device.addDeletedSources(count: 5)
        world.device.backend.setFailRemovals(true)
        let coordinator = world.coordinator()

        #expect(await reconcile(coordinator))
        #expect(world.device.versionAccounts.count == 5, "das Löschen scheiterte, nichts ging verloren")

        world.device.backend.setFailRemovals(false)
        #expect(await reconcile(coordinator))
        #expect(world.device.versionAccounts.isEmpty, "der Rest fällt beim nächsten Lauf")
    }

    @Test func aVersionWrittenAfterThePurgeFallsOnTheNextRun() async throws {
        // A-11: Die Fassung entsteht mitten im Durchlauf, nachdem der Purge lief.
        let world = try CoordinatorWorld()
        let deleted = try await world.device.addDeletedSources(count: 1)
        let device = world.device
        let late = LateVersion()
        let steps = ReconcileStepRecorder()
        steps.onStep = { step in
            if step == .catchUp, late.version == nil { late.version = device.injectVersion(entry: deleted[0].entry) }
        }
        let coordinator = world.coordinator(beforeReconcileStep: steps.hook)

        #expect(await reconcile(coordinator))
        let version = try #require(late.version)
        #expect(device.hasVersion(deleted[0].entry, version), "nach dem Purge geschrieben: noch da")

        #expect(await reconcile(coordinator))
        #expect(!device.hasVersion(deleted[0].entry, version))
    }

    private final class LateVersion: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: UUID?
        var version: UUID? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    // MARK: - A3 gemischte Fixture, Zählung am Schlüsselbund-Backend

    @Test func theMixedFixtureCountsEveryEnumerationAtTheBackend() async throws {
        // 500 Löschungen, lebender Kandidat, Stellvertreter (Playlist mit übernommener Quelle), leere Löschmenge.
        let id = UUID()
        let phone = try AdoptionFixture(playlistID: id)
        try await phone.adoption.adopt(playlist: phone.playlist, action: .rename("Übernommen"))
        let fx = try AdoptionFixture(playlistID: id, isAppleTV: true)
        try await fx.seedOwnStore([("das.de", "Programm")])
        try await fx.device.receiveRows(from: phone.device)
        let backend = fx.device.backend
        let steps = ReconcileStepRecorder(backend: backend)
        let coordinator = fx.coordinator(
            catchUp: { [adoption = fx.adoption] in try await adoption.catchUpLocalAddresses(playlists: $0) },
            beforeReconcileStep: steps.hook
        )

        // Leere Löschmenge: Der Purge zählt nullmal auf.
        #expect(await reconcile(coordinator, playlists: [fx.playlist]))
        let empty = try #require(steps.enumerationsBefore(.catchUp)) - #require(steps.enumerationsBefore(.purge))
        #expect(empty == 0)

        try await fx.device.addDeletedSources(count: 500)
        #expect(await reconcile(coordinator, playlists: [fx.playlist]))
        let purge = try #require(steps.enumerationsBefore(.catchUp)) - #require(steps.enumerationsBefore(.purge))
        #expect(purge == 1, "höchstens eine Aufzählung für den Purge")
        let catchUpAndClear = try #require(steps.enumerationsBefore(.cancelUnwanted)) - #require(steps.enumerationsBefore(.catchUp))
        // Die übrigen Wege (Nachzug, Stellvertreterprüfung) behalten ihre frische Schreibprüfung und werden gezählt
        // berichtet (PR-Body); hier die Obergrenze für diese Fixture: ein Kandidat, eine Playlist.
        #expect(catchUpAndClear <= 4, "Nachzug und Stellvertreter: gezählt, gedeckelt")
        print("A3-Zählung: Purge=\(purge), Nachzug+Räumen=\(catchUpAndClear)")
    }

    // MARK: - A-12, A-13 Nachzug

    @Test func reconcileRunsTheCatchUpOnAppleTVOnly() async throws {
        let id = UUID()
        let phone = try AdoptionFixture(playlistID: id)
        try await phone.adoption.adopt(playlist: phone.playlist, action: .rename("Vom iPhone"))
        for isAppleTV in [true, false] {
            let fx = try AdoptionFixture(playlistID: id, isAppleTV: isAppleTV)
            try await fx.device.receiveRows(from: phone.device)
            let coordinator = fx.coordinator(catchUp: { [adoption = fx.adoption] in
                try await adoption.catchUpLocalAddresses(playlists: $0)
            })

            #expect(await reconcile(coordinator, playlists: [fx.playlist]))

            let written = try fx.device.backend.accounts().contains { $0.hasPrefix(EPGAddressAccount.versionPrefix) }
            #expect(written == isAppleTV, "Nachzug nur auf dem Apple TV (isAppleTV=\(isAppleTV))")
        }
    }

    @Test func aCatchUpFailureDoesNotStopTheRun() async throws {
        struct Failure: Error {}
        let fx = try await AdoptionFixture.withStore()
        try await fx.switchProviderOff()
        let calls = ReconcileCallCounter()
        let coordinator = fx.coordinator(catchUp: { _ in
            calls.bump()
            throw Failure()
        })

        #expect(await reconcile(coordinator, playlists: [fx.playlist]))

        #expect(calls.count == 1)
        #expect(try fx.rowCount(sourceID: fx.playlist.id) == 0, "das Räumen nach dem gescheiterten Nachzug lief")
    }

    // MARK: - A-14, A-15 Räumen

    @Test func reconcileClearsEveryDuePlaylistOnce() async throws {
        let first = try await AdoptionFixture.withStore()
        let second = try AdoptionFixture(device: first.device)
        try await second.seedOwnStore([("das.de", "Zweites")])
        try await first.switchProviderOff()
        try await second.switchProviderOff()
        let coordinator = first.coordinator()

        #expect(await reconcile(coordinator, playlists: [first.playlist, second.playlist]))

        #expect(try first.rowCount(sourceID: first.playlist.id) == 0)
        #expect(try second.rowCount(sourceID: second.playlist.id) == 0)
        #expect(try first.rowCount(sourceID: nil) == 1, "der Altpool bleibt (C14)")
    }

    @Test func aSecondReconcileWritesNoNewEmptyGeneration() async throws {
        let fx = try await AdoptionFixture.withStore()
        try await fx.switchProviderOff()
        let coordinator = fx.coordinator()
        #expect(await reconcile(coordinator, playlists: [fx.playlist]))
        let marker = try fx.meta(fx.playlist.id)?.activeProgrammeGeneration
        let attempt = try fx.meta(fx.playlist.id)?.lastProgrammeAttemptID

        #expect(await reconcile(coordinator, playlists: [fx.playlist]))
        #expect(await reconcile(coordinator, playlists: [fx.playlist]))

        #expect(try fx.meta(fx.playlist.id)?.activeProgrammeGeneration == marker, "kein neuer Umschwenk")
        #expect(try fx.meta(fx.playlist.id)?.lastProgrammeAttemptID == attempt, "keine neue Anmeldung")
    }

    @Test func aSuccessfulReplacementSwapTriggersTheClearing() async throws {
        // Lücke 3: „Ersatz sichtbar“ ändert keine Änderungszeile — der Koordinator fordert den Abgleich selbst an.
        let fx = try await AdoptionFixture.withStore()
        try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("Übernommen"))
        let coordinator = fx.coordinator()
        #expect(try fx.rowCount(sourceID: fx.playlist.id) == 1)

        #expect(await coordinator.syncNow(.external(entryID: fx.entryID)) == .updated(count: 2, truncated: false))

        let cleared = await coordinatorWaitUntil { (try? fx.rowCount(sourceID: fx.playlist.id)) == 0 }
        #expect(cleared, "R2 räumt, sobald der Ersatz sichtbar ist — ohne weiteren Auslöser")
        #expect(try fx.rowCount(sourceID: nil) == 1, "C14: Der Altpool bleibt")
        #expect(await reconcileSettles(coordinator))
    }
}

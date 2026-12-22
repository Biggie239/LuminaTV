import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 7a, §25.15 AT-4 (P-05): Der **echte** Nachzug im Abgleich meldet vor dem Schreiben; ein Wunsch bekommt je
/// nach Reihenfolge das Ergebnis seines Laufs oder einen Folgeauftrag — genau eine Antwort, höchstens ein Download zugleich.
@Suite(.timeLimit(.minutes(3))) struct EPGCoordinatorCatchUpWishTests {
    /// Ein iPhone übernimmt, ein Apple TV sieht nur die Zeilen: Der Nachzug ist fällig.
    private func phoneAndTV() async throws -> AdoptionFixture {
        let id = UUID()
        let phone = try AdoptionFixture(playlistID: id)
        let tv = try AdoptionFixture(playlistID: id, isAppleTV: true)
        try await phone.adoption.adopt(playlist: phone.playlist, action: .rename("Vom iPhone"))
        try await tv.device.receiveRows(from: phone.device)
        return tv
    }

    /// Ein Nachzug ohne Wunsch startet keinen Abruf; der Wunsch danach ist der eine Abruf (Nachzug zuerst).
    @Test func aCatchUpWithoutAWishStartsNoFetchAndALaterWishFetchesOnce() async throws {
        let tv = try await phoneAndTV()
        let recorder = CoordinatorRecorder()
        let download: @Sendable (URL, Int, Bool) async throws -> URL = { url, _, expensive in
            recorder.noteDownload(url, allowsExpensive: expensive)
            return try EPGExternalFixtures.downloaded(EPGExternalFixtures.xmltv(count: 2, titlePrefix: "Extern"))
        }
        let coordinator = tv.coordinator(
            catchUp: { [adoption = tv.adoption] in try await adoption.catchUpLocalAddresses(playlists: $0) }, download: download
        )
        let target = EPGRefreshTarget.external(entryID: tv.entryID)

        #expect(await reconcile(coordinator, playlists: [tv.playlist]))

        #expect(recorder.downloadCount == 0, "der Nachzug schreibt, er ruft nicht ab")
        #expect(await coordinator.queueSnapshot().running == nil)
        guard case .updated? = await coordinator.syncNow(target) else {
            Issue.record("der Handwunsch nach dem Nachzug lief nicht")
            return
        }
        #expect(recorder.downloadCount == 1)
    }

    /// Wunsch vorläufig beigetreten, der echte Nachzug steht vor dem Lauf am Tor: Der Lauf meldet sich nach dem Schreiben mit der neuen
    /// Adresse an, der Wunsch tritt bei — genau ein Download (P-04, P-05; zuvor zwei, weil die Meldung den noch nicht angemeldeten
    /// Lauf markierte und der Wunsch denselben neuen Stand noch einmal lud).
    @Test func aPendingWishJoinsARunAdmittedAfterARealCatchUp() async throws {
        let tv = try await phoneAndTV()
        let recorder = CoordinatorRecorder()
        let download: @Sendable (URL, Int, Bool) async throws -> URL = { url, _, expensive in
            recorder.noteDownload(url, allowsExpensive: expensive)
            recorder.enter()
            defer { recorder.leave() }
            return try EPGExternalFixtures.downloaded(EPGExternalFixtures.xmltv(count: 2, titlePrefix: "Extern"))
        }
        let coordinator = tv.coordinator(
            catchUp: { [adoption = tv.adoption] in try await adoption.catchUpLocalAddresses(playlists: $0) }, download: download
        )
        let (target, id) = (EPGRefreshTarget.external(entryID: tv.entryID), tv.entryID)

        // Der Nachzug steht als Erster am Tor der Quelle, der Lauf als Zweiter, der Wunsch ist vorläufig beigetreten.
        let (job, wish) = try await SourceWriteGate.withExclusiveAccess(sourceID: id, on: .shared) {
            await coordinator.requestReconcile(playlists: [tv.playlist])
            #expect(await waitForGateWaiters(id, 1), "der Nachzug wartet am Tor")
            let job = Task { await coordinator.syncNow(target) }
            #expect(await coordinatorAwaitRunning(coordinator, target))
            let wish = Task { await coordinator.syncNow(target) }
            #expect(await coordinatorAwaitWishes(coordinator, target, 2), "vorläufig beigetreten")
            return (job, wish)
        }

        #expect(await reconcileSettles(coordinator))
        guard case .updated? = await job.value, case .updated? = await wish.value else {
            Issue.record("beide Wünsche hätten das Ergebnis des einen Laufs bekommen müssen")
            return
        }
        #expect(await coordinator.followUpCount(for: target) == 0)
        #expect(recorder.downloadCount == 1, "genau ein Download der Adresse, die der Nachzug geschrieben hat")
        #expect(recorder.maxInFlight <= 1, "höchstens ein Download zugleich")
        #expect(try await tv.device.repository.address(entryID: id) != nil, "der Nachzug schrieb die Adresse")
    }

    /// Wunsch endgültig beigetreten: Der Lauf mit seinem Wunsch bleibt **außerhalb des Quellentors** (am Download-Riegel), bis der
    /// echte Nachzug gemeldet und die Kennung geändert hat. Beide Wünsche behalten das Ergebnis ihres Laufs, ein späterer Wunsch
    /// bekommt einen Folgeabruf.
    @Test func aJoinedWishKeepsTheResultOfItsRunWhileARealCatchUpChangesTheOrder() async throws {
        let tv = try await phoneAndTV()
        let recorder = CoordinatorRecorder()
        let hold = CoordinatorLatch()
        let download: @Sendable (URL, Int, Bool) async throws -> URL = { url, _, expensive in
            recorder.noteDownload(url, allowsExpensive: expensive)
            if recorder.downloadCount == 1 { await hold.waitIgnoringCancellation() }
            return try EPGExternalFixtures.downloaded(EPGExternalFixtures.xmltv(count: 2, titlePrefix: "Extern"))
        }
        // Die Adresse liefert der Lauf selbst (die lokale Fassung fehlt noch): So ist er angemeldet und lädt, während der Nachzug fällig ist.
        let coordinator = tv.coordinator(
            catchUp: { [adoption = tv.adoption] in try await adoption.catchUpLocalAddresses(playlists: $0) },
            download: download, loadAddress: { _ in "https://epg.example.test/lauf.xml" }
        )
        let (target, id) = (EPGRefreshTarget.external(entryID: tv.entryID), tv.entryID)
        let job = Task { await coordinator.syncNow(target) }
        #expect(await coordinatorWaitUntil { await coordinator.runningAdmittedOrder() != nil && recorder.downloadCount == 1 })
        let attemptAtAdmission = try #require(await coordinator.runningAdmittedOrder()?.attemptID)
        let joined = Task { await coordinator.syncNow(target) }
        #expect(await coordinatorAwaitWishes(coordinator, target, 2), "endgültig beigetreten")

        await coordinator.requestReconcile(playlists: [tv.playlist])

        #expect(await coordinatorWaitUntil { coordinator.localNoteCount(for: target) == 1 }, "der Nachzug meldete dem laufenden Lauf")
        #expect(await reconcileSettles(coordinator))
        #expect(try SourceMetaSelection.selectMetaRow(for: .programme, sourceID: id, in: ModelContext(tv.container))?
            .lastProgrammeAttemptID != attemptAtAdmission, "die Kennung des Laufs ist entwertet")
        #expect(await coordinator.queueSnapshot().running == target, "der Lauf ist während Meldung und Entwertung aktiv geblieben")
        let late = Task { await coordinator.syncNow(target) }
        #expect(await coordinatorWaitUntil { await coordinator.followUpCount(for: target) == 1 }, "der spätere Wunsch folgt")

        hold.openUp()

        let (jobResult, joinedResult) = (await job.value, await joined.value)
        #expect(jobResult == .superseded && joinedResult == .superseded,
                "ehrlich: Beide kamen vor der Änderung und behalten das Ergebnis ihres Laufs")
        guard case .updated? = await late.value else {
            Issue.record("der Folgewunsch hätte einen frischen Lauf bekommen müssen")
            return
        }
        #expect(recorder.downloadCount == 2, "der Lauf und genau ein Folgeabruf")
    }
}

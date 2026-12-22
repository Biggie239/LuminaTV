import Foundation
import IPTVModels
import IPTVSync
import SwiftData
import Testing
@testable import IPTVMetadata

/// Übergänge zwischen Titelabrufen, Trennen, Verbinden und Reset, während
/// Antworten, Verweildauer oder Platzwarten unterwegs sind. Alle Überschneidungen laufen über Übergabepunkte
/// (Latches) und eigene Uhren — keine echte Wartezeit. Der Dienst ist **ein** Actor: Was dazwischen kommen kann,
/// kommt nur an den drei `await`-Stellen (Netz, Verweildauer, Platz).
@Suite struct MDBListServiceOverlapTests {
    private let fromServer = ExternalRatings(
        imdb: .init(value: 8.7, votes: 2_295_595), rottenTomatoes: 83, metacritic: 73, letterboxd: 4.2
    )
    private static let oldJSON = MDBListFixtures.title(
        ratings: #"[{"source":"metacritic","value":11,"score":11,"votes":1,"url":null}]"#
    )

    private func refresh(_ bed: MDBListServiceBed, id: Int = 603) async throws -> ExternalRatings? {
        try await bed.service.refreshed(tmdbID: id, mediaType: .movie, releaseYear: 1999, quality: .trusted)
    }

    /// Bett, dessen **erster** Titelabruf einen erkennbar alten Wert liefert.
    private func bedWithOldFirstAnswer() throws -> MDBListServiceBed {
        let titles = MDBListCallCounter()
        return try MDBListServiceBed.keyed(reply: { url in
            if url.path == "/user" { return MDBListScriptedTransport.account() }
            return titles.next() == 1
                ? MDBListScriptedTransport.title(json: MDBListServiceOverlapTests.oldJSON)
                : MDBListScriptedTransport.title()
        })
    }

    // MARK: - Ein alter Schreibvorgang überlebt das Trennen nicht

    @Test func anOldAnswerSurvivesNeitherDisconnectingNorReconnectingTheSameKey() async throws {
        let bed = try bedWithOldFirstAnswer()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)

        let old = Task { try await refresh(bed) }
        await latch.waitForArrivals(1)
        // Der alte Abruf steht am Netz. Trennen und mit demselben Schlüssel neu verbinden.
        bed.transport.setLatch(nil)
        #expect(await bed.service.disconnect() == .disconnected)
        #expect(await bed.service.connect(mdblistTestKey) == .connected(username: "erfundener_nutzer"))
        await latch.open()

        #expect(try await old.value == nil)
        // Der alte Wert wurde nie geschrieben — und ist auch über `stored` nicht zu sehen.
        #expect(try bed.cachedRow() == nil)
        #expect(await bed.service.stored(tmdbID: 603, mediaType: .movie, quality: .trusted) == nil)

        // Ein Aufrufer der neuen Verbindung tritt dem alten Abruf nicht bei und bekommt den neuen Wert.
        #expect(try await refresh(bed) == fromServer)
        #expect(await bed.service.sharedJoins == 0)
        #expect(try bed.cachedRow()?.ratings == fromServer)
    }

    @Test func anOldAnswerDoesNotMarkTheReconnectedAccountAsRejected() async throws {
        let calls = MDBListCallCounter()
        let bed = try MDBListServiceBed.keyed(reply: { _ in
            // Die ersten zwei Abrufe (Titel und Konto, beide alt) liefern `401`, alle späteren sind in Ordnung.
            calls.next() <= 2 ? MDBListScriptedTransport.status(401) : MDBListScriptedTransport.account()
        })
        let gate = bed.service
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)

        let title = Task { await gate.gateTitle() }
        let account = Task { await gate.gateAccount(key: bed.key) }
        await latch.waitForArrivals(2)
        // Beide Plätze sind belegt: Ein Verbinden mit Probe käme nicht durch. Trennen und der Schlüssel kehrt über
        // iCloud zurück (Abgleich) — eine neue Verbindung mit demselben Abdruck.
        bed.transport.setLatch(nil)
        #expect(await gate.disconnect() == .disconnected)
        bed.keychain.put(mdblistTestKey)
        await gate.reconcile()
        await latch.open()

        let titleResult = await title.value.map { _ in () }
        let accountResult = await account.value.map { _ in () }
        for result in [titleResult, accountResult] {
            guard case .failure(let error) = result else {
                Issue.record("Der alte Abruf hätte mit 401 scheitern müssen.")
                continue
            }
            #expect(error as? MDBListError == .unauthorized)
        }
        // Die neue Verbindung ist nicht abgelehnt, und der alte Abruf hat nichts in ihren Zustand geschrieben.
        #expect(bed.accountState == nil)
        #expect(await gate.status() != .rejected)
        // Ein neuer Abruf der neuen Verbindung wird nicht vom alten Ablehnungsmerker verweigert.
        bed.transport.setReply { _ in MDBListScriptedTransport.title() }
        #expect(await bed.denial(gate) == nil)
    }

    @Test func aWaiterForASlotSendsNothingOnceTheConnectionChanged() async throws {
        let bed = try MDBListServiceBed.keyed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)

        let busy = (1...2).map { id in Task { try await refresh(bed, id: id) } }
        await latch.waitForArrivals(2)
        let waiting = Task { try await refresh(bed, id: 3) }
        #expect(await mdblistEventually { await bed.service.waitingCount == 1 })

        // Trennen (ohne Platz) und der Schlüssel kehrt über iCloud zurück: eine neue Verbindung.
        bed.transport.setLatch(nil)
        #expect(await bed.service.disconnect() == .disconnected)
        bed.keychain.put(mdblistTestKey)
        await bed.service.reconcile()
        await latch.open()

        for task in busy { #expect(try await task.value == nil) }
        #expect(try await waiting.value == nil)
        #expect(bed.transport.titleCalls == 2)
        #expect(await bed.service.runningCount == 0)
        #expect(try bed.rowCount() == 0)
    }

    @Test func anAnswerAfterTheDwellTimeOfAnOlderConnectionCallsNothing() async throws {
        let bed = try MDBListServiceBed.keyed()
        let latch = MDBListTestLatch()
        bed.clock.onSleep { _ in try await latch.wait() }

        let task = Task { try await refresh(bed) }
        await latch.waitForArrivals(1)
        #expect(await bed.service.disconnect() == .disconnected)
        #expect(await bed.service.connect(mdblistTestKey) == .connected(username: "erfundener_nutzer"))
        await latch.open()

        #expect(try await task.value == nil)
        #expect(bed.transport.titleCalls == 0)
        #expect(bed.dayCounter == nil)
    }

    @Test func aStaleScopeMakesTheServiceDenyAndRecordNothing() async throws {
        let bed = try MDBListServiceBed.keyed()
        let stale = try #require(await bed.service.currentScope())
        #expect(await bed.service.connect(mdblistTestKey) == .connected(username: "erfundener_nutzer"))
        let before = bed.accountState

        guard case .failure(let error) = await bed.service.gateTitle(scope: stale) else {
            Issue.record("Der Abruf mit überholtem Nachweis wurde nicht verweigert.")
            return
        }
        #expect(error as? MDBListDenial == .staleKey)
        #expect(bed.transport.titleCalls == 0)
        #expect(bed.accountState == before)
        #expect(bed.dayCounter == nil)
    }

    // MARK: - Cache-Lesewege nach dem Trennen

    @Test func theFallbackAfterAFailedCallShowsNothingOnceTheConnectionChanged() async throws {
        let bed = try MDBListServiceBed.keyed(reply: { url in
            url.path == "/user" ? MDBListScriptedTransport.account() : MDBListScriptedTransport.status(500)
        })
        try bed.seed(ExternalRatings(metacritic: 10), age: 30 * 86_400)
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)

        let old = Task { try await refresh(bed) }
        await latch.waitForArrivals(1)
        bed.transport.setLatch(nil)
        // Das Löschen scheitert zweimal (Trennen, Verbinden): Die Zeile bleibt, der Merker bleibt.
        bed.removal.failNext(2)
        #expect(await bed.service.disconnect() == .disconnected)
        #expect(await bed.service.connect(mdblistTestKey) == .connected(username: "erfundener_nutzer"))
        #expect(try bed.hasRatings)
        await latch.open()

        // Der gespeicherte Stand wird nicht als Rückfall geliefert: nicht für den alten Aufrufer …
        #expect(try await old.value == nil)
        // … und nicht für `stored`, solange das Aufräumen aussteht.
        #expect(await bed.service.stored(tmdbID: 603, mediaType: .movie, quality: .trusted) == nil)
        #expect(bed.isCleanupPending)
    }

    @Test func freshRowsStayHiddenWhileTheCleanupIsPendingAndFailing() async throws {
        let bed = try MDBListServiceBed.keyed()
        try bed.seed(age: 3_600)
        bed.removal.failNext(2)
        #expect(await bed.service.disconnect() == .disconnected)
        bed.keychain.put(mdblistTestKey)

        // Erster Versuch: Das Aufräumen scheitert erneut — auch die frische Zeile bleibt unsichtbar, kein Netz.
        #expect(try await refresh(bed) == nil)
        #expect(bed.transport.titleCalls == 0)
        #expect(try bed.hasRatings)
        // Zweiter Versuch: bestätigt gelöscht, dann ein normaler Abruf.
        #expect(try await refresh(bed) == fromServer)
        #expect(!bed.isCleanupPending)
    }

    @Test func anUnreadableKeychainStillShowsStoredRowsButAConfirmedAbsenceDoesNot() async throws {
        let bed = try MDBListServiceBed.keyed()
        try bed.seed()

        // Erlaubter Offline-Fall: Der Schlüsselbund ist gerade nicht lesbar — keine Aussage, also zeigen.
        bed.keychain.failReads = true
        #expect(await bed.service.stored(tmdbID: 603, mediaType: .movie, quality: .trusted) == ExternalRatings(metacritic: 70))
        #expect(try await refresh(bed) == ExternalRatings(metacritic: 70))
        #expect(bed.transport.titleCalls == 0)

        // Bestätigt leer: nichts zeigen, auch nicht aus der Tabelle.
        bed.keychain.failReads = false
        bed.keychain.put(nil)
        #expect(await bed.service.stored(tmdbID: 603, mediaType: .movie, quality: .trusted) == nil)
        #expect(try await refresh(bed) == nil)
    }

    @Test func storedShowsNothingAfterDisconnectingEvenIfTheRowsSurvived() async throws {
        let bed = try MDBListServiceBed.keyed()
        _ = await bed.service.connect(mdblistTestKey)
        try bed.seed()
        bed.removal.failNext()

        #expect(await bed.service.disconnect() == .disconnected)
        #expect(try bed.hasRatings)
        bed.keychain.put(mdblistTestKey)
        #expect(await bed.service.stored(tmdbID: 603, mediaType: .movie, quality: .trusted) == nil)
    }

    // MARK: - Reset

    @Test func anAnswerFromBeforeAResetDoesNotRefillTheClearedTable() async throws {
        let bed = try MDBListServiceBed.keyed()
        try bed.seed(ExternalRatings(metacritic: 1), id: 7)
        let quiesce = ActivityQuiesce()

        try await ActivityQuiesce.$current.withValue(quiesce) {
            let latch = MDBListTestLatch()
            bed.transport.setLatch(latch)
            let task = Task { try await refresh(bed) }
            await latch.waitForArrivals(1)

            // Der Reset: sperren, Tabelle leeren, Sperre vollständig freigeben.
            quiesce.engage()
            let context = ModelContext(bed.container)
            for row in try context.fetch(FetchDescriptor<CachedMDBListRating>()) { context.delete(row) }
            try context.save()
            quiesce.release()
            await latch.open()

            #expect(try await task.value == nil)
            #expect(try bed.rowCount() == 0)
        }
    }

    @Test func startingDuringAResetSendsNothingAndBooksNothing() async throws {
        let bed = try MDBListServiceBed.keyed()
        let quiesce = ActivityQuiesce()
        quiesce.engage()

        let shown = try await ActivityQuiesce.$current.withValue(quiesce) { try await refresh(bed) }
        #expect(shown == nil)
        await ActivityQuiesce.$current.withValue(quiesce) {
            #expect(await bed.denial(bed.service) == .resetInProgress)
            #expect(await bed.accountDenial(bed.service, key: bed.key) == .resetInProgress)
        }
        #expect(bed.transport.urls.isEmpty)
        #expect(bed.dayCounter == nil)
    }
}

import Foundation
import IPTVModels
import Testing
@testable import IPTVMetadata

/// Ausstehendes Aufräumen nach dem Trennen — der Merker fällt nur nach einem bestätigten
/// Löschen, und es gibt keine parallelen Aufräumer, die neue Zeilen treffen könnten.
@Suite struct MDBListServiceCleanupTests {
    // MARK: - Ausstehendes Aufräumen

    @Test func aFailedCleanupIsRememberedHidesTheRowsAndIsRetriedByReconcile() async throws {
        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        try bed.seed()
        bed.removal.failNext()

        #expect(await bed.service.disconnect() == .disconnected)
        #expect(bed.isCleanupPending)
        #expect(try bed.hasRatings)

        // Der Schlüssel kommt über iCloud zurück: Die alten Zeilen bleiben unsichtbar.
        bed.keychain.put(mdblistTestKey)
        #expect(await bed.service.stored(tmdbID: 603, mediaType: .movie, quality: .trusted) == nil)
        #expect(bed.isCleanupPending)

        await bed.service.reconcile()
        #expect(!bed.isCleanupPending)
        #expect(try !bed.hasRatings)
    }

    @Test func aFailedCleanupIsRetriedByTheNextConnectAndByTheStartOfRefreshed() async throws {
        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        try bed.seed()
        bed.removal.failNext()
        #expect(await bed.service.disconnect() == .disconnected)
        #expect(bed.isCleanupPending)

        #expect(await bed.service.connect(mdblistTestKey) == .connected(username: "erfundener_nutzer"))
        #expect(!bed.isCleanupPending)
        #expect(try !bed.hasRatings)
        #expect(await bed.service.stored(tmdbID: 603, mediaType: .movie, quality: .trusted) == nil)
    }

    @Test func theServiceHidesRowsWhileTheCleanupKeepsFailingAndRetriesOnRefresh() async throws {
        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        try bed.seed()
        bed.removal.failNext(1)
        #expect(await bed.service.disconnect() == .disconnected)
        bed.keychain.put(mdblistTestKey)

        // Der Dienst versucht das Aufräumen selbst und räumt den Merker ab.
        let result = try await bed.service.refreshed(tmdbID: 603, mediaType: .movie, releaseYear: 1999, quality: .trusted)
        #expect(!bed.isCleanupPending)
        #expect(result != nil)
        #expect(bed.transport.titleCalls == 1)
    }

    @Test func aFailedKeyRemovalDoesNotLeaveAPendingFlagBehind() async throws {
        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        bed.keychain.ignoreDeletes = true

        #expect(await bed.service.disconnect() == .failed)
        #expect(!bed.isCleanupPending)
    }

    @Test func theAbsentBranchOfReconcileRemembersTheCleanupInTheSameSection() async throws {
        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        try bed.seed()
        bed.keychain.put(nil)
        bed.removal.failNext()

        await bed.service.reconcile()
        #expect(bed.isCleanupPending)
        await bed.service.reconcile()
        #expect(!bed.isCleanupPending)
        #expect(try !bed.hasRatings)
    }

    @Test func theMarkerFallsOnlyAfterAConfirmedDeletion() async throws {
        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        try bed.seed()
        // Vier Fehlschläge: zwei Trennen, dazu im Abgleich der Wiederholungsversuch und — weil noch Zeilen liegen
        //  — der Abwesenheitszweig.
        bed.removal.failNext(4)

        // Zwei Trennen und ein Abgleich scheitern am Löschen: Der Merker bleibt jedes Mal stehen.
        #expect(await bed.service.disconnect() == .disconnected)
        #expect(await bed.service.disconnect() == .disconnected)
        await bed.service.reconcile()
        #expect(bed.isCleanupPending)
        #expect(try bed.hasRatings)

        // Erst das bestätigte Löschen räumt ihn ab.
        await bed.service.reconcile()
        #expect(!bed.isCleanupPending)
        #expect(try !bed.hasRatings)
        #expect(bed.removal.attempts == 5)
    }

    @Test func parallelCleanersCannotDeleteRowsOfANewerConnection() async throws {
        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        try bed.seed()
        bed.removal.failNext(1)
        #expect(await bed.service.disconnect() == .disconnected)

        // Abgleiche und ein neues Verbinden überlappen sich. Es gibt nur diesen einen Besitzer — jede Reihenfolge
        // räumt höchstens die alten Zeilen ab.
        async let first: Void = bed.service.reconcile()
        async let second: Void = bed.service.reconcile()
        async let connected = bed.service.connect(mdblistTestKey)
        _ = await (first, second)
        #expect(await connected == .connected(username: "erfundener_nutzer"))
        #expect(!bed.isCleanupPending)
        #expect(try !bed.hasRatings)

        // Die neue Verbindung schreibt eine Zeile; weitere Abgleiche und Auffrischungen lassen sie stehen.
        let ratings = try await bed.service.refreshed(tmdbID: 603, mediaType: .movie, releaseYear: 1999, quality: .trusted)
        #expect(ratings != nil)
        async let third: Void = bed.service.reconcile()
        async let fourth: Void = bed.service.reconcile()
        async let account: Void = bed.service.refreshAccount()
        _ = await (third, fourth, account)
        #expect(try bed.hasRatings)
        #expect(!bed.isCleanupPending)
    }
}

import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-985: Ein Abgleich-Auftrag trägt die Nummer seines Auslösers. Kommt ein älterer Auftrag über den Aktorwechsel erst nach einem
/// jüngeren an, schreibt er seine Playlist-Liste nicht zurück; Aufträge ohne Nummer verhalten sich wie bisher.
@Suite(.serialized) struct EPGReconcileOrderTests {
    @Test func anOlderOrderArrivingLateKeepsTheNewerPlaylistList() async throws {
        let world = try CoordinatorWorld()
        let coordinator = EPGRefreshCoordinator.shared(container: world.container, dependencies: world.dependencies())
        defer { EPGRefreshCoordinator.release(container: world.container) }
        let newer = SourceSnapshot(copying: Source(kind: .m3uURL, displayName: "Neu"))
        let older = SourceSnapshot(copying: Source(kind: .m3uURL, displayName: "Alt"))

        await coordinator.requestReconcile(playlists: [newer], order: 2)
        await coordinator.requestReconcile(playlists: [older], order: 1)
        #expect(await coordinator.reconcilePlaylists?.map(\.id) == [newer.id], "der ältere Auftrag schreibt nicht zurück")
        #expect(await coordinator.reconcileOrder == 2)

        await coordinator.requestReconcile(playlists: [older])
        #expect(await coordinator.reconcilePlaylists?.map(\.id) == [older.id], "ohne Nummer wie bisher")
    }
}

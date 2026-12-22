import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 4, Plan §5.2 Punkt 4 und A19/A20: Scheitert die Übernahme, wird genau die eigene Fassung
/// gelöscht; ein Absturz zwischen Fassung und Zeilen hinterlässt nur, was der Start wieder räumt; ein
/// Reset hinterlässt nichts. Dazu A14: Nichts übernimmt ohne Nutzerhandlung.
@Suite struct EPGLegacyAdoptionFailureTests {
    private struct Failure: Error {}

    @Test func aNonM3UPlaylistIsNeverAdopted() async throws {
        let fx = try AdoptionFixture()
        let xtream = SourceSnapshot(
            id: fx.playlist.id, kind: .xtream, displayName: "X", credentialRef: fx.playlist.credentialRef,
            createdAt: epgT0, epgOverrideSetAt: epgT0
        )
        await #expect(throws: EPGAdoptionError.noLegacyField) {
            try await fx.adoption.adopt(playlist: xtream, action: .delete)
        }
    }

    @Test func aDeletedPlaylistCannotBeAdopted() async throws {
        let fx = try AdoptionFixture()
        try fx.removePlaylist()

        await #expect(throws: EPGAdoptionError.unknownPlaylist) {
            try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("X"))
        }
        #expect(try await fx.rows().isEmpty)
        #expect(fx.device.backend.count == 0)
    }

    @Test func aFailedInsertDeletesOnlyTheOwnVersionAndLeavesAForeignOneStanding() async throws {
        let fx = try AdoptionFixture()
        let foreign = try fx.device.store.save(entryID: fx.entryID, address: "https://fremd.example.test/x.xml")
        await fx.device.repository.setBeforeRowInsert { throw Failure() }

        await #expect(throws: Failure.self) {
            try await fx.adoption.adopt(playlist: fx.playlist, action: .setAddress("https://neu.example.test/x.xml"))
        }

        #expect(try fx.device.versions(of: fx.entryID) == [foreign], "beide eigenen Fassungen weg, die fremde bleibt")
        #expect(try await fx.rows().isEmpty)
        #expect(try fx.device.store.pendingWrites().isEmpty, "kein Vermerk bleibt liegen")
    }

    @Test func aFailedInsertWithOneVersionLeavesNoTraceEither() async throws {
        let fx = try AdoptionFixture()
        await fx.device.repository.setBeforeRowInsert { throw Failure() }

        await #expect(throws: Failure.self) {
            try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("X"))
        }

        #expect(fx.device.backend.count == 0)
        #expect(try await fx.settings().adoptedPlaylistIDs.isEmpty)
    }

    @Test func aResetWhileAdoptingLeavesNoVersionBehind() async throws {
        let fx = try AdoptionFixture()
        let gate = ActivityQuiesce()
        fx.device.backend.setAfterWrite { account in
            if account.hasPrefix("epg.") { gate.engage() }
        }
        let adoption = fx.adoption
        let playlist = fx.playlist

        await ActivityQuiesce.$current.withValue(gate) {
            await #expect(throws: ActivityQuiesced.self) {
                try await adoption.adopt(playlist: playlist, action: .rename("X"))
            }
        }

        #expect(fx.device.backend.count == 0)
        #expect(try await fx.rows().isEmpty)
    }

    @Test func recoveryAfterACrashBetweenVersionAndRowsRemovesTheOrphanedVersion() async throws {
        let fx = try AdoptionFixture()
        // Der Prozess endet nach dem Schreiben der Fassung, vor dem Einfügen der Zeilen: Vermerk und
        // Fassung stehen, keine Zeile.
        await fx.device.repository.setBeforeRowInsert { throw CancellationError() }
        fx.device.backend.setFailRemovals(true)
        await #expect(throws: (any Error).self) {
            try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("X"))
        }
        fx.device.backend.setFailRemovals(false)
        #expect(try fx.versionCount(of: fx.entryID) == 1)

        let restarted = try fx.device.restarted()

        #expect(try await restarted.repository.recoverPendingWrites() == 1)
        #expect(try restarted.versions(of: fx.entryID).isEmpty)
    }

    // MARK: - Nur auf Nutzerhandlung (A14)

    @Test func nothingAdoptsWithoutAnAction() async throws {
        // Lesen, Abgleichen und Adresse auflösen schreiben nie eine Zeile.
        let fx = try AdoptionFixture()
        _ = try await fx.settings()
        _ = try await fx.device.repository.address(entryID: fx.entryID)
        _ = try await fx.device.repository.recoverPendingWrites()
        _ = try await fx.adoption.catchUpLocalAddresses(playlists: [fx.playlist])
        #expect(try await fx.rows().isEmpty)
        #expect(fx.device.backend.count == 0)
    }
}

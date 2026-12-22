import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 2, Plan §3.4 und Fehlerklasse C (C22): Besitzer eines EPG-Bestands ist eine `Source`
/// ODER eine lebende externe Quelle. Katalog-Schreibwege behalten `requireSourceExists`.
@Suite struct EPGStoreOwnershipTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func dto(_ title: String) -> CachedProgrammeDTO {
        CachedProgrammeDTO(channelTvgID: "tvg-1", title: title, start: start, stop: start.addingTimeInterval(900))
    }

    private func owns(_ id: UUID, in container: ModelContainer) throws -> Bool {
        try epgStoreOwnerExists(id, in: ModelContext(container))
    }

    @Test func aPlaylistAndALiveExternalSourceOwnAStore() async throws {
        let fx = try await ExternalEPGFixture()
        let playlist = UUID()
        try fx.device.addPlaylist(playlist)
        #expect(try owns(playlist, in: fx.container))
        #expect(try owns(fx.entryID, in: fx.container))
    }

    @Test func aDeletedOrUnknownEntryOwnsNothing() async throws {
        let fx = try await ExternalEPGFixture()
        #expect(try !owns(UUID(), in: fx.container))
        try await fx.device.repository.delete(entryID: fx.entryID)
        #expect(try !owns(fx.entryID, in: fx.container))
    }

    @Test func aDeleteRowAloneNeverRevivesAnEntry() async throws {
        // Löschung gewinnt immer (E13): auch wenn `create` fehlt, besitzt die Quelle nichts.
        let fx = try await ExternalEPGFixture()
        let stranger = UUID()
        try await fx.device.deliver([EPGChangeRow(kind: .delete, entryID: stranger, counter: 0, createdAt: epgT0)])
        #expect(try !owns(stranger, in: fx.container))
    }

    @Test func epgWritePathsAcceptALiveExternalSource() async throws {
        let fx = try await ExternalEPGFixture()
        try await fx.cache.replaceProgrammes(sourceID: fx.entryID, [dto("Extern")])
        #expect(try await fx.titles(sourceID: fx.entryID) == ["Extern"])
        #expect(try fx.meta(sourceID: fx.entryID)?.activeProgrammeGeneration != nil)
    }

    @Test func epgWritePathsRefuseADeletedExternalSource() async throws {
        let fx = try await ExternalEPGFixture()
        try await fx.device.repository.delete(entryID: fx.entryID)
        await #expect {
            try await fx.cache.replaceProgrammes(sourceID: fx.entryID, [dto("Zu spät")])
        } throws: { isSourceRemoved($0) }
        #expect(try fx.rowCount(sourceID: fx.entryID) == 0)
    }

    @Test func catalogWritePathsKeepRequiringARealSource() async throws {
        // Eine externe Quelle hat nur Programmtabellen: Kanäle für sie anzulegen bleibt verboten.
        let fx = try await ExternalEPGFixture()
        await #expect {
            try await fx.cache.replaceChannels(
                sourceID: fx.entryID, [CachedChannelDTO(streamID: "1", name: "Eins", kind: .live)]
            )
        } throws: { isSourceRemoved($0) }
    }

    // MARK: - C22: der Aufräumlauf

    @Test func cleanupRunKeepsStoresOfLiveExternalSourcesButNotOfDeletedOnes() async throws {
        let fx = try await ExternalEPGFixture()
        let deleted = try await fx.device.repository.create(name: "Weg", address: fx.address)
        let playlist = UUID()
        try fx.device.addPlaylist(playlist)
        let orphan = UUID()
        try fx.device.addPlaylist(orphan)

        for id in [fx.entryID, deleted, playlist, orphan] {
            try await fx.cache.replaceProgrammes(sourceID: id, [dto("Von \(id.uuidString.prefix(4))")])
        }
        try await fx.device.repository.delete(entryID: deleted)
        let context = ModelContext(fx.container)
        for source in try context.fetch(FetchDescriptor<Source>()) where source.id == orphan {
            context.delete(source)
        }
        try context.save()

        try await fx.cache.removeCachesForDeletedSources()

        #expect(try fx.rowCount(sourceID: fx.entryID) == 1, "lebende externe Quelle überlebt")
        #expect(try fx.rowCount(sourceID: playlist) == 1, "lebende Playlist überlebt")
        #expect(try fx.rowCount(sourceID: deleted) == 0, "gelöschte externe Quelle wird geräumt")
        #expect(try fx.rowCount(sourceID: orphan) == 0, "gelöschte Playlist wird geräumt")
        #expect(try fx.meta(sourceID: deleted) == nil)
        #expect(try fx.meta(sourceID: fx.entryID) != nil)
    }

    @Test func cleanupRunRechecksOwnershipUnderTheGate() async throws {
        // Die zweite Prüfstelle: Eine Quelle, die zwischen Scan und Räumen wieder lebt, bleibt.
        let fx = try await ExternalEPGFixture()
        try await fx.cache.replaceProgrammes(sourceID: fx.entryID, [dto("Bleibt")])
        try await fx.cache.removeCachesForDeletedSources()
        try await fx.cache.removeCachesForDeletedSources()
        #expect(try fx.rowCount(sourceID: fx.entryID) == 1)
    }
}

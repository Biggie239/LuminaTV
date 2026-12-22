import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// Erweiterung von `EPGStagingTests` (B-600): die Rasterabfrage als weitere öffentliche Lese-API.
@Suite struct EPGStagingWindowTests {
    private static let tvgID = "das.de"

    /// B-878 B2 — die dritte Schutzschicht von `ProgrammeFetch` gilt auch für die Rasterabfrage und
    /// die nachgeladene Beschreibung: Eine verwaiste Generation bleibt unsichtbar.
    @Test func orphanedGenerationStaysInvisibleForTheWindowReadAndTheDescription() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await seedGuide(cache, sourceID: sourceID, title: "Alt")

        let context = ModelContext(container)
        context.insert(CachedProgramme(
            channelTvgID: Self.tvgID, title: "Waise", desc: "Darf nie erscheinen",
            start: Date(timeIntervalSince1970: 5_000), stop: Date(timeIntervalSince1970: 9_999_999_999),
            sourceID: sourceID, generation: UUID()
        ))
        try context.save()

        let store = ProgrammeStore.make(modelContainer: container)
        let key = LiveProgrammeLayout.channelLookup(tvgID: Self.tvgID, name: "x", shiftSeconds: nil)!
        let window = Date(timeIntervalSince1970: 0)..<Date(timeIntervalSince1970: 20_000)
        let read = try await store.programmes(
            lookups: [key], sourceID: sourceID, window: window,
            resolvingAt: Date(timeIntervalSince1970: 6_000)
        )
        #expect(read.lanes[key]?.map(\.title) == ["Alt"])

        let orphan = GridProgramme(
            title: "Waise", start: Date(timeIntervalSince1970: 5_000),
            stop: Date(timeIntervalSince1970: 9_999_999_999)
        )
        let channel = try #require(read.channels[key])
        let description = try await store.programmeDescription(
            channel: channel, programme: orphan, sourceID: sourceID
        )
        #expect(description == nil)
    }

    /// B-878 C — auch das Quellensignal für das Raster gehorcht der Sichtbarkeitsregel: Eine Quelle,
    /// deren einzige Zeilen einer verwaisten Generation angehören, hat keine Programmdaten.
    @Test func hasVisibleProgrammesIgnoresAnOrphanedGeneration() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let store = ProgrammeStore.make(modelContainer: container)
        #expect(try await store.hasVisibleProgrammes(sourceID: sourceID) == false)

        let context = ModelContext(container)
        context.insert(CachedProgramme(
            channelTvgID: Self.tvgID, title: "Waise",
            start: Date(timeIntervalSince1970: 5_000), stop: Date(timeIntervalSince1970: 9_000),
            sourceID: sourceID, generation: UUID()
        ))
        try context.save()
        // Noch nie umgeschwenkt: sichtbar wären nur Zeilen ohne Generation — die Waise zählt nicht.
        #expect(try await store.hasVisibleProgrammes(sourceID: sourceID) == false)

        try await seedGuide(cache, sourceID: sourceID, title: "Echt")
        #expect(try await store.hasVisibleProgrammes(sourceID: sourceID))
        // Eine andere Quelle bleibt ohne Programm.
        #expect(try await store.hasVisibleProgrammes(sourceID: UUID()) == false)
    }

    private func makeCache() throws -> (ChannelCacheRepository, ModelContainer) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        return (ChannelCacheRepository.make(modelContainer: container), container)
    }

    private func seedGuide(_ cache: ChannelCacheRepository, sourceID: UUID, title: String) async throws {
        try await cache.replaceProgrammes(sourceID: sourceID, [
            CachedProgrammeDTO(
                channelTvgID: Self.tvgID, title: title,
                start: Date(timeIntervalSince1970: 1_000), stop: Date(timeIntervalSince1970: 9_999_999_999)
            )
        ])
    }
}

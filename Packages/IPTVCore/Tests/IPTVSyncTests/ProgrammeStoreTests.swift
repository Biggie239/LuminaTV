import Testing
import Foundation
import IPTVEPG
import IPTVModels
@testable import IPTVSync

@Suite struct ProgrammeStoreTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func liefertLaufendeUndNaechsteSendung() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await cache.replaceProgrammes(sourceID: sourceID, [
            CachedProgrammeDTO(channelTvgID: "tvg-1", title: "Tagesschau", start: start, stop: start.addingTimeInterval(900)),
            CachedProgrammeDTO(channelTvgID: "tvg-1", title: "Wetter", start: start.addingTimeInterval(900), stop: start.addingTimeInterval(1200)),
        ])

        let store = ProgrammeStore(modelContainer: container)
        let result = try await store.nowNext(tvgID: "tvg-1", sourceID: sourceID, at: start.addingTimeInterval(300))

        #expect(result.now?.title == "Tagesschau")
        #expect(result.next?.title == "Wetter")
    }

    @Test func filtertFremdeQuelleHeraus() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceA = UUID()
        try seedSource(sourceID: sourceA, in: container)
        let sourceB = UUID()
        try seedSource(sourceID: sourceB, in: container)

        try await cache.replaceProgrammes(sourceID: sourceA, [
            CachedProgrammeDTO(channelTvgID: "tvg-1", title: "Von A", start: start, stop: start.addingTimeInterval(900)),
        ])
        try await cache.replaceProgrammes(sourceID: sourceB, [
            CachedProgrammeDTO(channelTvgID: "tvg-1", title: "Von B", start: start, stop: start.addingTimeInterval(900)),
        ])

        let store = ProgrammeStore(modelContainer: container)
        let result = try await store.nowNext(tvgID: "tvg-1", sourceID: sourceA, at: start.addingTimeInterval(300))

        #expect(result.now?.title == "Von A")
    }

    @Test func fremdeQuelleMitVielenSendungenVerdraengtEigeneNicht() async throws {
        // Quellen-Filter muss IM Prädikat stehen: füllt eine fremde Quelle (gleiche tvgID) die
        // ersten 8 Fetch-Plätze, ginge die angefragte Quelle sonst trotz eigener EPG-Daten leer
        // aus.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let eigene = UUID()
        let fremde = UUID()
        try seedSource(sourceID: eigene, in: container)
        try seedSource(sourceID: fremde, in: container)

        // 10 fremde Sendungen, die alle VOR der eigenen starten (frühere start-Sortierung).
        try await cache.replaceProgrammes(sourceID: fremde, (0..<10).map { index in
            CachedProgrammeDTO(
                channelTvgID: "tvg-1",
                title: "Fremd \(index)",
                start: start.addingTimeInterval(Double(index) * 60),
                stop: start.addingTimeInterval(100_000)
            )
        })
        try await cache.replaceProgrammes(sourceID: eigene, [
            CachedProgrammeDTO(channelTvgID: "tvg-1", title: "Eigene Sendung", start: start.addingTimeInterval(3600), stop: start.addingTimeInterval(7200)),
        ])

        let store = ProgrammeStore(modelContainer: container)
        let result = try await store.nowNext(tvgID: "tvg-1", sourceID: eigene, at: start.addingTimeInterval(4000))

        #expect(result.now?.title == "Eigene Sendung")
    }

    @Test func altZeileOhneSourceIDZaehltFuerJedeQuelle() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let store = ProgrammeStore(modelContainer: container)
        // `@testable`-Zugriff auf den vom @ModelActor-Makro generierten (internen) modelContext,
        // um gezielt eine Alt-Zeile ohne sourceID einzufügen — es gibt keinen Produktionscode-Pfad
        // dafür (neue Importe setzen sourceID immer), diese Zeilen existieren nur als Bestand vor
        // Einführung des Felds.
        try await store.insertForTest(CachedProgramme(
            channelTvgID: "tvg-1", title: "Alt", start: start, stop: start.addingTimeInterval(900), sourceID: nil
        ))

        let result = try await store.nowNext(tvgID: "tvg-1", sourceID: UUID(), at: start.addingTimeInterval(300))

        #expect(result.now?.title == "Alt")
    }

    @Test func refreshRaeumtAltZeilenOhneSourceIDMitAb() async throws {
        // Alt-Zeilen sind keiner Quelle zuordenbar — sie dürfen einen Refresh nicht überleben,
        // sonst überschatten ihre veralteten Zeiten dauerhaft die frischen Daten.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let store = ProgrammeStore(modelContainer: container)
        try await store.insertForTest(CachedProgramme(
            channelTvgID: "tvg-1", title: "Veraltet", start: start, stop: start.addingTimeInterval(100_000), sourceID: nil
        ))

        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await cache.replaceProgrammes(sourceID: sourceID, [
            CachedProgrammeDTO(channelTvgID: "tvg-1", title: "Frisch", start: start, stop: start.addingTimeInterval(900)),
        ])

        let result = try await store.nowNext(tvgID: "tvg-1", sourceID: sourceID, at: start.addingTimeInterval(300))

        #expect(result.now?.title == "Frisch")
    }

    @Test func abgelaufeneSendungenKommenNichtZurueck() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await cache.replaceProgrammes(sourceID: sourceID, [
            CachedProgrammeDTO(channelTvgID: "tvg-1", title: "Vergangen", start: start, stop: start.addingTimeInterval(900)),
        ])

        let store = ProgrammeStore(modelContainer: container)
        let result = try await store.nowNext(tvgID: "tvg-1", sourceID: sourceID, at: start.addingTimeInterval(2000))

        #expect(result.now == nil)
        #expect(result.next == nil)
    }

    @Test func unbekannteTvgIDLiefertBeidesNil() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let store = ProgrammeStore(modelContainer: container)

        let result = try await store.nowNext(tvgID: "unbekannt", sourceID: UUID(), at: start)

        #expect(result.now == nil)
        #expect(result.next == nil)
    }

}

import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// B-890: Die Beschreibung reist nur auf Anforderung mit Jetzt/Gleich — und genau für die
/// gewählten Sendungen.
@Suite struct ProgrammeNowNextDescriptionTests {
    @Test func theDefaultReadCarriesNoDescription() async throws {
        let fx = try WindowFixture()
        try await fx.insert(.init(id: "a", title: "Film", from: 0, to: 60, desc: "Text", sourceID: fx.sourceID))
        let result = try await fx.store.nowNext(tvgID: "a", sourceID: fx.sourceID, at: fx.at(5))
        #expect(result.now?.title == "Film")
        #expect(result.now?.desc == nil)
    }

    @Test func aRequestedDescriptionIsTrimmedAndEmptyBecomesNil() async throws {
        let fx = try WindowFixture()
        try await fx.insert(.init(id: "a", title: "Film", from: 0, to: 60, desc: "  Ein Text.\n ", sourceID: fx.sourceID))
        try await fx.insert(.init(id: "a", title: "Leer", from: 60, to: 120, desc: "   ", sourceID: fx.sourceID))
        let result = try await fx.store.nowNext(
            tvgID: "a", sourceID: fx.sourceID, at: fx.at(5), includingDescription: true
        )
        #expect(result.now?.desc == "Ein Text.")
        #expect(result.next?.title == "Leer")
        #expect(result.next?.desc == nil)
    }

    @Test func withOverlappingRunningProgrammesTheChosenOnesTextWins() async throws {
        let fx = try WindowFixture()
        try await fx.insert(.init(id: "a", title: "Früh", from: 0, to: 60, desc: "Text früh", sourceID: fx.sourceID))
        try await fx.insert(.init(id: "a", title: "Spät", from: 10, to: 70, desc: "Text spät", sourceID: fx.sourceID))
        let result = try await fx.store.nowNext(
            tvgID: "a", sourceID: fx.sourceID, at: fx.at(20), includingDescription: true
        )
        #expect(result.now?.title == "Früh")
        #expect(result.now?.desc == "Text früh")
    }

    @Test func aShiftedReadStillCarriesTheDescription() async throws {
        let fx = try WindowFixture()
        try await fx.insert(.init(id: "a", title: "Film", from: 0, to: 60, desc: "Text", sourceID: fx.sourceID))
        let key = fx.lookup("a", shiftSeconds: 3600)
        let result = try await fx.store.nowNext(
            lookup: key, sourceID: fx.sourceID, at: fx.at(65), includingDescription: true
        )
        #expect(result.now?.title == "Film")
        #expect(result.now?.desc == "Text")
        #expect(result.now?.start == fx.at(60))
    }

    @Test func theNameFallbackReturnsTheTextOfTheResolvedChannel() async throws {
        let fx = try WindowFixture()
        let url = URL.temporaryDirectory.appending(path: "epg-\(UUID().uuidString).xml")
        try Data("""
        <tv><channel id="feed-1"><display-name>Sport One</display-name></channel>
        <programme channel="feed-1" start="20231114220000 +0000" stop="20231114230000 +0000">
        <title>Länderspiel</title><desc>Live aus dem Stadion</desc></programme></tv>
        """.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let cache = ChannelCacheRepository.make(modelContainer: fx.container)
        _ = try await cache.replaceProgrammes(sourceID: fx.sourceID, streamingFromFeeds: [url])
        let key = LiveProgrammeLayout.channelLookup(tvgID: "kaputt", name: "Sport One", shiftSeconds: nil)!
        let result = try await fx.store.nowNext(
            lookup: key, sourceID: fx.sourceID, at: Date(timeIntervalSince1970: 1_699_999_200 + 60),
            includingDescription: true
        )
        #expect(result.now?.desc == "Live aus dem Stadion")
    }

    @Test func anOrphanedGenerationNeverLeaksItsDescription() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await cache.replaceProgrammes(sourceID: sourceID, [
            CachedProgrammeDTO(
                channelTvgID: "das.de", title: "Echt", desc: "Echter Text",
                start: Date(timeIntervalSince1970: 1_000), stop: Date(timeIntervalSince1970: 9_999_999_999)
            )
        ])
        let context = ModelContext(container)
        context.insert(CachedProgramme(
            channelTvgID: "das.de", title: "Waise", desc: "Darf nie erscheinen",
            start: Date(timeIntervalSince1970: 500), stop: Date(timeIntervalSince1970: 9_999_999_999),
            sourceID: sourceID, generation: UUID()
        ))
        try context.save()
        let store = ProgrammeStore.make(modelContainer: container)
        let result = try await store.nowNext(
            tvgID: "das.de", sourceID: sourceID, at: Date(timeIntervalSince1970: 2_000),
            includingDescription: true
        )
        #expect(result.now?.title == "Echt")
        #expect(result.now?.desc == "Echter Text")
    }

    @Test func theNormalizationCapsAndTrims() {
        #expect(ProgrammeFetch.normalizedDescription(nil) == nil)
        #expect(ProgrammeFetch.normalizedDescription(" \n ") == nil)
        #expect(ProgrammeFetch.normalizedDescription(" a ") == "a")
        let long = String(repeating: "ä", count: ProgrammeFetch.maxDescriptionLength + 500)
        #expect(ProgrammeFetch.normalizedDescription(long)?.count == ProgrammeFetch.maxDescriptionLength)
    }

    @Test func theGridDescriptionIsCappedLikeTheNowNextOne() async throws {
        let fx = try WindowFixture()
        let long = String(repeating: "x", count: ProgrammeFetch.maxDescriptionLength + 100)
        try await fx.insert(.init(id: "a", title: "Film", from: 0, to: 60, desc: long, sourceID: fx.sourceID))
        let key = fx.lookup("a")
        let channel = try #require(try await fx.store.programmes(
            lookups: [key], sourceID: fx.sourceID, window: fx.at(-60)..<fx.at(200), resolvingAt: fx.at(5)
        ).channels[key])
        let film = GridProgramme(title: "Film", start: fx.at(0), stop: fx.at(60))
        let text = try await fx.store.programmeDescription(channel: channel, programme: film, sourceID: fx.sourceID)
        #expect(text?.count == ProgrammeFetch.maxDescriptionLength)
    }

    @Test func equalTitlesWithDifferentTextsKeepTheirOwnDescription() async throws {
        let fx = try WindowFixture()
        // Zwei gleich benannte Folgen hintereinander; die Texte unterscheiden sich.
        try await fx.insert(.init(id: "a", title: "Serie", from: 0, to: 30, desc: "Folge eins", sourceID: fx.sourceID))
        try await fx.insert(.init(id: "a", title: "Serie", from: 30, to: 60, desc: "Folge zwei", sourceID: fx.sourceID))
        let result = try await fx.store.nowNext(
            tvgID: "a", sourceID: fx.sourceID, at: fx.at(5), includingDescription: true
        )
        #expect(result.now?.desc == "Folge eins")
        #expect(result.next?.desc == "Folge zwei")
    }

    @Test func overlappingProgrammesWithTheSameTitleAndEndKeepTheirOwnDescription() async throws {
        let fx = try WindowFixture()
        try await fx.insert(.init(id: "a", title: "Doppelt", from: 0, to: 60, desc: "Erste Zeile", sourceID: fx.sourceID))
        try await fx.insert(.init(id: "a", title: "Doppelt", from: 10, to: 60, desc: "Zweite Zeile", sourceID: fx.sourceID))
        let early = try await fx.store.nowNext(
            tvgID: "a", sourceID: fx.sourceID, at: fx.at(5), includingDescription: true
        )
        #expect(early.now?.desc == "Erste Zeile")
        // Ab Minute 10 laufen beide; die früher beginnende gewinnt, ihr Text gehört ihr.
        let both = try await fx.store.nowNext(
            tvgID: "a", sourceID: fx.sourceID, at: fx.at(20), includingDescription: true
        )
        #expect(both.now?.start == fx.at(0))
        #expect(both.now?.desc == "Erste Zeile")
    }

    @Test func aShiftedReadKeepsEachDescriptionWithItsProgramme() async throws {
        let fx = try WindowFixture()
        try await fx.insert(.init(id: "a", title: "Serie", from: 0, to: 30, desc: "Folge eins", sourceID: fx.sourceID))
        try await fx.insert(.init(id: "a", title: "Serie", from: 30, to: 60, desc: "Folge zwei", sourceID: fx.sourceID))
        // Versatz +2 h: gespeichert um Minute 5 ist angezeigt Minute 125.
        let key = fx.lookup("a", shiftSeconds: 7200)
        let result = try await fx.store.nowNext(
            lookup: key, sourceID: fx.sourceID, at: fx.at(125), includingDescription: true
        )
        #expect(result.now?.desc == "Folge eins")
        #expect(result.now?.start == fx.at(120))
        #expect(result.next?.desc == "Folge zwei")
        #expect(result.next?.start == fx.at(150))
    }
}

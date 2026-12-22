import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// Die Zuordnung über den Sendernamen (B-707).
///
/// **Was hier auf dem Spiel steht:** Bei einer der Testquellen fanden nur 364 von 3.010 Sendern ihr
/// Programm über die Kennung (12 %), bei der Kontrollquelle 96 %. Der Anbieter vergibt seine
/// Kennungen unsauber. Der Name ist das Einzige, worüber sich Sender und Programm dann noch
/// zusammenführen lassen — **buchstabengenau, oder gar nicht** (Nutzerentscheid 2026-08-11: ein
/// falsches Programm ist ärgerlicher als gar keines).
@Suite struct ProgrammeNameFallbackTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    /// Ein Feed mit Senderdefinitionen und Sendungen darauf.
    private func feed(
        channels: [(id: String, name: String)], programmesOn channelID: String
    ) -> Data {
        let sender = channels.map {
            "<channel id=\"\($0.id)\"><display-name>\($0.name)</display-name></channel>"
        }.joined()
        let programm = """
            <programme channel="\(channelID)" start="20231114220000 +0000" stop="20231114230000 +0000">
            <title>Tagesschau</title></programme>
            """
        return Data("<tv>\(sender)\(programm)</tv>".utf8)
    }

    private func importFeed(
        _ data: Data, sourceID: UUID, container: ModelContainer
    ) async throws {
        let url = URL.temporaryDirectory.appending(path: "epg-\(UUID().uuidString).xml")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let cache = ChannelCacheRepository.make(modelContainer: container)
        _ = try await cache.replaceProgrammes(sourceID: sourceID, streamingFromFeeds: [url])
    }

    private func makeSource() throws -> (ModelContainer, UUID) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        return (container, sourceID)
    }

    /// **Der Kernfall:** Die Kennung des Senders zeigt ins Leere, sein Name trifft.
    @Test func aBrokenIdentifierIsRescuedByTheName() async throws {
        let (container, sourceID) = try makeSource()
        try await importFeed(
            feed(channels: [(id: "feed-1", name: "Sport One")], programmesOn: "feed-1"),
            sourceID: sourceID, container: container
        )
        let store = ProgrammeStore(modelContainer: container)
        let result = try await store.nowNext(
            tvgID: "kennung-die-nirgends-passt", channelNames: ["Sport One"],
            sourceID: sourceID, at: start.addingTimeInterval(300)
        )
        #expect(result.now?.title == "Tagesschau")
    }

    /// **Sender ganz OHNE Kennung** — bei Testanbieter A die Mehrheit, und dort liegt der grösste Teil des
    /// Gewinns (Nutzerentscheid 2026-08-11).
    @Test func aChannelWithoutAnyIdentifierIsServedByItsName() async throws {
        let (container, sourceID) = try makeSource()
        try await importFeed(
            feed(channels: [(id: "feed-1", name: "Sport One")], programmesOn: "feed-1"),
            sourceID: sourceID, container: container
        )
        let store = ProgrammeStore(modelContainer: container)
        let result = try await store.nowNext(
            tvgID: "", channelNames: ["Sport One"],
            sourceID: sourceID, at: start.addingTimeInterval(300)
        )
        #expect(result.now?.title == "Tagesschau")
    }

    /// **Buchstabengenau, sonst gar nicht.** Diese vier Schreibweisen sind der Pin gegen eine
    /// künftige Aufweichung — jede davon würde die Zusage brechen, die der Nutzer getroffen hat.
    @Test func onlyAnExactNameMatches() async throws {
        let (container, sourceID) = try makeSource()
        try await importFeed(
            feed(channels: [(id: "feed-1", name: "Sport One")], programmesOn: "feed-1"),
            sourceID: sourceID, container: container
        )
        let store = ProgrammeStore(modelContainer: container)
        for abweichend in ["sport one", "Sport One HD", "DE: Sport One", "SportOne"] {
            let result = try await store.nowNext(
                tvgID: "", channelNames: [abweichend],
                sourceID: sourceID, at: start.addingTimeInterval(300)
            )
            #expect(result.now == nil, "Die Schreibweise \(abweichend) hätte nicht treffen dürfen.")
        }
    }

    /// **Randleerraum ist kein Unterschied** — XMLTV behandelt ihn als bedeutungslos.
    @Test func surroundingWhitespaceIsNotADifference() async throws {
        let (container, sourceID) = try makeSource()
        try await importFeed(
            feed(channels: [(id: "feed-1", name: "  Sport One  ")], programmesOn: "feed-1"),
            sourceID: sourceID, container: container
        )
        let store = ProgrammeStore(modelContainer: container)
        let result = try await store.nowNext(
            tvgID: "", channelNames: ["Sport One"],
            sourceID: sourceID, at: start.addingTimeInterval(300)
        )
        #expect(result.now?.title == "Tagesschau")
    }

    /// **Zwei Kennungen mit demselben Namen: keiner bekommt etwas.** Der wichtigste Fall — hier
    /// entscheidet sich, ob die App lieber schweigt als zu raten.
    @Test func anAmbiguousNameYieldsNothing() async throws {
        let (container, sourceID) = try makeSource()
        try await importFeed(
            feed(
                channels: [(id: "feed-1", name: "Sport One"), (id: "feed-2", name: "Sport One")],
                programmesOn: "feed-1"
            ),
            sourceID: sourceID, container: container
        )
        let store = ProgrammeStore(modelContainer: container)
        let result = try await store.nowNext(
            tvgID: "", channelNames: ["Sport One"],
            sourceID: sourceID, at: start.addingTimeInterval(300)
        )
        #expect(result.now == nil, "Ein mehrdeutiger Name hat ein Programm bekommen.")
    }

    /// **Die zweite Sicherung im Lesepfad, getrennt geprüft.**
    ///
    /// Der Import streicht mehrdeutige Namen bereits — der Test darüber belegt also dessen Regel,
    /// nicht diese hier. Beide getrennt zu prüfen ist der Punkt: Die Lesesicherung soll auch dann
    /// halten, wenn ein künftiger Schreibweg die Streichung vergisst. Sie kann nur ablehnen, nie
    /// etwas erfinden.
    @Test func theReadPathRefusesTwoRowsForOneName() async throws {
        let (container, sourceID) = try makeSource()
        try await importFeed(
            feed(channels: [(id: "feed-1", name: "Sport One")], programmesOn: "feed-1"),
            sourceID: sourceID, container: container
        )
        // Eine zweite Zeile am Import vorbei — genau das, was die Streichung verhindert hätte.
        let context = ModelContext(container)
        let vorhandene = try context.fetch(FetchDescriptor<CachedEPGChannelName>())
        let generation = try #require(vorhandene.first?.generation)
        context.insert(CachedEPGChannelName(
            displayName: "Sport One", channelTvgID: "feed-2",
            sourceID: sourceID, generation: generation
        ))
        try context.save()

        let store = ProgrammeStore(modelContainer: container)
        let result = try await store.nowNext(
            tvgID: "", channelNames: ["Sport One"],
            sourceID: sourceID, at: start.addingTimeInterval(300)
        )
        #expect(result.now == nil, "Der Lesepfad hat sich für eine von zwei Zeilen entschieden.")
    }

    /// **Die Kennung schlägt den Namen.** Sie ist die Aussage des Anbieters selbst; eine
    /// Namensgleichheit darf sie nie überstimmen.
    @Test func aWorkingIdentifierWinsOverTheName() async throws {
        let (container, sourceID) = try makeSource()
        let sender = "<channel id=\"feed-1\"><display-name>Sport One</display-name></channel>"
        let programme = """
            <programme channel="feed-1" start="20231114220000 +0000" stop="20231114230000 +0000">
            <title>Ueber den Namen</title></programme>
            <programme channel="direkt" start="20231114220000 +0000" stop="20231114230000 +0000">
            <title>Ueber die Kennung</title></programme>
            """
        try await importFeed(
            Data("<tv>\(sender)\(programme)</tv>".utf8), sourceID: sourceID, container: container
        )
        let store = ProgrammeStore(modelContainer: container)
        let result = try await store.nowNext(
            tvgID: "direkt", channelNames: ["Sport One"],
            sourceID: sourceID, at: start.addingTimeInterval(300)
        )
        #expect(result.now?.title == "Ueber die Kennung")
    }

    /// **Die Zuordnung folgt dem Umschwenk.** Ein Import ohne Senderdefinitionen ersetzt den
    /// vorherigen Stand vollständig — die alte Zuordnung darf nicht überleben.
    @Test func theMappingIsReplacedWithItsGeneration() async throws {
        let (container, sourceID) = try makeSource()
        try await importFeed(
            feed(channels: [(id: "feed-1", name: "Sport One")], programmesOn: "feed-1"),
            sourceID: sourceID, container: container
        )
        try await importFeed(
            Data("""
                <tv><programme channel="feed-1" start="20231114220000 +0000" \
                stop="20231114230000 +0000"><title>Tagesschau</title></programme></tv>
                """.utf8),
            sourceID: sourceID, container: container
        )
        let store = ProgrammeStore(modelContainer: container)
        let result = try await store.nowNext(
            tvgID: "", channelNames: ["Sport One"],
            sourceID: sourceID, at: start.addingTimeInterval(300)
        )
        #expect(result.now == nil, "Die Zuordnung des vorigen Imports hat überlebt.")
    }

}

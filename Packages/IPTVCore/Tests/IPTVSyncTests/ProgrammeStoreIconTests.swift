import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// **Die Zuordnung eines Senders zu seinem Logo** (B-904, Plan §2.4): Kennung zuerst, dann die
/// Namen in Vorrangfolge — dieselbe Reihenfolge wie beim Programm, buchstabengenau.
@Suite struct ProgrammeStoreIconTests {
    private typealias Fixture = EPGIconFixture

    private func keyFor(
        _ fx: Fixture, tvgID: String?, name: String, epgName: String? = nil
    ) throws -> EPGIconKey {
        let lookup = try #require(LiveProgrammeLayout.channelLookup(
            tvgID: tvgID, name: name, epgName: epgName, shiftSeconds: nil
        ))
        return lookup.iconKey(sourceID: fx.sourceID)
    }

    private func read(_ fx: Fixture, _ keys: [EPGIconKey]) async throws -> EPGIconRead {
        try await ProgrammeStore(modelContainer: fx.container).channelIcons(keys: keys)
    }

    /// Ein Feed, dessen Sender Sendungen haben (nur „besessene“ Namen stehen in der Namenstabelle).
    private func importSportFeed(_ fx: Fixture) async throws {
        try await fx.importFeeds([Fixture.feed(channels: [
            EPGIconChannel(id: "feed-1", names: ["Sport One"], icon: "https://l.example/sport.png"),
            EPGIconChannel(id: "feed-2", names: ["Doku Plus", "Doku"], icon: "https://l.example/doku.png")
        ], programmesOn: ["feed-1", "feed-2"])])
    }

    @Test func theCanonicalIdentifierIsTheFirstWay() async throws {
        let fx = try Fixture()
        try await importSportFeed(fx)
        // Die Kennung der Playlist weicht in der Schreibweise ab; die Namen sind falsch.
        let key = try keyFor(fx, tvgID: " FEED-1 ", name: "Irgendwas")
        let result = try await read(fx, [key])
        #expect(result.addresses[key] == "https://l.example/sport.png")
        #expect(result.generations[fx.sourceID] == (try fx.activeGeneration()))
    }

    /// Der Anbieter vergibt unbrauchbare Kennungen: Der Sendername (`tvg-name`) trifft.
    @Test func theProgrammeGuideNameIsTheSecondWay() async throws {
        let fx = try Fixture()
        try await importSportFeed(fx)
        let key = try keyFor(fx, tvgID: "kennung-die-nirgends-passt", name: "DE: Sport One HD", epgName: "Sport One")
        #expect(try await read(fx, [key]).addresses[key] == "https://l.example/sport.png")
    }

    @Test func theDisplayNameIsTheThirdWayAndAChannelWithoutIdentifierUsesIt() async throws {
        let fx = try Fixture()
        try await importSportFeed(fx)
        let key = try keyFor(fx, tvgID: nil, name: "Doku Plus")
        #expect(try await read(fx, [key]).addresses[key] == "https://l.example/doku.png")
    }

    @Test func theNameMatchIsLetterExact() async throws {
        let fx = try Fixture()
        try await importSportFeed(fx)
        for abweichend in ["sport one", "Sport One HD", "DE: Sport One", "SportOne"] {
            let key = try keyFor(fx, tvgID: nil, name: abweichend)
            #expect(try await read(fx, [key]).addresses[key] == nil, "\(abweichend) hätte nicht treffen dürfen")
        }
    }

    /// Ein mehrdeutiger Name liefert nichts: Zwei Sender tragen ihn.
    @Test func anAmbiguousNameYieldsNothing() async throws {
        let fx = try Fixture()
        try await fx.importFeeds([Fixture.feed(channels: [
            EPGIconChannel(id: "a", names: ["Sport One"], icon: "https://l.example/a.png"),
            EPGIconChannel(id: "b", names: ["Sport One"], icon: "https://l.example/b.png")
        ], programmesOn: ["a", "b"])])
        let key = try keyFor(fx, tvgID: nil, name: "Sport One")
        #expect(try await read(fx, [key]).addresses[key] == nil)
    }

    /// Die Kennung schlägt den Namen: Trifft sie, wird kein anderer Sender über den Namen gewählt.
    @Test func theIdentifierBeatsTheName() async throws {
        let fx = try Fixture()
        try await importSportFeed(fx)
        let key = try keyFor(fx, tvgID: "feed-1", name: "Doku Plus")
        #expect(try await read(fx, [key]).addresses[key] == "https://l.example/sport.png")
    }

    @Test func theNamesAreTriedInPriorityOrder() async throws {
        let fx = try Fixture()
        try await importSportFeed(fx)
        // `tvg-name` zuerst: „Sport One“ gewinnt gegen den Anzeigenamen „Doku Plus“.
        let key = try keyFor(fx, tvgID: nil, name: "Doku Plus", epgName: "Sport One")
        #expect(try await read(fx, [key]).addresses[key] == "https://l.example/sport.png")
        // Der erste Name ohne Logo fällt durch zum nächsten.
        let durchgefallen = try keyFor(fx, tvgID: nil, name: "Doku Plus", epgName: "Unbekannt")
        #expect(try await read(fx, [durchgefallen]).addresses[durchgefallen] == "https://l.example/doku.png")
    }

    /// Bekannte Grenze (Plan §2.4): Ein Sender ohne Sendungen steht nicht in der Namenstabelle und
    /// findet sein Logo nur über die Kennung.
    @Test func aChannelWithoutProgrammesIsFoundByIdentifierOnly() async throws {
        let fx = try Fixture()
        try await fx.importFeeds([Fixture.feed(channels: [
            EPGIconChannel(id: "leer", names: ["Leer"], icon: "https://l.example/leer.png")
        ])])
        let ueberKennung = try keyFor(fx, tvgID: "leer", name: "x")
        let ueberName = try keyFor(fx, tvgID: nil, name: "Leer")
        let result = try await read(fx, [ueberKennung, ueberName])
        #expect(result.addresses[ueberKennung] == "https://l.example/leer.png")
        #expect(result.addresses[ueberName] == nil)
    }

    @Test func aMixedBatchAnswersEachKeyAndReportsTheQueryCount() async throws {
        let fx = try Fixture()
        try await importSportFeed(fx)
        let direkt = try keyFor(fx, tvgID: "feed-1", name: "x")
        let ueberName = try keyFor(fx, tvgID: nil, name: "Doku Plus")
        let nichts = try keyFor(fx, tvgID: "gibt-es-nicht", name: "Nirgends")
        let result = try await read(fx, [direkt, ueberName, nichts])
        #expect(result.addresses[direkt] == "https://l.example/sport.png")
        #expect(result.addresses[ueberName] == "https://l.example/doku.png")
        #expect(result.addresses[nichts] == nil)
        // 1 Mengenabfrage (Kennungen) + 2 Namensauflösungen + 1 Mengenabfrage (gefundene Kennungen).
        #expect(result.queryCount == 4)
    }

    /// Ein Schlüssel, der schon über die Kennung trifft, löst nie einen Namensrückfall aus.
    @Test func aDirectHitCostsExactlyOneQuery() async throws {
        let fx = try Fixture()
        try await importSportFeed(fx)
        let keys = try ["feed-1", "feed-2"].map { try keyFor(fx, tvgID: $0, name: "Sport One") }
        #expect(try await read(fx, keys).queryCount == 1)
    }

    @Test func moreThanTheLimitOfKeysIsRefused() async throws {
        let fx = try Fixture()
        let keys = try (0...ProgrammeStore.maxIconKeysPerRead).map { try keyFor(fx, tvgID: "k\($0)", name: "n") }
        await #expect(throws: EPGIconReadError.tooManyKeys(
            limit: ProgrammeStore.maxIconKeysPerRead, requested: keys.count
        )) { _ = try await read(fx, keys) }
        let genau = Array(keys.prefix(ProgrammeStore.maxIconKeysPerRead))
        #expect(try await read(fx, genau).addresses.isEmpty)
    }

    @Test func keysOfDifferentSourcesAreReadPerSource() async throws {
        let fx = try Fixture()
        let other = UUID()
        try seedSource(sourceID: other, in: fx.container)
        try await importSportFeed(fx)
        let key = try keyFor(fx, tvgID: "feed-1", name: "x")
        let fremd = try #require(LiveProgrammeLayout.channelLookup(tvgID: "feed-1", name: "x", shiftSeconds: nil))
            .iconKey(sourceID: other)
        let result = try await read(fx, [key, fremd])
        #expect(result.addresses[key] == "https://l.example/sport.png")
        #expect(result.addresses[fremd] == nil)
        #expect(Set(result.generations.keys) == [fx.sourceID, other])
    }

    /// Nach einem Umschwenk liefert dieselbe Frage den neuen Stand und die neue Generation.
    @Test func aSwapChangesTheAnswerAndTheReportedGeneration() async throws {
        let fx = try Fixture()
        try await fx.importFeeds([Fixture.feed(channels: [EPGIconChannel(id: "a", names: ["A"], icon: "https://l.example/alt.png")])])
        let store = ProgrammeStore(modelContainer: fx.container)
        let key = try keyFor(fx, tvgID: "a", name: "A")
        let vorher = try await store.channelIcons(keys: [key])

        try await fx.importFeeds([Fixture.feed(channels: [EPGIconChannel(id: "a", names: ["A"], icon: "https://l.example/neu.png")])])
        let nachher = try await store.channelIcons(keys: [key])

        #expect(vorher.addresses[key] == "https://l.example/alt.png")
        #expect(nachher.addresses[key] == "https://l.example/neu.png")
        #expect(vorher.generations[fx.sourceID] != nachher.generations[fx.sourceID])
    }
}

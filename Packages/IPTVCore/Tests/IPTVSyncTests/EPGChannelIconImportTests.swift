import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// **Senderlogos im Umschwenk** (B-904, Plan §2.3): Sie entstehen im selben `write`-Block wie die
/// Namen, tragen die Staging-Generation und werden vom selben Marker sichtbar.
@Suite struct EPGChannelIconImportTests {
    private typealias Fixture = EPGIconFixture

    // MARK: - Sammler (reine Regel)

    @Test func theCollectorKeepsTheFirstCleanAddressPerIdentifier() {
        var sammler = EPGIconCollector(limit: 10)
        sammler.note(canonicalID: "ard.de", address: "https://l.example/erst.png")
        sammler.note(canonicalID: "ard.de", address: "https://l.example/zweit.png")
        #expect(sammler.addresses == ["ard.de": "https://l.example/erst.png"])
    }

    /// Eine unsaubere Adresse belegt nichts — ein späterer Feed darf die Lücke füllen.
    @Test func anUncleanAddressDoesNotClaimTheIdentifier() {
        var sammler = EPGIconCollector(limit: 10)
        sammler.note(canonicalID: "ard.de", address: "file:///etc/passwd")
        #expect(sammler.addresses.isEmpty)
        sammler.note(canonicalID: "ard.de", address: "https://l.example/ok.png")
        #expect(sammler.addresses["ard.de"] == "https://l.example/ok.png")
    }

    /// Grenzliste Nr. 6: Der Deckel stoppt neue Kennungen und zählt den Überlauf als Zahl.
    @Test func theCapStopsNewIdentifiersAndCountsTheOverflow() {
        var sammler = EPGIconCollector(limit: 2)
        sammler.note(canonicalID: "a", address: "https://l.example/a.png")
        sammler.note(canonicalID: "b", address: "https://l.example/b.png")
        sammler.note(canonicalID: "c", address: "https://l.example/c.png")
        sammler.note(canonicalID: "d", address: "https://l.example/d.png")
        #expect(sammler.addresses.keys.sorted() == ["a", "b"])
        #expect(sammler.droppedForLimit == 2)
        // Eine bereits aufgenommene Kennung zählt nie als Überlauf, und eine unsaubere Adresse auch nicht.
        sammler.note(canonicalID: "a", address: "https://l.example/andere.png")
        sammler.note(canonicalID: "e", address: "ftp://l.example/e.png")
        #expect(sammler.droppedForLimit == 2)
    }

    @Test func anEmptyIdentifierIsNeverCollected() {
        var sammler = EPGIconCollector(limit: 2)
        sammler.note(canonicalID: "", address: "https://l.example/a.png")
        #expect(sammler.addresses.isEmpty)
    }

    /// Der Sammler ist über **Bytes** gedeckelt, nicht über sichtbare Zeichen. Eine
    /// Adresse aus 18-Byte-Zeichen, die nach `count` weit unter 512 liegt, ist über der Grenze und
    /// wird nicht aufgenommen; ebenso eine zu lange Kennung. Damit hält der Sammler höchstens
    /// `limit × 512` Bytes Adressen.
    @Test func theCollectorIsBoundedInBytesNotInCharacters() {
        let prefix = "https://l.example/"
        let familie = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        let zuGross = prefix + String(repeating: familie, count: 28)
        #expect(zuGross.count < CleanHTTPAddress.maxUTF8Bytes)
        #expect(zuGross.utf8.count > CleanHTTPAddress.maxUTF8Bytes)

        var sammler = EPGIconCollector(limit: 100)
        sammler.note(canonicalID: "a", address: zuGross)
        #expect(sammler.addresses.isEmpty)
        // Eine Kennung über der Bytegrenze wird nicht zum Schlüssel.
        sammler.note(
            canonicalID: String(repeating: "k", count: CleanHTTPAddress.maxUTF8Bytes + 1),
            address: "https://l.example/ok.png"
        )
        #expect(sammler.addresses.isEmpty)
        // Genau an der Grenze: angenommen.
        let genau = String(repeating: "k", count: CleanHTTPAddress.maxUTF8Bytes)
        sammler.note(canonicalID: genau, address: "https://l.example/ok.png")
        #expect(sammler.addresses.count == 1)

        // Obergrenze des gesamten Sammlers: Deckel × Bytegrenze.
        var voll = EPGIconCollector(limit: 50)
        let maximal = prefix + String(repeating: "a", count: CleanHTTPAddress.maxUTF8Bytes - prefix.utf8.count)
        for index in 0..<200 { voll.note(canonicalID: "k\(index)", address: maximal) }
        #expect(voll.addresses.count == 50)
        #expect(voll.addresses.values.reduce(0) { $0 + $1.utf8.count } <= 50 * CleanHTTPAddress.maxUTF8Bytes)
    }

    // MARK: - Import: Generation, Vorrang, Adressregel, Deckel

    /// Grenzliste „Icons tragen die aktive Generation".
    @Test func iconsCarryTheActiveGeneration() async throws {
        let fx = try Fixture()
        try await fx.importFeeds([Fixture.feed(channels: [
            EPGIconChannel(id: "ard.de", names: ["Das Erste"], icon: "https://l.example/ard.png"),
            EPGIconChannel(id: "zdf.de", names: ["ZDF"], icon: "https://l.example/zdf.png")
        ], programmesOn: ["ard.de"])])

        let rows = try fx.allIconRows()
        #expect(rows.map(\.channelTvgID).sorted() == ["ard.de", "zdf.de"])
        let active = try #require(try fx.activeGeneration())
        #expect(rows.allSatisfy { $0.generation == active })
        #expect(try await fx.visibleIcon(forID: "ard.de") == "https://l.example/ard.png")
    }

    @Test func theIdentifierIsStoredCanonically() async throws {
        let fx = try Fixture()
        try await fx.importFeeds([Fixture.feed(channels: [
            EPGIconChannel(id: "  ARD.de ", names: ["Das Erste"], icon: "https://l.example/ard.png")
        ])])
        #expect(try fx.allIconRows().map(\.channelTvgID) == ["ard.de"])
    }

    @Test func theFirstFeedWithACleanAddressWins() async throws {
        let fx = try Fixture()
        try await fx.importFeeds([
            Fixture.feed(channels: [EPGIconChannel(id: "ARD.de", names: ["A"], icon: "https://l.example/feed1.png")]),
            Fixture.feed(channels: [EPGIconChannel(id: "ard.de", names: ["A"], icon: "https://l.example/feed2.png")])
        ])
        #expect(try fx.allIconRows().map(\.iconURL) == ["https://l.example/feed1.png"])
    }

    @Test func aLaterFeedFillsTheGapsOfAnEarlierOne() async throws {
        let fx = try Fixture()
        try await fx.importFeeds([
            Fixture.feed(channels: [
                EPGIconChannel(id: "a", names: ["A"], icon: "https://l.example/a1.png"),
                EPGIconChannel(id: "b", names: ["B"], icon: nil),
                EPGIconChannel(id: "c", names: ["C"], icon: "file:///etc/passwd")
            ]),
            Fixture.feed(channels: [
                EPGIconChannel(id: "a", names: ["A"], icon: "https://l.example/a2.png"),
                EPGIconChannel(id: "b", names: ["B"], icon: "https://l.example/b2.png"),
                EPGIconChannel(id: "c", names: ["C"], icon: "https://l.example/c2.png")
            ])
        ])
        let rows = Dictionary(uniqueKeysWithValues: try fx.allIconRows().map { ($0.channelTvgID, $0.iconURL) })
        #expect(rows == [
            "a": "https://l.example/a1.png", "b": "https://l.example/b2.png",
            "c": "https://l.example/c2.png"
        ])
    }

    /// Grenzliste Nr. 3–5 auf dem Schreibweg: nichts Unsauberes landet in der Tabelle.
    @Test func uncleanAddressesAreNeverStored() async throws {
        let fx = try Fixture()
        try await fx.importFeeds([Fixture.feed(channels: [
            EPGIconChannel(id: "file", names: ["F"], icon: "file:///etc/passwd"),
            EPGIconChannel(id: "data", names: ["D"], icon: "data:image/png;base64,AAAA"),
            EPGIconChannel(id: "rel", names: ["R"], icon: "logo.png"),
            EPGIconChannel(id: "user", names: ["U"], icon: "https://nutzer:pass@l.example/u.png"),
            EPGIconChannel(id: "query", names: ["Q"], icon: "https://l.example/q.png?token=geheim"),
            EPGIconChannel(id: "frag", names: ["G"], icon: "https://l.example/g.png#x"),
            EPGIconChannel(id: "gut", names: ["Gut"], icon: "https://l.example/gut.png")
        ])])
        #expect(try fx.allIconRows().map(\.channelTvgID) == ["gut"])
    }

    /// Plan §2.1: Ein Sender nur mit Kennung und Icon (ohne Namen) trägt sein Logo bis in die Tabelle.
    @Test func aChannelWithoutNamesStillStoresItsIcon() async throws {
        let fx = try Fixture()
        try await fx.importFeeds([Fixture.feed(channels: [
            EPGIconChannel(id: "namenlos", names: [], icon: "https://l.example/n.png")
        ])])
        #expect(try fx.allIconRows().map(\.channelTvgID) == ["namenlos"])
        #expect(try await fx.visibleIcon(forID: "namenlos") == "https://l.example/n.png")
    }

    @Test func theImportHonoursTheInjectedCapAndWritesInBatches() async throws {
        let fx = try Fixture()
        let channels = (0..<7).map { EPGIconChannel(id: "k\($0)", names: ["K\($0)"], icon: Optional("https://l.example/\($0).png")) }
        let url = try fx.writeFeed(Fixture.feed(channels: channels))
        defer { try? FileManager.default.removeItem(at: url) }

        _ = try await fx.cache.replaceProgrammes(
            sourceID: fx.sourceID, streamingFromFeeds: [url], batchSize: 2, channelIconLimit: 3
        )
        #expect(try fx.allIconRows().count == 3)

        // Ohne Deckel (Batch 2, sieben Zeilen — Rest-Batch inklusive): alle sieben.
        try await fx.importFeeds([Fixture.feed(channels: channels)], batchSize: 2)
        #expect(try fx.allIconRows().count == 7)
    }

    /// Die Array-Fassung schreibt keine Icons; räumt die Quelle ihr Programm, verschwinden sie mit.
    @Test func clearingTheGuideRemovesTheIcons() async throws {
        let fx = try Fixture()
        try await fx.importFeeds([Fixture.feed(channels: [
            EPGIconChannel(id: "a", names: ["A"], icon: "https://l.example/a.png")
        ])])
        #expect(try await fx.visibleIcon(forID: "a") != nil)

        try await fx.cache.replaceProgrammes(sourceID: fx.sourceID, [])

        #expect(try await fx.visibleIcon(forID: "a") == nil)
        #expect(try fx.allIconRows().isEmpty, "das Räumen nach dem Umschwenk erfasst auch die Icons")
    }

    // MARK: - Grenzliste Nr. 8: Abbruch und Fehler lassen den alten Stand sichtbar

    private func seedOldGuide(_ fx: Fixture) async throws {
        try await fx.importFeeds([Fixture.feed(channels: [
            EPGIconChannel(id: "alt", names: ["Alt"], icon: "https://l.example/alt.png")
        ], programmesOn: ["alt"])])
    }

    @Test func aParseFailureLeavesTheOldIconsVisible() async throws {
        let fx = try Fixture()
        try await seedOldGuide(fx)
        let oldRows = try fx.allIconRows()

        let kaputt = Fixture.feed(channels: [
            EPGIconChannel(id: "neu", names: ["Neu"], icon: "https://l.example/neu.png")
        ], programmesOn: ["neu"]) + "<programme"
        await #expect(throws: (any Error).self) { try await fx.importFeeds([kaputt]) }

        #expect(try await fx.visibleIcon(forID: "alt") == "https://l.example/alt.png")
        #expect(try await fx.visibleIcon(forID: "neu") == nil)
        #expect(try fx.allIconRows().map(\.persistentModelID) == oldRows.map(\.persistentModelID))
    }

    @Test func aCancellationLeavesTheOldIconsVisible() async throws {
        let fx = try Fixture()
        try await seedOldGuide(fx)
        let programmes = (0..<6).map { _ in "neu" }
        let url = try fx.writeFeed(Fixture.feed(channels: [
            EPGIconChannel(id: "neu", names: ["Neu"], icon: "https://l.example/neu.png")
        ], programmesOn: programmes))
        defer { try? FileManager.default.removeItem(at: url) }

        final class TaskBox: @unchecked Sendable { var task: Task<Void, Error>? }
        let box = TaskBox()
        let cache = fx.cache, sourceID = fx.sourceID
        box.task = Task {
            _ = try await cache.replaceProgrammes(
                sourceID: sourceID, streamingFromFeeds: [url], batchSize: 1,
                onBatch: { _ in box.task?.cancel() }
            )
        }
        await #expect(throws: CancellationError.self) { try await box.task?.value }

        #expect(try await fx.visibleIcon(forID: "alt") == "https://l.example/alt.png")
        #expect(try await fx.visibleIcon(forID: "neu") == nil)
    }

    /// Der Speicherfehler NACH dem Schreiben der Icons (die Zeilen sind bereits festgeschrieben):
    /// Der Marker bleibt unberührt, die Staging-Zeilen verschwinden (Weg 4).
    @Test func aFailureAfterTheIconsWereWrittenLeavesTheOldIconsAndClearsTheStaging() async throws {
        let fx = try Fixture()
        try await seedOldGuide(fx)
        let before = try fx.activeGeneration()

        await #expect(throws: EPGIconTestError.self) {
            try await fx.cache.swapForTest(sourceID: fx.sourceID) { context, generation in
                context.insert(CachedEPGChannelIcon(
                    channelTvgID: "neu", iconURL: "https://l.example/neu.png",
                    sourceID: fx.sourceID, generation: generation
                ))
                try context.save()
                throw EPGIconTestError.injected
            }
        }

        #expect(try fx.activeGeneration() == before)
        #expect(try await fx.visibleIcon(forID: "alt") == "https://l.example/alt.png")
        #expect(try await fx.visibleIcon(forID: "neu") == nil)
        #expect(try fx.allIconRows().map(\.channelTvgID) == ["alt"], "Löschweg 4: die Staging-Zeile ist weg")
    }
}

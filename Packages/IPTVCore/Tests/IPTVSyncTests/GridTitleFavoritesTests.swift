#if DEBUG
import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-908 P6-8a-1, Plan §30.r.5.1 „Raster“ (RS-P1, RS4): Der Bedarf `.titles` der Gruppenlesung mit den Karten des Rasters und sein **Vertrag**
/// gegen die Regel der Detailseite (`isFavorite(rows:deck:gone:)` über das Deck der Karte). Alle Fixtures sind erfunden.
@MainActor
struct GridTitleFavoritesTests {
    private let world: TitleListWorld

    init() throws { world = try TitleListWorld() }

    private func grid(
        streams: [String] = [], directories: [SeriesDirectoryRef] = [], kind: ChannelKind = .vod,
        locks: ContentLockSnapshot = .off, star: TitleStarMode = TitleListWorld.star(), counter: TitleListCounter? = nil
    ) async throws -> TitleFavoriteGroupReading {
        let rows = streams.map { TitleListAnchors.Row(streamID: $0, storedTitleKey: nil) }
        let probe = counter.map { counter in TitleListAnchors.Probe(read: { counter.hit() }) }
        return try await world.group(
            kind: kind, locks: locks, star: star, demand: .titles,
            cards: TitleListAnchors.CardRequest(streams: rows, directories: directories), probe: probe
        )
    }

    private func ref(_ key: String, group: String? = "G") -> SeriesDirectoryRef {
        SeriesDirectoryRef(sourceID: world.source, groupTitle: group, seriesKey: key)
    }

    // MARK: - RS-P1: Titel und Kennungen stammen aus der einen Lesung

    @Test func rsP1TheReadingEqualsTheDirectCalls() async throws {
        world.row("a", order: 1)
        world.row("b", order: 2)
        world.row("c", key: "t:2", order: 3)
        world.star("a", at: 200)
        world.star("x", at: 100, storedKey: "t:1")
        let reading = try await grid(streams: ["a", "b", "c"])
        let direct = try world.channels(["a", "b", "c"].map { .stored($0, nil) }, listing: .requireListedRow)
        #expect(reading.cardIdentities?.byStream == direct.identities)
        #expect(reading.stand?.generation == direct.generation && reading.stand?.hiddenMark == direct.hiddenMark)
        let listing = try await world.goneListing()
        let expected = Set(listing.entries.flatMap { entry in
            entry.origins.keys.compactMap { form in entry.identity.map { GridFormIdentity(identity: $0, form: form) } }
        })
        let identity = try #require(world.identity("t:1"))
        #expect(reading.titles == expected && reading.titles == [GridFormIdentity(identity: identity, form: .stream)])
    }

    @Test func offModeLiveAndLockEverythingReadNothing() async throws {
        world.row("a", order: 1)
        world.star("a", at: 200)
        let counter = TitleListCounter()
        let off = try await grid(streams: ["a"], star: TitleStarMode.base(TitleListWorld.writeGate(open: true)), counter: counter)
        #expect(off.stand == nil && off.titles.isEmpty && off.cardIdentities == nil)
        #expect(try await grid(streams: ["a"], kind: .live, counter: counter).stand == nil)
        #expect(try await grid(streams: ["a"], locks: .lockEverything, counter: counter).stand == nil)
        #expect(counter.value == 0)
    }

    /// Kein Abruf je Karte: Je Block von 50 Streams genau die Abrufe der Auflösung; 120 Karten kosten drei Blöcke, nicht 120.
    @Test func callsGrowWithBlocksNeverWithCards() async throws {
        for index in 0..<120 { world.row("s\(index)", key: "t:\(index)", order: index) }
        world.star("s0", at: 100)
        let all = try await grid(streams: (0..<120).map { "s\($0)" }, counter: nil)
        #expect(all.cardIdentities?.byStream.count == 120)
        let many = TitleListCounter(), few = TitleListCounter(), none = TitleListCounter()
        _ = try await grid(streams: (0..<120).map { "s\($0)" }, counter: many)
        _ = try await grid(streams: (0..<20).map { "s\($0)" }, counter: few)
        _ = try await grid(streams: [], counter: none)
        let (perBlockMany, perBlockFew) = (many.value - none.value, few.value - none.value)
        #expect(many.value < 120 && perBlockMany == perBlockFew * 3, "drei Blöcke gegen einen: \(perBlockMany) / \(perBlockFew)")
        #expect(perBlockFew > 0 && none.value > 0, "Grundlast der Favoriten-Titel, ohne neue Karten kein weiterer Abruf")
    }

    // MARK: - RS4: Vertrag gegen die Regel der Detailseite

    private func expectedStreamBadge(_ id: String, kind: ChannelKind = .vod, locks: ContentLockSnapshot = .off) async throws -> Bool {
        let (repository, source) = (world.repository, world.source)
        let entry: TitleEntryRef = kind == .series ? .series(sourceID: source, streamID: id) : .film(sourceID: source, streamID: id)
        let result = try await TitleGroupingReadGate.$testOverride.withValue(true) {
            try await repository.titleVersionDeck(entry: entry, locks: locks, userEnabled: true)
        }
        guard let deck = result.deck.map(TitleFavoriteDeck.stream) else { return false }
        return try await ruleBadge(deck, locks: locks)
    }

    private func expectedDirectoryBadge(_ ref: SeriesDirectoryRef, key: String, locks: ContentLockSnapshot = .off) async throws -> Bool {
        let repository = world.repository
        let result = try await TitleGroupingReadGate.$testOverride.withValue(true) {
            try await repository.seriesDirectoryDeck(entry: ref, titleKey: key, locks: locks, userEnabled: true)
        }
        guard let deck = result.deck.map(TitleFavoriteDeck.directory) else { return false }
        return try await ruleBadge(deck, locks: locks)
    }

    private func ruleBadge(_ deck: TitleFavoriteDeck, locks: ContentLockSnapshot) async throws -> Bool {
        let repository = world.repository
        let gone = try await TitleGroupingReadGate.$testOverride.withValue(true) {
            try await repository.titleFavoriteGone(deck: deck, locks: locks, userEnabled: true)
        }
        let rows = try world.container.mainContext.fetch(FetchDescriptor<FavoriteChannel>())
        return TitleFavoriteMembership.isFavorite(rows: rows, deck: deck, gone: gone)
    }

    private func badge(_ reading: TitleFavoriteGroupReading, stream id: String) -> Bool {
        guard let identity = reading.cardIdentities?.byStream[id] else { return false }
        return reading.titles.contains(GridFormIdentity(identity: identity, form: .stream))
    }

    private func badge(_ reading: TitleFavoriteGroupReading, directory ref: SeriesDirectoryRef) -> Bool {
        guard let identity = reading.cardIdentities?.byDirectory[ref] else { return false }
        return reading.titles.contains(GridFormIdentity(identity: identity, form: .directory))
    }

    /// RS4 Film: Zwei Fassungen, Stern an a: beide Karten leuchten; ein anderer Titel nicht.
    @Test func rs4Film() async throws {
        world.row("a", order: 1)
        world.row("b", order: 2)
        world.row("c", key: "t:2", order: 3)
        world.star("a", at: 100)
        let reading = try await grid(streams: ["a", "b", "c"])
        for id in ["a", "b", "c"] {
            let expected = try await expectedStreamBadge(id)
            #expect(badge(reading, stream: id) == expected, "Karte \(id)")
        }
        #expect(badge(reading, stream: "b") && !badge(reading, stream: "c"))
    }

    /// RS4 Xtream-Serie: dieselbe Regel für Streams der Art Serie.
    @Test func rs4XtreamSeries() async throws {
        world.row("a", kind: .series, order: 1)
        world.row("b", kind: .series, order: 2)
        world.star("a", kind: .series, at: 100)
        let reading = try await grid(streams: ["a", "b"], kind: .series)
        for id in ["a", "b"] {
            let expected = try await expectedStreamBadge(id, kind: .series)
            #expect(badge(reading, stream: id) == expected, "Karte \(id)")
        }
        #expect(badge(reading, stream: "b"))
    }

    /// RS4 M3U: Stern an der Verzeichniszeile d1; die Karte d2 desselben Titels leuchtet über ihr Verzeichnis-Deck.
    @Test func rs4M3U() async throws {
        world.stampDerivation()
        world.dir("d1", key: "t:9", order: 1)
        world.dir("d2", group: "H", key: "t:9", order: 2)
        world.star("", kind: .series, at: 100, seriesKey: "d1", group: "G")
        let refs = [ref("d1"), ref("d2", group: "H")]
        let reading = try await grid(directories: refs, kind: .series)
        for item in refs {
            let expected = try await expectedDirectoryBadge(item, key: "t:9")
            #expect(badge(reading, directory: item) == expected, "Karte \(item.seriesKey)")
        }
        #expect(badge(reading, directory: refs[1]))
    }

    /// RS4 verschmolzene Serie: Stern nur an der Stream-Form: Stream-Karte leuchtet, Verzeichnis-Karte **nicht** (Marken je Form).
    @Test func rs4MergedSeriesMarksPerForm() async throws {
        world.stampDerivation()
        world.row("s1", key: "t:7", kind: .series, order: 1)
        world.dir("d1", key: "t:7", order: 1)
        world.star("s1", kind: .series, at: 100)
        let item = ref("d1")
        let reading = try await grid(streams: ["s1"], directories: [item], kind: .series)
        let streamRule = try await expectedStreamBadge("s1", kind: .series)
        let directoryRule = try await expectedDirectoryBadge(item, key: "t:7")
        #expect(badge(reading, stream: "s1") == streamRule)
        #expect(badge(reading, directory: item) == directoryRule)
        #expect(badge(reading, stream: "s1") && !badge(reading, directory: item))
    }

    /// RS4 gesperrte Zweitzeile (L-28): Der Stern liegt nur auf der gesperrten Fassung b; unter Sperre leuchtet die freie Karte a nicht.
    @Test func rs4LockedSecondRow() async throws {
        world.row("a", group: "Frei", order: 1)
        world.row("b", group: "Gesperrt", order: 2)
        world.star("b", at: 100)
        let locks = world.locked(["Gesperrt"])
        let reading = try await grid(streams: ["a"], locks: locks)
        let rule = try await expectedStreamBadge("a", locks: locks)
        #expect(badge(reading, stream: "a") == rule)
        #expect(!badge(reading, stream: "a"))
    }

    /// RS4 ausgeblendet: Stern auf b in einer ausgeblendeten Kategorie; die Karte a leuchtet genau dann, wenn die Regel auf ihrem Deck es sagt.
    @Test func rs4Hidden() async throws {
        world.row("a", group: "Frei", order: 1)
        world.row("b", group: "Versteckt", order: 2)
        world.hide("Versteckt")
        world.star("b", at: 100)
        let reading = try await grid(streams: ["a"])
        let rule = try await expectedStreamBadge("a")
        #expect(badge(reading, stream: "a") == rule)
    }

    /// RS4 fremde Kennung (K1): Eine gespeicherte Kennung eines anderen Titels macht die Zeile zu keinem Mitglied.
    @Test func rs4ForeignStoredKey() async throws {
        world.row("a", order: 1)
        world.row("b", order: 2)
        world.star("a", at: 100, storedKey: "t:fremd")
        let reading = try await grid(streams: ["a", "b"])
        for id in ["a", "b"] {
            let expected = try await expectedStreamBadge(id)
            #expect(badge(reading, stream: id) == expected, "Karte \(id)")
        }
    }

    /// RS4 entfernt: Der Stern liegt auf einer entfernten Fassung x; die vorhandene Karte b leuchtet (E30 a), mit geschlossenem Schreib-Tor nicht.
    @Test func rs4Gone() async throws {
        world.row("b", order: 1)
        world.star("x", at: 100, storedKey: "t:1")
        let reading = try await grid(streams: ["b"])
        let rule = try await expectedStreamBadge("b")
        #expect(badge(reading, stream: "b") == rule)
        #expect(badge(reading, stream: "b"))
        let closed = try await grid(streams: ["b"], star: TitleListWorld.star(writeOpen: false))
        #expect(!badge(closed, stream: "b"), "ohne Schreib-Tor zählt keine entfernte Fassung")
    }
}
#endif

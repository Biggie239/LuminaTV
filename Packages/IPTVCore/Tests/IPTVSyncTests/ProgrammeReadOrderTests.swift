import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// **Die Lese-APIs über die Lesereihenfolge** (B-905 PR 3, Plan §4.2, §4.3, §9.3) — gegen einen echten
/// In-Memory-Store. Alle Zeiten fest (`EPGReadOrderFixture.t0`), keine Wanduhr.
@Suite struct ProgrammeReadOrderTests {
    typealias Show = ReadOrderShow
    let t0 = EPGReadOrderFixture.t0

    // MARK: - Klasse C

    /// C1: Generationslose Zeilen der aktiven Playlist und der Altpool bleiben bei offenem Schalter
    /// über den eigenen Bestand sichtbar — immer der heutige Pfad.
    @Test func c1GenerationlessRowsOfTheActivePlaylistStayVisible() async throws {
        let fx = try EPGReadOrderFixture()
        try fx.insertWithoutGeneration(Show("a", "Ohne Generation", from: -10, to: 50), sourceID: fx.playlist)
        try fx.insertWithoutGeneration(Show("b", "Altpool", from: -10, to: 50), sourceID: nil)
        let external = try await fx.addSource(sortIndex: 0)
        try await fx.swap(external, [Show("c", "Extern", from: -10, to: 50)])
        let store = await fx.store(gateOpen: true)

        #expect(try await fx.nowTitle(store, "a") == "Ohne Generation")
        #expect(try await fx.nowTitle(store, "b") == "Altpool")
        #expect(try await fx.nowTitle(store, "c") == "Extern")
        let read = try await store.nowNextRead(lookup: fx.lookup("a"), sourceID: fx.playlist, at: t0)
        let externalMarker = try #require(try fx.marker(of: external))
        let expected = [
            EPGReadStore(storeID: fx.playlist, access: .ownLegacy(generation: nil)),
            EPGReadStore(storeID: external, access: .strict(generation: externalMarker))
        ]
        #expect(read.version?.stores == expected)
    }

    /// C2: Unter einer externen Quelle wird der Altpool nie sichtbar — auch nicht die generationslosen
    /// Zeilen der Playlist, wenn ihr eigener Bestand ausgeblendet ist.
    @Test func c2TheLegacyPoolIsNeverVisibleUnderAnExternalStore() async throws {
        let fx = try EPGReadOrderFixture()
        try fx.insertWithoutGeneration(Show("x", "Altpool", from: -10, to: 50), sourceID: nil)
        try fx.insertWithoutGeneration(Show("x", "Ohne Generation", from: -10, to: 50), sourceID: fx.playlist)
        let external = try await fx.addSource(sortIndex: 0)
        try await fx.swap(external, [Show("y", "Extern", from: -10, to: 50)])
        try await fx.setProvider(fx.playlist, enabled: false)
        let store = await fx.store(gateOpen: true)

        #expect(try await fx.nowTitle(store, "x") == nil)
        #expect(try await fx.nowTitle(store, "y") == "Extern")
        let lane = try fx.lookup("x")
        let grid = try await store.programmes(
            lookups: [lane], sourceID: fx.playlist, window: fx.window(-60, 120), resolvingAt: t0
        )
        #expect(grid.lanes[lane] == [])
        #expect(grid.channels[lane] == nil)
    }

    /// C16: Die Herkunft `custom` ist keine Einstellung. Nur ein Marker-Altfeld (`epgOverrideSetAt`)
    /// mit eigenen, markierten `custom`-Daten wird für andere Playlists gelesen.
    @Test func c16CustomOriginAloneIsNoGlobalSetting() async throws {
        let fx = try EPGReadOrderFixture()
        let customOnly = try fx.addPlaylist(legacyField: false)
        let settingOnly = try fx.addPlaylist(legacyField: true)
        let both = try fx.addPlaylist(legacyField: true)
        try await fx.swap(customOnly, [Show("p1", "Nur Herkunft", from: -10, to: 50)], origin: .custom)
        try await fx.swap(settingOnly, [Show("p2", "Nur Einstellung", from: -10, to: 50)], origin: .playlistHeader)
        try await fx.swap(both, [Show("p3", "Altfeld", from: -10, to: 50)], origin: .custom)
        let store = await fx.store(gateOpen: true)

        #expect(try await fx.nowTitle(store, "p1") == nil)
        #expect(try await fx.nowTitle(store, "p2") == nil)
        #expect(try await fx.nowTitle(store, "p3") == "Altfeld")
    }

    /// C17: Eine Adresse nur auf dem Apple TV (lokale Nutzlast, kein Marker-Altfeld) bleibt an ihre
    /// Playlist gebunden: Die eigene Playlist liest sie, keine andere.
    @Test func c17AnAppleTVOnlyAddressStaysBoundToItsPlaylist() async throws {
        let fx = try EPGReadOrderFixture()
        let appleTV = try fx.addPlaylist(legacyField: false)
        try await fx.swap(appleTV, [Show("tv", "Nur Apple TV", from: -10, to: 50)], origin: .custom)
        let store = await fx.store(gateOpen: true)

        #expect(try await fx.nowTitle(store, "tv") == nil)
        let own = try await store.nowNext(lookup: fx.lookup("tv"), sourceID: appleTV, at: t0)
        #expect(own.now?.title == "Nur Apple TV")
    }

    /// C23: Mit geschlossenem Freigabeschalter sind Liste, Player, Raster und Logos identisch zu
    /// vorher, auch wenn externe Daten und Änderungszeilen vorliegen. Gegenprobe: offen liest anders.
    @Test func c23GateClosedReadsAreIdenticalWithExternalDataPresent() async throws {
        let fx = try EPGReadOrderFixture()
        try await fx.swap(fx.playlist, feed: EPGReadOrderFixture.feed(
            channels: [EPGIconChannel(id: "a", names: ["Sender A"], icon: "https://logo.example/a.png"),
                       EPGIconChannel(id: "x", names: ["Sender X"], icon: nil)],
            shows: [Show("a", "Eigen", from: -10, to: 50)]
        ))
        let before = try await C23Reads.read(fx, gateOpen: false)

        // Externe Daten aller Arten: Quelle mit Marker, übernommene Playlist, Marker-Altfeld,
        // dazu „Anbieter aus" für A — bei offenem Schalter wäre der eigene Bestand ausgeblendet.
        let external = try await fx.addSource(sortIndex: 0)
        try await fx.swap(external, feed: EPGReadOrderFixture.feed(
            channels: [EPGIconChannel(id: "x", names: ["Sender X"], icon: "https://logo.example/x.png")],
            shows: [Show("a", "Extern A", from: -10, to: 50), Show("x", "Extern X", from: -10, to: 50)]
        ))
        let legacy = try fx.addPlaylist(legacyField: true)
        try await fx.swap(legacy, [Show("x", "Altfeld X", from: -10, to: 50)], origin: .custom)
        let adoptedPlaylist = try fx.addPlaylist(legacyField: true)
        try await fx.swap(adoptedPlaylist, [Show("x", "Stellvertreter X", from: -10, to: 50)], origin: .custom)
        try await fx.adopt(adoptedPlaylist, sortIndex: 1)
        try await fx.setProvider(fx.playlist, enabled: false)

        let after = try await C23Reads.read(fx, gateOpen: false)
        #expect(after == before)

        let open = try await C23Reads.read(fx, gateOpen: true)
        #expect(open != before, "Gegenprobe: Mit offenem Schalter ändern die externen Daten das Bild")
        #expect(open.list["x"] == "Extern X")
    }

    // MARK: - Vorrang je Sender

    /// E2: Ein Bestand, der nur Sendungen in mehr als 24 Stunden hat, gibt den Sender an den nächsten
    /// ab. Liste und Raster wählen denselben Bestand.
    @Test func aStoreWithOnlyFarFutureProgrammesYieldsToTheNextStore() async throws {
        let fx = try EPGReadOrderFixture()
        try await fx.swap(fx.playlist, [Show("a", "Übermorgen", from: 30 * 60, to: 31 * 60)])
        let external = try await fx.addSource(sortIndex: 0)
        try await fx.swap(external, [Show("a", "Läuft extern", from: -10, to: 50)])
        let store = await fx.store(gateOpen: true)

        #expect(try await fx.nowTitle(store, "a") == "Läuft extern")
        let lane = try fx.lookup("a")
        let grid = try await store.programmes(
            lookups: [lane], sourceID: fx.playlist, window: fx.window(-60, 120), resolvingAt: t0
        )
        #expect(grid.lanes[lane]?.map(\.title) == ["Läuft extern"])
        #expect(grid.channels[lane]?.store.storeID == external)
    }

    /// Hat kein Bestand Daten im Sinn von E2, bleibt es beim ersten Treffer — mit einem Bestand also
    /// genau das heutige Ergebnis.
    @Test func withoutDataInAnyStoreTheFirstHitStays() async throws {
        let fx = try EPGReadOrderFixture()
        try await fx.swap(fx.playlist, [Show("a", "In 30 Stunden", from: 30 * 60, to: 31 * 60)])
        let external = try await fx.addSource(sortIndex: 0)
        try await fx.swap(external, [Show("a", "In 40 Stunden", from: 40 * 60, to: 41 * 60)])
        let store = await fx.store(gateOpen: true)

        let result = try await store.nowNext(lookup: fx.lookup("a"), sourceID: fx.playlist, at: t0)
        #expect(result.next?.title == "In 30 Stunden")
        let lane = try fx.lookup("a")
        let grid = try await store.programmes(
            lookups: [lane], sourceID: fx.playlist, window: fx.window(-60, 120), resolvingAt: t0
        )
        #expect(grid.channels[lane]?.store.storeID == fx.playlist)
    }

    /// Raster: Ein Sender zeigt über das ganze Fenster genau eine Quelle — Phase 1 nimmt den Bestand
    /// mit Laufendem, die vergangene Sendung des eigenen Bestands mischt sich nicht dazu.
    @Test func theGridShowsExactlyOneStorePerChannel() async throws {
        let fx = try EPGReadOrderFixture()
        try await fx.swap(fx.playlist, [Show("a", "Eigen vorbei", from: -120, to: -60)])
        let external = try await fx.addSource(sortIndex: 0)
        try await fx.swap(external, [
            Show("a", "Extern läuft", from: -10, to: 50), Show("a", "Extern danach", from: 50, to: 110)
        ])
        let store = await fx.store(gateOpen: true)
        let lane = try fx.lookup("a")
        let grid = try await store.programmes(
            lookups: [lane], sourceID: fx.playlist, window: fx.window(-180, 180), resolvingAt: t0
        )
        #expect(grid.lanes[lane]?.map(\.title) == ["Extern läuft", "Extern danach"])
        #expect(grid.channels[lane]?.store.storeID == external)
    }

    /// Raster Phase 2: Läuft nirgends etwas, gewinnt der erste Bestand mit Sendungen im Fenster.
    @Test func gridPhaseTwoTakesTheFirstStoreWithProgrammesInTheWindow() async throws {
        let fx = try EPGReadOrderFixture()
        try await fx.swap(fx.playlist, [Show("a", "Eigen vorbei", from: -120, to: -60)])
        let external = try await fx.addSource(sortIndex: 0)
        try await fx.swap(external, [Show("a", "Extern vorbei", from: -90, to: -30)])
        let store = await fx.store(gateOpen: true)
        let lane = try fx.lookup("a")
        let grid = try await store.programmes(
            lookups: [lane], sourceID: fx.playlist, window: fx.window(-180, 180), resolvingAt: t0
        )
        #expect(grid.lanes[lane]?.map(\.title) == ["Eigen vorbei"])
        #expect(grid.channels[lane]?.store.storeID == fx.playlist)
    }

    /// `ResolvedChannel` trägt den Bestand: Die Beschreibung kommt aus derselben Quelle wie die Spur,
    /// auch wenn der eigene Bestand dieselbe Sendung mit anderem Text hat.
    @Test func theDescriptionComesFromTheStoreOfTheLane() async throws {
        let fx = try EPGReadOrderFixture()
        let same = Show("a", "Gleich", from: 30 * 60, to: 31 * 60, desc: "eigen")
        try await fx.swap(fx.playlist, [same])
        let external = try await fx.addSource(sortIndex: 0)
        try await fx.swap(external, [
            Show("a", "Läuft", from: -10, to: 50, desc: "extern läuft"),
            Show("a", "Gleich", from: 30 * 60, to: 31 * 60, desc: "extern")
        ])
        let store = await fx.store(gateOpen: true)
        let lane = try fx.lookup("a")
        let grid = try await store.programmes(
            lookups: [lane], sourceID: fx.playlist, window: fx.window(-60, 32 * 60), resolvingAt: t0
        )
        let channel = try #require(grid.channels[lane])
        let programme = try #require(grid.lanes[lane]?.first { $0.title == "Gleich" })
        let text = try await store.programmeDescription(channel: channel, programme: programme, sourceID: fx.playlist)
        #expect(text == "extern")
    }

    /// Das Archiv liest nur den eigenen Bestand — eine externe Quelle ändert das Angebot nie (§13).
    @Test func theArchiveReadsOnlyTheOwnStore() async throws {
        let fx = try EPGReadOrderFixture()
        let external = try await fx.addSource(sortIndex: 0)
        try await fx.swap(external, [Show("a", "Extern", from: -10, to: 50)])
        let store = await fx.store(gateOpen: true)
        let lookup = try fx.lookup("a")

        #expect(try await store.ownStoreNowNext(lookup: lookup, sourceID: fx.playlist, at: t0).now == nil)
        #expect(try await store.nowNext(lookup: lookup, sourceID: fx.playlist, at: t0).now?.title == "Extern")
    }

    /// „Hat Programmdaten" sieht bei offenem Schalter auch externe Bestände, geschlossen nur den eigenen.
    @Test func programmePresenceFollowsTheReadOrder() async throws {
        let fx = try EPGReadOrderFixture()
        let external = try await fx.addSource(sortIndex: 0)
        try await fx.swap(external, [Show("a", "Extern", from: -10, to: 50)])

        let open = await fx.store(gateOpen: true)
        let closed = await fx.store(gateOpen: false)
        #expect(try await open.hasVisibleProgrammes(sourceID: fx.playlist))
        #expect(try await closed.hasVisibleProgrammes(sourceID: fx.playlist) == false)
    }

    /// Eine abgeschaltete Quelle bleibt gespeichert, wird aber nicht gelesen (Plan §4.5).
    @Test func aSwitchedOffSourceIsNotRead() async throws {
        let fx = try EPGReadOrderFixture()
        let external = try await fx.addSource(sortIndex: 0)
        try await fx.swap(external, [Show("a", "Extern", from: -10, to: 50)])
        try await fx.setEnabled(external, false)
        let store = await fx.store(gateOpen: true)
        #expect(try await fx.nowTitle(store, "a") == nil)
    }
}

extension EPGReadOrderFixture {
    func window(_ from: Double, _ to: Double) -> Range<Date> { Self.at(from)..<Self.at(to) }
}

/// Was C23 vergleicht: Liste, Player, Raster und Logos der aktiven Playlist — samt Generationen und
/// Lesefassungen, damit „identisch" auch die Rückgabewerte jenseits der Titel umfasst.
private struct C23Reads: Equatable {
    var list: [String: String?] = [:]
    var listVersions: [EPGReadVersion?] = []
    var player: NowNext?
    var gridLanes: [LiveProgrammeLayout.ChannelLookup: [GridProgramme]] = [:]
    var gridChannels: [LiveProgrammeLayout.ChannelLookup: ResolvedChannel] = [:]
    var gridGeneration: UUID??
    var gridVersion: EPGReadVersion?
    var icons: EPGIconRead?

    static func read(_ fx: EPGReadOrderFixture, gateOpen: Bool) async throws -> C23Reads {
        let store = await fx.store(gateOpen: gateOpen)
        var result = C23Reads()
        let ids = ["a", "x"]
        for id in ids {
            let read = try await store.nowNextRead(lookup: fx.lookup(id), sourceID: fx.playlist, at: EPGReadOrderFixture.t0)
            result.list[id] = read.nowNext.now?.title
            result.listVersions.append(read.version)
        }
        result.player = try await store.nowNext(
            lookup: fx.lookup("a"), sourceID: fx.playlist, at: EPGReadOrderFixture.t0, includingDescription: true
        )
        let lanes = try ids.map { try fx.lookup($0) }
        let grid = try await store.programmes(
            lookups: lanes, sourceID: fx.playlist, window: fx.window(-60, 120), resolvingAt: EPGReadOrderFixture.t0
        )
        result.gridLanes = grid.lanes
        result.gridChannels = grid.channels
        result.gridGeneration = .some(grid.generation)
        result.gridVersion = grid.version
        result.icons = try await store.channelIcons(keys: lanes.map { $0.iconKey(sourceID: fx.playlist) })
        return result
    }
}

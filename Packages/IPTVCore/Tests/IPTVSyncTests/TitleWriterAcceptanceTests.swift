import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P3, Schreiber-Abnahme (Plan §21.7, §21.9): Jeder **heutige** Schreiber läuft mit leeren und
/// mit vorbelegten Zeilen, bei geschlossenem **und** geöffnetem Gate. Danach sind die fünf
/// Titel-Felder neuer Zeilen leer und die Felder bestehender Zeilen unverändert — kein Schreiber
/// außer dem Trichter (`SyncedTitleFields`) berührt sie. Bei geöffnetem Gate ist das der härtere
/// Beleg: Der Schreiber hätte die Felder füllen können und tut es nicht.
///
/// Zugeordnet nach dem Alphabet aus §21.3 F: W1 Tick, W2 Folge 95 %, W3 Film 95 %, W4/W5 Ende-Ereignis,
/// W6 `reactivate`, W7 `setHiddenFromContinueWatching`, W11 `toggle`/`toggleSeries`, W14 Favoriten-
/// Migration, W16 `remember`, W17 Quellenlöschung, W18 Reset unter dem globalen Schutz.
@Suite struct TitleWriterAcceptanceTests {
    struct Variant: Sendable, CustomTestStringConvertible {
        let gateOpen: Bool
        let prefilled: Bool
        var testDescription: String { "Gate \(gateOpen ? "offen" : "zu"), Zeilen \(prefilled ? "vorbelegt" : "leer")" }
    }

    static let variants = [
        Variant(gateOpen: false, prefilled: false), Variant(gateOpen: false, prefilled: true),
        Variant(gateOpen: true, prefilled: false), Variant(gateOpen: true, prefilled: true)
    ]

    /// Die fünf Felder einer Zeile (Identität über `id`).
    struct Fields: Equatable {
        var key: String?
        var season: Int?
        var episode: Int?
        var parent: String?
        static let empty = Fields(key: nil, season: nil, episode: nil, parent: nil)
    }

    struct State {
        var progress: [UUID: Fields] = [:]
        var favorites: [UUID: String?] = [:]
    }

    private func state(_ world: TitleWorld) throws -> State {
        var result = State()
        for row in try world.progressRows() {
            result.progress[row.id] = Fields(
                key: row.titleKey, season: row.seasonNumber, episode: row.episodeNumber, parent: row.parentSeriesStreamID
            )
        }
        for row in try world.favoriteRows() { result.favorites[row.id] = row.titleKey }
        return result
    }

    /// Bestehende Zeilen behalten ihre Felder, neue Zeilen tragen keine.
    private func expectUntouched(_ before: State, _ after: State, _ what: String) {
        for (id, fields) in after.progress {
            #expect(fields == (before.progress[id] ?? .empty), "\(what): Fortschrittszeile \(id)")
        }
        for (id, key) in after.favorites {
            #expect(key == (before.favorites[id] ?? nil), "\(what): Favorit \(id)")
        }
    }

    /// Bühne: eine Folge, ein Film, ein Film-Favorit und ein Serien-Favorit der Quelle.
    private func stage(_ variant: Variant) throws -> TitleWorld {
        let world = try TitleWorld()
        let key = variant.prefilled ? world.key : nil
        try world.progress("10", kind: .series, key: key, season: variant.prefilled ? 1 : nil,
                           episode: variant.prefilled ? 2 : nil, parent: variant.prefilled ? "P1" : nil)
        try world.progress("11", kind: .vod, key: key)
        try world.favorite("20", kind: .vod, key: key)
        try world.favorite("", kind: .series, key: key, seriesKey: "s", group: "G")
        return world
    }

    private func run(
        _ variant: Variant, _ what: String, _ body: (TitleWorld) async throws -> Void
    ) async throws {
        let world = try stage(variant)
        let before = try state(world)
        try await TitleGroupingReleaseGate.$testOverride.withValue(variant.gateOpen) { try await body(world) }
        let after = try state(world)
        expectUntouched(before, after, what)
        if variant.prefilled == false {
            #expect(after.progress.values.allSatisfy { $0 == .empty } && after.favorites.values.allSatisfy { $0 == nil })
        }
    }

    // MARK: - W1 bis W7: Fortschritt

    @Test(arguments: variants) func w1TickUnterNeunzigfuenfProzent(_ variant: Variant) async throws {
        try await run(variant, "W1") { world in
            let repository = world.progressRepository()
            try await repository.record(streamID: "10", sourceID: world.source, kind: .series, position: 100, duration: 6000)
            try await repository.record(streamID: "99", sourceID: world.source, kind: .vod, position: 100, duration: 6000)
        }
    }

    @Test(arguments: variants) func w2FolgeBeiNeunzigfuenfProzent(_ variant: Variant) async throws {
        try await run(variant, "W2") { world in
            let repository = world.progressRepository()
            try await repository.record(streamID: "10", sourceID: world.source, kind: .series, position: 5900, duration: 6000)
            try await repository.record(streamID: "98", sourceID: world.source, kind: .series, position: 5900, duration: 6000)
        }
    }

    @Test(arguments: variants) func w3FilmBeiNeunzigfuenfProzentLoeschtNurDenEigenenStand(_ variant: Variant) async throws {
        try await run(variant, "W3") { world in
            try await world.progressRepository().record(
                streamID: "11", sourceID: world.source, kind: .vod, position: 5900, duration: 6000
            )
            let ids = try world.progressIDs()
            #expect(ids == ["10"], "der Film-Stand ist weg, die Folge bleibt")
        }
    }

    @Test(arguments: variants) func w4W5EndeEreignisFolgeUndFilm(_ variant: Variant) async throws {
        try await run(variant, "W4/W5") { world in
            let repository = world.progressRepository()
            try await repository.markFinished(streamID: "10", sourceID: world.source, kind: .series)
            try await repository.markFinished(streamID: "97", sourceID: world.source, kind: .series)
            try await repository.markFinished(streamID: "11", sourceID: world.source, kind: .vod)
        }
    }

    @Test(arguments: variants) func w6Reactivate(_ variant: Variant) async throws {
        try await run(variant, "W6") { world in
            let repository = world.progressRepository()
            try await repository.markFinished(streamID: "10", sourceID: world.source, kind: .series)
            try await repository.reactivate(streamID: "10", sourceID: world.source, kind: .series)
            try await repository.reactivate(streamID: "unbekannt", sourceID: world.source, kind: .series)
        }
    }

    @Test(arguments: variants) func w7AusWeiterschauenEntfernen(_ variant: Variant) async throws {
        try await run(variant, "W7") { world in
            let repository = world.progressRepository()
            try await repository.setHiddenFromContinueWatching(streamID: "10", sourceID: world.source, kind: .series)
            try await repository.setHiddenFromContinueWatching(streamID: "unbekannt", sourceID: world.source, kind: .series)
        }
    }

    // MARK: - W11, W14: Favoriten

    @Test(arguments: variants) func w11ToggleUndToggleSeries(_ variant: Variant) async throws {
        try await run(variant, "W11") { world in
            let repository = world.favoriteRepository()
            _ = try await repository.toggle(channelStreamID: "21", sourceID: world.source, kind: .vod)
            _ = try await repository.toggle(channelStreamID: "20", sourceID: world.source, kind: .vod)
            _ = try await repository.toggleSeries(sourceID: world.source, groupTitle: "G2", seriesKey: "neu")
            _ = try await repository.toggleSeries(sourceID: world.source, groupTitle: "G", seriesKey: "s")
        }
    }

    /// W14, Zweig „migrieren“: Der tatsächlich migrierte Alt-Favorit liegt
    /// **vor** der Vorher-Aufnahme, leer oder vorbelegt. Genau eine Mutation, dieselbe Zeilen-ID, die
    /// Titelkennung bleibt unverändert.
    @Test(arguments: variants) func w14aFavoritenMigrationMigriertDenVorbelegtenMigranden(_ variant: Variant) async throws {
        let world = try stage(variant)
        try world.channel("e1", kind: .series, group: "SERIE", seriesKey: "alt")
        let migrand = try world.favorite("e1", kind: .series, key: variant.prefilled ? world.key : nil)
        let before = try state(world)
        let repository = world.favoriteRepository()
        let migrated = try await TitleGroupingReleaseGate.$testOverride.withValue(variant.gateOpen) {
            try await repository.migrateLegacyEpisodeFavorites(sourceID: world.source)
        }
        #expect(migrated == 1)
        let row = try #require(try world.favoriteRows().first { $0.id == migrand })
        #expect(row.seriesKey == "alt" && row.migratedFromStreamID == "e1")
        #expect(row.titleKey == (variant.prefilled ? world.key : nil))
        expectUntouched(before, try state(world), "W14a")
    }

    /// W14, Zweig „nachziehen“: Ein bereits migrierter Favorit, dessen Katalogidentität sich geändert
    /// hat, wird umgeschrieben — genau eine Mutation, dieselbe Zeilen-ID, Titelkennung unverändert.
    @Test(arguments: variants) func w14bFavoritenNachziehenSchreibtUmUndLaesstDieKennung(_ variant: Variant) async throws {
        let world = try stage(variant)
        // Heutige Katalogidentität der Folge: Serie „neu“; gespeichert ist noch „alt“.
        try world.channel("e1", kind: .series, group: "SERIE", seriesKey: "neu")
        let migratedID = try world.favorite(
            "", kind: .series, key: variant.prefilled ? world.key : nil, seriesKey: "alt", group: "SERIE"
        )
        let context = ModelContext(world.container)
        let stored = try #require(try context.fetch(FetchDescriptor<FavoriteChannel>()).first { $0.id == migratedID })
        stored.migratedFromStreamID = "e1"
        try context.save()
        let before = try state(world)
        let repository = world.favoriteRepository()
        let refreshed = try await TitleGroupingReleaseGate.$testOverride.withValue(variant.gateOpen) {
            try await repository.refreshMigratedSeriesFavorites(sourceID: world.source)
        }
        #expect(refreshed == 1)
        let row = try #require(try world.favoriteRows().first { $0.id == migratedID })
        #expect(row.seriesKey == "neu")
        #expect(row.titleKey == (variant.prefilled ? world.key : nil))
        expectUntouched(before, try state(world), "W14b")
    }

    // MARK: - W16: gemerkte Fassung

    @Test(arguments: variants) func w16RememberBeruehrtKeineSyncFelder(_ variant: Variant) async throws {
        try await run(variant, "W16") { world in
            let store = TitleVersionChoiceStore.make(modelContainer: world.container)
            // B-908 P4e-1 (M2): Der Schreiber läuft unter dem Lese-Tor, nicht unter dem Build-Gate dieser Varianten.
            try await TitleGroupingReadGate.$testOverride.withValue(true) {
                try await store.remember(scope: world.scope, anchor: .stream("11"), chosenAt: Date(timeIntervalSince1970: 5))
            }
            #expect(try await store.choice(scope: world.scope)?.anchor == .stream("11"))
        }
    }

    // MARK: - W17: Quellenlöschung (Quellentor)

    @Test(arguments: variants) func w17QuellenLoeschungRaeumtNurDieEigeneQuelleUndLaesstFremdeFelderStehen(_ variant: Variant) async throws {
        let world = try stage(variant)
        let other = UUID()
        let context = ModelContext(world.container)
        let sourceRow = Source(kind: .m3uURL, displayName: "Andere")
        sourceRow.id = other
        context.insert(sourceRow)
        let foreign = WatchProgress(streamID: "77", sourceID: other, kind: .series, positionSeconds: 5)
        TitleWorld.prefill(foreign, key: "t:fremd", season: 3, episode: 4, parent: "PX")
        context.insert(foreign)
        let foreignFavorite = FavoriteChannel(channelStreamID: "78", sourceID: other, kind: .vod)
        TitleWorld.prefill(foreignFavorite, key: "t:fremd")
        context.insert(foreignFavorite)
        try context.save()

        try await TitleGroupingReleaseGate.$testOverride.withValue(variant.gateOpen) {
            _ = try await SourceRepository.make(modelContainer: world.container).delete(id: world.source)
        }
        let after = try state(world)
        #expect(after.progress.keys.sorted { $0.uuidString < $1.uuidString } == [foreign.id])
        #expect(after.progress[foreign.id] == Fields(key: "t:fremd", season: 3, episode: 4, parent: "PX"))
        #expect(after.favorites.keys.sorted { $0.uuidString < $1.uuidString } == [foreignFavorite.id])
        #expect(after.favorites[foreignFavorite.id] == "t:fremd")
    }

    // MARK: - W18: Reset unter dem globalen Schutz

    @Test(arguments: variants) func w18ResetUnterGlobalemSchutz(_ variant: Variant) async throws {
        let world = try stage(variant)
        let before = try state(world)
        let gate = ActivityQuiesce()
        gate.engage()
        try await TitleGroupingReleaseGate.$testOverride.withValue(variant.gateOpen) {
            try await ActivityQuiesce.$current.withValue(gate) {
                // Der Schutz lehnt die heutigen Schreiber ab, bevor der Reset löscht: nichts landet.
                await #expect(throws: ActivityQuiesced.self) {
                    try await world.progressRepository().record(
                        streamID: "10", sourceID: world.source, kind: .series, position: 1, duration: 6000
                    )
                }
                await #expect(throws: ActivityQuiesced.self) {
                    _ = try await world.favoriteRepository().toggle(channelStreamID: "55", sourceID: world.source, kind: .vod)
                }
                expectUntouched(before, try state(world), "W18 vor dem Löschen")
                let reset = ModelContext(world.container)
                try AppResetSyncedCoverage.deleteAll(in: reset, pageSize: 50, maxPages: 10, save: { try reset.save() })
            }
        }
        let after = try state(world)
        #expect(after.progress.isEmpty && after.favorites.isEmpty, "der Reset räumt vorbelegte wie leere Zeilen")
    }

    // MARK: - Der Trichter selbst

    @Test func derTrichterFuelltDieBuehnenzeilenNurBeiOffenemGateUndNurLeeres() throws {
        let world = try TitleWorld()
        try world.progress("10", kind: .series)
        try world.favorite("20", kind: .vod)
        let context = ModelContext(world.container)
        let progress = try #require(try context.fetch(FetchDescriptor<WatchProgress>()).first)
        let favorite = try #require(try context.fetch(FetchDescriptor<FavoriteChannel>()).first)
        TitleGroupingReleaseGate.$testOverride.withValue(false) {
            #expect(!SyncedTitleFields.fill(progress, titleKey: "t:1", seasonNumber: 1, episodeNumber: 2, parentSeriesStreamID: "P"))
            #expect(!SyncedTitleFields.fill(favorite, titleKey: "t:1"))
        }
        TitleGroupingReleaseGate.$testOverride.withValue(true) {
            #expect(SyncedTitleFields.fill(progress, titleKey: "t:1", seasonNumber: 1, episodeNumber: 2, parentSeriesStreamID: "P"))
            #expect(SyncedTitleFields.fill(favorite, titleKey: "t:1"))
            #expect(!SyncedTitleFields.fill(progress, titleKey: "t:2", seasonNumber: 5, episodeNumber: 6, parentSeriesStreamID: "Q"))
        }
        try context.save()
        let fresh = ModelContext(world.container)
        #expect(try fresh.fetch(FetchDescriptor<WatchProgress>()).first?.titleKey == "t:1")
        #expect(try fresh.fetch(FetchDescriptor<FavoriteChannel>()).first?.titleKey == "t:1")
    }
}

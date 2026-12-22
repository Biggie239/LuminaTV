#if DEBUG
import Testing
import Foundation
import SwiftData
@testable import IPTVModels
@testable import IPTVSync

/// B-908 P7-3a-2 (Plan §31.8, NS-L1, NS-L2; Grenze G-5): **Charakterisierung.** Das Nachstempeln ist sperrblind und ändert
/// kein Sperr-Urteil: Ob eine gestempelte Zeile zählt, entscheiden weiter die Leser über **freie** Anker. Rot würden diese
/// Tests nur durch einen Leserfehler (der Leser zeigt einen Stand oder eine Zeile einer gesperrten Fassung), nicht durch das
/// Nachstempeln; kommt es dazu, ist es ein Befund am Leser und wird gemeldet, nicht hier behoben. Alle Namen sind erfunden.
extension WatchProgressTitleStamp {
    @Suite("Nachstempeln: Sperre bleibt Sache der Leser (B-908 P7-3a-2)") struct NachstempelnSperre: NachstempelBed {
        private static let mode = TitleListMode(isGrouping: true, gate: .init(isOpen: true, generation: 0))

        /// Zwei Fassungen desselben Titels: „A“ frei, „B“ in der gesperrten Gruppe; beide ohne Kennung am Nutzerstand.
        private func twoVersions() throws -> TitleWorld {
            let world = try TitleWorld()
            try world.channel("A", group: "Frei")
            try world.channel("B", group: "Gesperrt")
            return world
        }

        private func standOfA(_ world: TitleWorld, locks: ContentLockSnapshot) async throws -> TitleStandReading {
            let repository = ChannelCacheRepository.make(modelContainer: world.container)
            let entry = TitleEntryRef.film(sourceID: world.source, streamID: "A")
            return try await TitleGroupingReadGate.$testOverride.withValue(true) {
                try await repository.titleStand(entry: entry, locks: locks, userEnabled: true)
            }
        }

        private func identities(_ world: TitleWorld, storedKeys: [String: String?], locks: ContentLockSnapshot) throws -> Set<String> {
            let context = ModelContext(world.container)
            let rows = ["A", "B"].map { TitleListAnchors.Row(streamID: $0, storedTitleKey: storedKeys[$0] ?? nil) }
            let reading = try TitleListAnchors.channels(
                in: context, rows: rows, sourceID: world.source, kind: .vod, locks: locks, mode: Self.mode,
                listing: .rowsAreListed
            )
            return Set(reading.identities.keys)
        }

        // MARK: - NS-L1: Fortschritt

        @Test func nsL1GestempelterStandDerGesperrtenFassungBleibtUnsichtbarUndKehrtMitDerFreigabeZurueck() async throws {
            let world = try twoVersions()
            try world.progress("A", position: 100, updated: 0)
            try world.progress("B", position: 3000, updated: 9)
            let locked = world.locked(["Gesperrt"])

            let ownBefore = try await standOfA(world, locks: locked)
            let identitiesBefore = try identities(world, storedKeys: [:], locks: locked)
            #expect(ownBefore == .own)
            #expect(identitiesBefore == ["A"])

            let report = try await stamp(world)
            #expect(report.progressStamped == 2, "sperrblind: auch die Zeile der gesperrten Fassung bekommt ihre Kennung")
            #expect(try key(world, progress: "B") == world.key)

            #expect(try await standOfA(world, locks: locked) == ownBefore, "unter Sperre zeigt titleStand den Stand nicht")
            #expect(
                try identities(world, storedKeys: ["A": world.key, "B": world.key], locks: locked) == identitiesBefore,
                "Weiterschauen-Faltung: gezählt wird nur der freie Anker, die Kennung der Zeile ändert nichts"
            )

            let open = try await standOfA(world, locks: .off)
            if case .foreign(let snapshot) = open.title { #expect(snapshot.streamID == "B") } else {
                Issue.record("nach dem Entsperren muss der Stand der Fassung B erscheinen")
            }
            #expect(try identities(world, storedKeys: ["A": world.key, "B": world.key], locks: .off) == ["A", "B"])
        }

        // MARK: - NS-L2: Favorit (Titel-Stern)

        @Test func nsL2GestempelterFavoritDerGesperrtenFassungBleibtUnsichtbarUndKehrtMitDerFreigabeZurueck() async throws {
            let world = try twoVersions()
            let free = try world.favorite("A", added: 1)
            let hidden = try world.favorite("B", added: 2)
            let repository = ChannelCacheRepository.make(modelContainer: world.container)
            let locked = world.locked(["Gesperrt"])
            func listing(_ locks: ContentLockSnapshot) async throws -> TitleFavoriteListing.Reading {
                try await repository.favoriteTitleListing(kind: .vod, sourceID: world.source, locks: locks, mode: Self.mode)
            }

            let before = try await listing(locked)
            #expect(before.entries.flatMap(\.memberIDs) == [free])

            let report = try await stamp(world)
            #expect(report.favoritesStamped == 2, "sperrblind: auch der Favorit der gesperrten Fassung bekommt seine Kennung")
            #expect(try key(world, favorite: "B") == world.key)

            let after = try await listing(locked)
            #expect(after.entries.flatMap(\.memberIDs) == [free], "unter Sperre zählt nur das freie Mitglied")
            #expect(after.entries.count == before.entries.count)

            let open = try await listing(.off)
            #expect(open.entries.count == 1, "nach dem Entsperren ein Titel")
            #expect(Set(open.entries.flatMap(\.memberIDs)) == [free, hidden])
        }

        // MARK: - M3U (NS-L1, NS-L2 für die neu gestempelten M3U-Zeilen)

        /// Zwei Verzeichnisidentitäten desselben Titels: „s-a“ (Gruppe „Frei“) und „s-x“ (Gruppe „Gesperrt“), je mit einer Folge.
        private func twoSeries() throws -> TitleWorld {
            let world = try TitleWorld()
            for (id, series, group) in [("m-a1", "s-a", "Frei"), ("m-x1", "s-x", "Gesperrt")] {
                try world.directory(seriesKey: series, group: group)
                try world.channel(id, kind: .series, group: group, key: "", seriesKey: series, season: 1, episode: 1)
            }
            return world
        }

        private func episodeStand(_ world: TitleWorld, locks: ContentLockSnapshot) async throws -> TitleEpisodeStandReading {
            let repository = ChannelCacheRepository.make(modelContainer: world.container)
            let entry = TitleEntryRef.directory(SeriesDirectoryRef(sourceID: world.source, groupTitle: "Frei", seriesKey: "s-a"))
            return try await TitleGroupingReadGate.$testOverride.withValue(true) {
                try await repository.titleEpisodeStands(
                    entry: entry, directoryTitleKey: world.key, ownEpisodeStreamIDs: ["m-a1"], locks: locks, userEnabled: true
                )
            }
        }

        @Test func nsL1M3UGestempelteFolgeDerGesperrtenFassungBleibtUnsichtbarUndKehrtMitDerFreigabeZurueck() async throws {
            let world = try twoSeries()
            try world.progress("m-a1", kind: .series, position: 100, updated: 0)
            try world.progress("m-x1", kind: .series, position: 900, updated: 9)
            let locked = world.locked(["Gesperrt"], kind: .series)

            let lockedBefore = try await episodeStand(world, locks: locked)
            #expect(lockedBefore.foreign.isEmpty)

            let report = try await stamp(world)
            #expect(report.progressStamped == 2, "sperrblind: auch die Folge der gesperrten Fassung bekommt Kennung und Paar")
            let row = try #require(try world.progressRows().first { $0.streamID == "m-x1" })
            #expect(row.titleKey == world.key && row.seasonNumber == 1 && row.episodeNumber == 1, "der Stempel steht an der Zeile")

            #expect(try await episodeStand(world, locks: locked) == lockedBefore, "unter Sperre zeigt der Folgenleser den Stand nicht")
            let open = try await episodeStand(world, locks: .off)
            #expect(open.foreign.values.map(\.streamID) == ["m-x1"], "nach dem Entsperren erscheint die zweite Fassung")
        }

        @Test func nsL2M3UGestempelterSerienFavoritDerGesperrtenFassungBleibtUnsichtbarUndKehrtMitDerFreigabeZurueck() async throws {
            let world = try twoSeries()
            let free = try world.favorite("", kind: .series, added: 1, seriesKey: "s-a", group: "Frei")
            let hidden = try world.favorite("", kind: .series, added: 2, seriesKey: "s-x", group: "Gesperrt")
            let repository = ChannelCacheRepository.make(modelContainer: world.container)
            let locked = world.locked(["Gesperrt"], kind: .series)
            func listing(_ locks: ContentLockSnapshot) async throws -> TitleFavoriteListing.Reading {
                try await repository.favoriteTitleListing(kind: .series, sourceID: world.source, locks: locks, mode: Self.mode)
            }

            let before = try await listing(locked)
            #expect(before.entries.flatMap(\.memberIDs) == [free])

            let report = try await stamp(world)
            #expect(report.favoritesStamped == 2, "sperrblind: auch der Serien-Favorit der gesperrten Fassung")
            #expect(try world.favoriteRows().allSatisfy { $0.titleKey == world.key }, "der Stempel steht an den Zeilen")

            let after = try await listing(locked)
            #expect(after.entries.flatMap(\.memberIDs) == [free], "unter Sperre zählt nur das freie Mitglied")
            let open = try await listing(.off)
            #expect(open.entries.count == 1, "nach dem Entsperren ein Titel")
            #expect(Set(open.entries.flatMap(\.memberIDs)) == [free, hidden])
        }
    }
}
#endif

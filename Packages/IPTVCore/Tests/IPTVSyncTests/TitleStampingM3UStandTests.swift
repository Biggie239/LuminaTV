#if DEBUG
import Testing
import Foundation
import SwiftData
@testable import IPTVModels
@testable import IPTVSync

/// B-908 P7-3a-2 (Neuaufsatz auf Katalogklammer und Revision): Die M3U-Klassen schreiben nur, wenn die Katalog-Revision
/// seit den Belegen (vor den Toren gelesen) unverändert ist, und nehmen die Klammer per Sofortversuch. Ein Katalogschreiber
/// zwischen Beleg und Klammer (auch unter gleicher Generation, wie die Serien-Heilung) macht daraus `.catalog`, ein fremder
/// Halter `.busy`. Der Wechsel passiert nach dem ersten Beleg, im Beleg des zweiten Kandidaten; erwartet wird nichts
/// Geschriebenes. Alle Namen und Kennungen sind erfunden.
extension WatchProgressTitleStamp {
    @Suite("Nachstempeln: Belegstand der M3U-Klassen (B-908 P7-3a-2)") struct NachstempelnM3UStand: NachstempelBed {
        /// Zwei Kandidaten „a“ und „b“ als M3U-Folge oder als M3U-Serien-Favorit (je mit eigener Verzeichniszeile).
        func m3uWorld(favorite: Bool) throws -> TitleWorld {
            let world = try TitleWorld()
            for (index, id) in ["a", "b"].enumerated() {
                try world.directory(seriesKey: "s-\(id)", group: "Frei")
                if favorite {
                    try world.favorite("", kind: .series, added: Double(10 - index), seriesKey: "s-\(id)", group: "Frei")
                } else {
                    try world.channel(id, kind: .series, group: "Frei", key: "", seriesKey: "s-\(id)", season: 1, episode: 1)
                    try world.progress(id, kind: .series, updated: Double(10 - index))
                }
            }
            return world
        }

        func keys(_ world: TitleWorld, favorite: Bool) throws -> [String?] {
            favorite ? try world.favoriteRows().map(\.titleKey) : try world.progressRows().map(\.titleKey)
        }

        /// Ein Katalogschreiber (Beginn und Ende, wie die Serien-Heilung): Generation und Stempel bleiben, die Revision steigt.
        static func heal(_ source: UUID) {
            CatalogRevision.shared.bump(sourceID: source)
            CatalogRevision.shared.bump(sourceID: source)
        }

        /// Beim zweiten Beleg läuft ein Katalogschreiber: Der erste Beleg ist schon gelesen, der Stapel noch nicht gespeichert.
        func stampHealingAtSecondProof(_ world: TitleWorld) async throws -> TitleStamping.Report {
            let calls = DeckReadCounter()
            let source = world.source
            return try await stamp(world) { probe, _ in
                probe.afterAnchor = {
                    calls.hit()
                    if calls.value == 2 { Self.heal(source) }
                }
            }
        }

        @Test(arguments: [false, true])
        func eineHeilungUnterGleicherGenerationNachDemErstenBelegSchreibtNichts(favorite: Bool) async throws {
            let world = try m3uWorld(favorite: favorite)
            let report = try await stampHealingAtSecondProof(world)
            #expect(report.ended == .catalog, "favorit: \(favorite)")
            #expect(try keys(world, favorite: favorite) == [nil, nil], "der Beleg von A stammt aus dem Stand vor der Heilung")
        }

        @Test(arguments: [false, true])
        func ohneSchreiberSchreibenBeideM3UKlassenDieKennungUndZaehlenDieRevisionNicht(favorite: Bool) async throws {
            let world = try m3uWorld(favorite: favorite)
            let start = CatalogRevision.shared.value(sourceID: world.source)
            let report = try await stamp(world)
            #expect(report.ended == nil)
            #expect(try keys(world, favorite: favorite) == [world.key, world.key], "Kontrolllauf")
            #expect(CatalogRevision.shared.value(sourceID: world.source) == start, "der Stempler zählt nicht")
        }

        // MARK: - Xtream-Serie als Favorit (Beleg im Tor, Revision an der Schreibstelle)

        @Test func eineHeilungNachDemErstenBelegSchreibtDenXtreamSerienFavoritenNicht() async throws {
            let world = try TitleWorld(kind: .xtream)
            for (index, id) in ["a", "b"].enumerated() {
                try world.channel(id, kind: .series)
                try world.favorite(id, kind: .series, added: Double(10 - index))
            }
            let report = try await stampHealingAtSecondProof(world)
            #expect(report.ended == .catalog)
            #expect(try keys(world, favorite: true) == [nil, nil])
        }

        // MARK: - Fremder Halter: Sofortversuch, kein Warten

        @Test(arguments: [false, true])
        func einFremderHalterNachDemBelegEndetDenM3ULaufMitBusyOhneZuWarten(favorite: Bool) async throws {
            let world = try m3uWorld(favorite: favorite)
            let (release, entered, source) = (TestSignal(), DispatchSemaphore(value: 0), world.source)
            let holder = NachstempelLog<Task<Void, Error>>()
            let run = Task {
                try await self.stamp(world) { probe, _ in
                    probe.afterAnchor = {
                        guard holder.values.isEmpty else { return }
                        holder.add(Task {
                            try await SourceWriteGate.withExclusiveAccess(sourceID: source) {
                                entered.signal()
                                await release.wait()
                            }
                        })
                        _ = entered.wait(timeout: .now() + 2)
                    }
                }
            }
            // Gedeckelt in Zeit: Wartete der Lauf auf das Tor, gewinnt der Zeitgeber.
            let outcome = await withTaskGroup(of: (zeit: Bool, bericht: TitleStamping.Report?).self) { group in
                group.addTask { (false, try? await run.value) }
                group.addTask { try? await Task.sleep(for: .seconds(8)); return (true, nil) }
                let first = await group.next() ?? (true, nil)
                if first.zeit { run.cancel() }
                await release.open()
                group.cancelAll()
                return first
            }
            try await holder.values.first?.value
            #expect(!outcome.zeit, "der Lauf kam zurück, ohne auf das Tor zu warten")
            #expect(outcome.bericht?.ended == .busy)
            #expect(try keys(world, favorite: favorite) == [nil, nil])
        }

        // MARK: - Belegvertrag (direkt, Einzelbeleg und Momentaufnahme)

        /// Die Momentaufnahmen, wie der Lauf sie vor den Toren liest.
        private func snapshots(
            _ world: TitleWorld, streamID: String
        ) throws -> (TitleProof.StampDirectory, TitleProof.EpisodeCatalog) {
            let context = ModelContext(world.container)
            let directory = try #require(try TitleProof.readDirectory(sourceID: world.source, in: context))
            let catalog = try TitleProof.EpisodeCatalog(
                generation: directory.generation, catalogRevision: directory.catalogRevision, sourceID: world.source,
                streamIDs: [streamID], in: context
            )
            return (directory, catalog)
        }

        @Test(arguments: ["", "t:603"])
        func dieVerzeichniskennungBestimmtDenBelegAufAllenWegenGleichUndLeerBelegtNichts(key: String) throws {
            let world = try TitleWorld()
            try world.channel("e1", kind: .series, group: "Frei", key: "", seriesKey: "serie", season: 2, episode: 3)
            try world.directory(seriesKey: "serie", group: "Frei", key: key)
            let context = ModelContext(world.container)
            let (directory, catalog) = try snapshots(world, streamID: "e1")
            let expected: String? = key.isEmpty ? nil : key
            #expect(try TitleProof.m3uEpisode(sourceID: world.source, streamID: "e1", expected: nil, in: context)?.titleKey == expected)
            #expect(TitleProof.m3uEpisodeKey(streamID: "e1", catalog: catalog, directory: directory)?.titleKey == expected)
            #expect(TitleProof.m3uSeriesDirectoryKey(directory: directory, seriesKey: "serie", group: "Frei") == expected)
        }

        @Test func einVerzeichnisUndKatalogAusVerschiedenerRevisionBelegenNichts() throws {
            let world = try TitleWorld()
            try world.channel("e1", kind: .series, group: "Frei", key: "", seriesKey: "serie", season: 2, episode: 3)
            try world.directory(seriesKey: "serie", group: "Frei")
            let context = ModelContext(world.container)
            let (directory, _) = try snapshots(world, streamID: "e1")
            let other = try TitleProof.EpisodeCatalog(
                generation: directory.generation, catalogRevision: directory.catalogRevision + 2, sourceID: world.source,
                streamIDs: ["e1"], in: context
            )
            #expect(TitleProof.m3uEpisodeKey(streamID: "e1", catalog: other, directory: directory) == nil)
        }
    }
}
#endif

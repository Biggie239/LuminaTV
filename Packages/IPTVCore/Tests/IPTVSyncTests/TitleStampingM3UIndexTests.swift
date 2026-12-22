#if DEBUG
import Testing
import Foundation
import SwiftData
@testable import IPTVModels
@testable import IPTVSync

/// B-908 P7-3a-2: Leseumfang der Favoritenabfrage, das Verzeichnis vor den Toren (gebunden an die
/// Katalog-Revision) und die Gleichheit von Serienschlüsseln in verschiedenen Unicode-Kodierungen (Einzelbeleg und
/// Momentaufnahme). Alle Namen sind erfunden.
extension WatchProgressTitleStamp.NachstempelnM3UStand {
    // MARK: - Favoritenabfrage: alle Serien-Favoriten der Quelle, ohne Schlüsselfilter

    @Test func derSerienFavoritenAbgleichLiestAlleSerienFavoritenDerQuelleEinmalJeStapel() async throws {
        let world = try TitleWorld()
        try world.directory(seriesKey: "serie", group: "Frei")
        let target = try world.favorite("", kind: .series, seriesKey: "serie", group: "Frei")
        _ = try world.favorite("", kind: .series, key: "t:fremd", seriesKey: "serie", group: "Frei")
        for index in 0..<120 {
            try world.directory(seriesKey: "x-\(index)", group: "Frei")
            try world.favorite("", kind: .series, key: world.key, seriesKey: "x-\(index)", group: "Frei")
        }
        let loaded = NachstempelLog<Int>()
        let report = try await stamp(world) { probe, _ in
            probe.fetched = { if case .loaded(let count) = $0 { loaded.add(count) } }
        }
        #expect(loaded.values == [122], "alle Serien-Favoriten der Quelle, einmal für den einen Stapel")
        #expect(report.favoritesStamped == 0, "das Duplikat mit abweichender Kennung geht in die Prüfung ein")
        #expect(try world.favoriteRows().first { $0.id == target }?.titleKey == nil)
    }

    // MARK: - Das Verzeichnis vor den Toren: Revision zählt

    /// Drei M3U-Folgen „a“, „b“, „c“ in je einer Serie eines Verzeichnisses von 40 Zeilen.
    private func episodes() throws -> TitleWorld {
        let world = try TitleWorld()
        for index in 0..<40 { try world.directory(seriesKey: "x-\(index)", group: "Frei") }
        for (index, id) in ["a", "b", "c"].enumerated() {
            try world.channel(id, kind: .series, group: "Frei", key: "", seriesKey: "x-\(index)", season: 1, episode: 1)
            try world.progress(id, kind: .series, updated: Double(10 - index))
        }
        return world
    }

    private func directoryReads(_ probe: inout TitleStamping.Probe, into log: NachstempelLog<Int>) {
        probe.fetched = { if case .directoryRead(let count) = $0 { log.add(count) } }
    }

    @Test func einIndexUeberlebtDieEigenenEinheitenUndWirdEinmalGelesen() async throws {
        let world = try episodes()
        let reads = NachstempelLog<Int>()
        let report = try await stamp(world) { probe, _ in
            probe.limits = TitleStamping.Limits(batchSize: 1)
            directoryReads(&probe, into: reads)
        }
        #expect(reads.values == [40], "drei Stapel, eine Lesung: Der Stempler zählt die Revision nicht")
        #expect(report.progressStamped == 3)
    }

    @Test func eineHeilungZwischenZweiStapelnLiestDenIndexNeuUndStempeltWeiter() async throws {
        let world = try episodes()
        let source = world.source
        let reads = NachstempelLog<Int>()
        let calls = DeckReadCounter()
        let report = try await stamp(world) { probe, _ in
            probe.limits = TitleStamping.Limits(batchSize: 1)
            directoryReads(&probe, into: reads)
            probe.afterSave = { _ in
                calls.hit()
                if calls.value == 1 { Self.heal(source) }
            }
        }
        #expect(reads.values == [40, 40], "der Index vor der Heilung gilt nicht mehr")
        #expect(report.progressStamped == 3 && report.ended == nil, "der erste Stapel bleibt, die übrigen laufen unter dem neuen Stand")
    }

    @Test func einEinmaligerWechselZwischenLesungUndTorLiestNeuUndStempelt() async throws {
        let world = try episodes()
        let source = world.source
        let reads = NachstempelLog<Int>()
        let calls = DeckReadCounter()
        let report = try await stamp(world) { probe, _ in
            directoryReads(&probe, into: reads)
            probe.batchStarted = {
                calls.hit()
                if calls.value == 1 { Self.heal(source) }
            }
        }
        #expect(reads.values == [40, 40], "der zweite Versuch liest unter der neuen Revision")
        #expect(report.ended == nil && report.progressStamped == 3)
    }

    @Test func einDauerhafterWechselZwischenLesungUndTorEndetMitCatalogOhneZuSchreiben() async throws {
        let world = try episodes()
        let source = world.source
        let report = try await stamp(world) { probe, _ in
            probe.batchStarted = { Self.heal(source) }
        }
        #expect(report.ended == .catalog, "Index und Katalogzeilen stammen aus dem Stand vor der Heilung")
        #expect(try world.progressRows().allSatisfy { $0.titleKey == nil })
    }

    @Test(arguments: [false, true])
    func eineHeilungZwischenLesungUndTorSchreibtBeideM3UKlassenNicht(favorite: Bool) async throws {
        let world = try m3uWorld(favorite: favorite)
        let source = world.source
        let report = try await stamp(world) { probe, _ in probe.batchStarted = { Self.heal(source) } }
        #expect(report.ended == .catalog)
        #expect(try keys(world, favorite: favorite).allSatisfy { $0 == nil })
    }

    @Test func einSchreiberWaehrendDerIndexlesungVerwirftDenIndex() async throws {
        let world = try episodes()
        let source = world.source
        let report = try await stamp(world) { probe, _ in probe.afterDirectoryRead = { Self.heal(source) } }
        #expect(report.ended == .catalog, "die Lesung war nicht stabil")
        #expect(try world.progressRows().allSatisfy { $0.titleKey == nil })
    }

    @Test func einSchreiberImTorBeimBeginnDerLesungGibtKeinenIndex() async throws {
        let world = try episodes()
        CatalogRevision.shared.bump(sourceID: world.source)  // ungerade: eine Heilung läuft (halb fertig)
        defer { CatalogRevision.shared.bump(sourceID: world.source) }
        let reads = NachstempelLog<Int>()
        let report = try await stamp(world) { probe, _ in directoryReads(&probe, into: reads) }
        #expect(report.ended == .catalog)
        #expect(reads.values.isEmpty, "keine Lesung unter einer laufenden Heilung")
        #expect(try world.progressRows().allSatisfy { $0.titleKey == nil })
    }

    // MARK: - Unicode-Formen des Serienschlüssels (SQLite bytegleich, Swift kanonisch)

    /// Zwei Schreibweisen derselben Serie: reines NFC gegen NFD, und gemischt (nur der erste Akzent zerlegt), die zu keiner
    /// der drei Formen (eigene, NFC, NFD) der anderen byteweise passt.
    private static let pairs: [[String]] = [
        ["caf\u{E9}", "cafe\u{301}"],
        ["caf\u{E9} d\u{E9}j\u{E0}", "cafe\u{301} d\u{E9}j\u{E0}"]
    ]

    @Test(arguments: pairs)
    func einWidersprechendesDuplikatInAndererKodierungVerhindertDenFavoritenStempel(_ pair: [String]) async throws {
        let (first, second) = (pair[0], pair[1])
        #expect(first == second && !first.utf8.elementsEqual(second.utf8))
        let world = try TitleWorld()
        try world.directory(seriesKey: first, group: "Frei")
        let open = try world.favorite("", kind: .series, seriesKey: first, group: "Frei")
        try world.favorite("", kind: .series, key: "t:fremd", seriesKey: second, group: "Frei")
        let report = try await stamp(world)
        #expect(report.favoritesStamped == 0, "das Duplikat widerspricht, auch in der anderen Kodierung")
        #expect(try world.favoriteRows().first { $0.id == open }?.titleKey == nil)
    }

    @Test(arguments: pairs, [false, true])
    func eineWidersprechendeVerzeichniszeileInAndererKodierungVerhindertDenStempel(_ pair: [String], favorite: Bool) async throws {
        let (first, second) = (pair[0], pair[1])
        let world = try TitleWorld()
        try world.directory(seriesKey: first, group: "Frei")
        try world.directory(seriesKey: second, group: "Frei", key: "t:fremd")
        if favorite {
            try world.favorite("", kind: .series, seriesKey: first, group: "Frei")
        } else {
            try world.channel("e1", kind: .series, group: "Frei", key: "", seriesKey: first, season: 1, episode: 1)
            try world.progress("e1", kind: .series)
        }
        _ = try await stamp(world)
        #expect(try keys(world, favorite: favorite) == [nil], "die Zeile der anderen Kodierung ist dieselbe Identität und widerspricht")
    }

    /// Einzelbeleg (liest selbst) und Momentaufnahme (vor den Toren) entscheiden über denselben Datensatz gleich.
    @Test(arguments: pairs)
    func einzelbelegUndMomentaufnahmeVerwerfenDenselbenWidersprechendenUnicodeDatensatz(_ pair: [String]) throws {
        let (first, second) = (pair[0], pair[1])
        let world = try TitleWorld()
        try world.channel("e1", kind: .series, group: "Frei", key: "", seriesKey: first, season: 1, episode: 1)
        try world.directory(seriesKey: first, group: "Frei")
        try world.directory(seriesKey: second, group: "Frei", key: "t:fremd")
        let context = ModelContext(world.container)
        #expect(try TitleProof.m3uEpisode(sourceID: world.source, streamID: "e1", expected: nil, in: context) == nil)
        let directory = try #require(try TitleProof.readDirectory(sourceID: world.source, in: context))
        let catalog = try TitleProof.EpisodeCatalog(
            generation: directory.generation, catalogRevision: directory.catalogRevision, sourceID: world.source,
            streamIDs: ["e1"], in: context
        )
        #expect(TitleProof.m3uEpisodeKey(streamID: "e1", catalog: catalog, directory: directory) == nil)
        #expect(TitleProof.m3uSeriesDirectoryKey(directory: directory, seriesKey: first, group: "Frei") == nil)
    }
}
#endif

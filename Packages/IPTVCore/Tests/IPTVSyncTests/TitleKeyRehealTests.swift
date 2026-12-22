import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P2 (Plan 3.3, Abschnitt 11 „TitleKeyReheal"): Bestand ohne Netz nachrechnen, in Stapeln,
/// mit Prüfung an jeder Schreibstelle, Stempel erst nach dem letzten Stapel.
@Suite struct TitleKeyRehealTests {
    private struct Seed {
        let id: String
        let name: String
        let tmdb: Int?
        init(_ id: String, _ name: String, _ tmdb: Int? = nil) {
            self.id = id
            self.name = name
            self.tmdb = tmdb
        }
    }

    private struct Fixture {
        let container: ModelContainer
        let repo: ChannelCacheRepository
        let sourceID: UUID
        let generation: UUID
    }

    /// Ein Bestand von vor B-908: Zeilen ohne Kennung, Marker gesetzt, kein Stempel.
    private func legacyStore(
        sourceKind: SourceKind = .xtream, movies: [Seed]
    ) throws -> Fixture {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        let generation = UUID()
        try seedSource(sourceID: sourceID, kind: sourceKind, in: container)
        let context = ModelContext(container)
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        context.insert(meta)
        // Die Serien-Ableitung steht aktuell (sonst wartet der Reheal auf `SeriesDirectoryReheal`).
        context.insert(CachedSeriesDerivation(sourceID: sourceID, version: SeriesGrouping.derivationVersion))
        for (offset, movie) in movies.enumerated() {
            context.insert(CachedChannel(
                streamID: movie.id, name: movie.name, groupTitle: "G\(offset % 2)", kind: .vod,
                sourceID: sourceID, providerTMDBID: movie.tmdb, importOrder: offset, generation: generation
            ))
        }
        try context.save()
        return Fixture(
            container: container, repo: ChannelCacheRepository.make(modelContainer: container),
            sourceID: sourceID, generation: generation
        )
    }

    private func keys(_ fixture: Fixture) throws -> [String] {
        let context = ModelContext(fixture.container)
        return try context.fetch(FetchDescriptor<CachedChannel>(sortBy: [SortDescriptor(\.importOrder)]))
            .map(\.titleKey)
    }

    private func vodStamp(_ fixture: Fixture) throws -> Int {
        let context = ModelContext(fixture.container)
        return try context.fetch(FetchDescriptor<CachedSourceMeta>()).first?.vodTitleKeyVersion ?? -1
    }

    private let sample: [Seed] = [
        Seed("1", "Matrix (1999)", 603), Seed("2", "The Matrix (1999)", 603), Seed("3", "Pig (2021)"),
        Seed("4", "Pig (2021)"), Seed("5", "Ohne Jahr"), Seed("6", "Anderer (2001)", 77)
    ]

    @Test func rechnetBestandNachUndStempeltErstAmEnde() async throws {
        let fixture = try legacyStore(movies: sample)
        #expect(try await fixture.repo.needsTitleKeyReheal(sourceID: fixture.sourceID))

        try await fixture.repo.rehealTitleKeysIfNeeded(sourceID: fixture.sourceID)

        let result = try keys(fixture)
        #expect(result[0] == "t:603" && result[1] == "t:603")
        #expect(result[2].hasPrefix("n:") && result[2] == result[3])
        #expect(result[4] == "")
        #expect(result[5] == "t:77")
        #expect(try vodStamp(fixture) == TitleIdentity.ruleVersion)
        // Film erledigt, Serie (leer) und Verzeichnis (leer) gestempelt: nichts mehr offen.
        #expect(try await fixture.repo.needsTitleKeyReheal(sourceID: fixture.sourceID) == false)
    }

    @Test func mehrereStapelErgebenDasselbeWieEinStapel() async throws {
        let one = try legacyStore(movies: sample)
        try await one.repo.rehealTitleKeys(sourceID: one.sourceID, batchSize: 1000)
        let many = try legacyStore(movies: sample)
        var batches = 0
        try await many.repo.rehealTitleKeys(sourceID: many.sourceID, batchSize: 2) { _ in batches += 1 }
        #expect(try keys(many) == keys(one))
        #expect(batches > 3, "mehrere Stapel in beiden Runden")
    }

    @Test func zweiterLaufIstIdempotentUndLiestNichts() async throws {
        let fixture = try legacyStore(movies: sample)
        try await fixture.repo.rehealTitleKeysIfNeeded(sourceID: fixture.sourceID)
        let first = try keys(fixture)

        var batches = 0
        try await fixture.repo.rehealTitleKeys(sourceID: fixture.sourceID, batchSize: 2) { _ in batches += 1 }
        #expect(batches == 0, "fertig gestempelt: der Lauf endet am Stempel")
        #expect(try keys(fixture) == first)
    }

    /// Ein Import schwenkt die Generation um, nachdem Runde 1 gelesen hat: Der Lauf wird verworfen,
    /// nichts wird geschrieben, kein Stempel.
    @Test func generationswechselNachRunde1VerwirftDenLauf() async throws {
        let fixture = try legacyStore(movies: sample)
        var batches = 0
        try await fixture.repo.rehealTitleKeys(sourceID: fixture.sourceID, batchSize: 2) { context in
            batches += 1
            if batches == 1 { try Self.switchVodGeneration(context, fixture.sourceID) }
        }
        #expect(try keys(fixture).allSatisfy { $0.isEmpty }, "nach dem Wechsel wurde nichts geschrieben")
        #expect(try vodStamp(fixture) == 0)
    }

    /// Wechsel **mitten in Runde 2**: Der schon geschriebene Stapel bleibt (er gehörte zur
    /// damaligen Generation und ist wertgleich neu berechenbar), der Rest und der Stempel nicht.
    @Test func generationswechselMitteninRunde2SchreibtDenRestNichtUndStempeltNicht() async throws {
        let fixture = try legacyStore(movies: sample)
        var batches = 0
        // 6 Zeilen, Stapel 2: Aufrufe 1–3 sind Runde 1, 4–6 die Schreibstapel von Runde 2. Der
        // Wechsel nach Aufruf 5 trifft den dritten Schreibstapel.
        try await fixture.repo.rehealTitleKeys(sourceID: fixture.sourceID, batchSize: 2) { context in
            batches += 1
            if batches == 5 { try Self.switchVodGeneration(context, fixture.sourceID) }
        }
        let result = try keys(fixture)
        #expect(result[0] == "t:603", "der erste Stapel gehörte zur damaligen Generation")
        #expect(result[5].isEmpty, "der Rest nach dem Wechsel wurde nicht geschrieben")
        #expect(try vodStamp(fixture) == 0)
    }

    /// Solange die Serien-Ableitung veraltet ist, steht in `seriesKey` noch nicht, welche Zeilen
    /// Folgenzeilen sind: Serie und Verzeichnis warten auf die Serien-Heilung, Filme laufen.
    @Test func serienWartenAufDieSerienHeilung() async throws {
        let fixture = try legacyStore(movies: sample)
        let context = ModelContext(fixture.container)
        for row in try context.fetch(FetchDescriptor<CachedSeriesDerivation>()) { context.delete(row) }
        try context.save()

        try await fixture.repo.rehealTitleKeysIfNeeded(sourceID: fixture.sourceID)

        #expect(try vodStamp(fixture) == TitleIdentity.ruleVersion)
        let meta = try #require(try ModelContext(fixture.container).fetch(FetchDescriptor<CachedSourceMeta>()).first)
        #expect(meta.seriesTitleKeyVersion == 0 && !meta.hasCurrentSeriesDirectoryTitleKeys)
        #expect(try await fixture.repo.needsTitleKeyReheal(sourceID: fixture.sourceID))
    }

    @Test func abbruchSetztKeinenStempel() async throws {
        let fixture = try legacyStore(movies: sample)
        var batches = 0
        await #expect(throws: CancellationError.self) {
            try await fixture.repo.rehealTitleKeys(sourceID: fixture.sourceID, batchSize: 2) { _ in
                batches += 1
                if batches == 5 { throw CancellationError() }
            }
        }
        #expect(try vodStamp(fixture) == 0)
        // Der nächste Lauf rechnet den Bestand vollständig nach.
        try await fixture.repo.rehealTitleKeysIfNeeded(sourceID: fixture.sourceID)
        #expect(try vodStamp(fixture) == TitleIdentity.ruleVersion)
        #expect(try keys(fixture)[0] == "t:603")
    }

    @Test func einLaufenderImportSetztDenLaufAus() async throws {
        let fixture = try legacyStore(movies: sample)
        ImportActivityRegistry.shared.begin(sourceID: fixture.sourceID)
        defer { ImportActivityRegistry.shared.end(sourceID: fixture.sourceID) }
        try await fixture.repo.rehealTitleKeysIfNeeded(sourceID: fixture.sourceID)
        #expect(try keys(fixture).allSatisfy { $0.isEmpty })
        #expect(try vodStamp(fixture) == 0)
    }

    @Test func einImportMittendrinVerwirftDenLauf() async throws {
        let fixture = try legacyStore(movies: sample)
        var batches = 0
        try await fixture.repo.rehealTitleKeys(sourceID: fixture.sourceID, batchSize: 2) { _ in
            batches += 1
            if batches == 1 {
                ImportActivityRegistry.shared.begin(sourceID: fixture.sourceID)
                ImportActivityRegistry.shared.end(sourceID: fixture.sourceID)
            }
        }
        #expect(try keys(fixture).allSatisfy { $0.isEmpty })
        #expect(try vodStamp(fixture) == 0)
    }

    @Test func geloeschteQuelleSchreibtNichtsUndWirft() async throws {
        let fixture = try legacyStore(movies: sample)
        var batches = 0
        await #expect(throws: (any Error).self) {
            try await fixture.repo.rehealTitleKeys(sourceID: fixture.sourceID, batchSize: 2) { context in
                batches += 1
                if batches == 1 {
                    for source in try context.fetch(FetchDescriptor<Source>()) { context.delete(source) }
                    try context.save()
                }
            }
        }
        #expect(try vodStamp(fixture) == 0)
    }

    @Test func verzeichnisWirdMitNachgerechnet() async throws {
        let fixture = try legacyStore(sourceKind: .m3uURL, movies: [])
        let context = ModelContext(fixture.container)
        for (offset, group) in ["A", "B"].enumerated() {
            context.insert(CachedSeries(
                sourceID: fixture.sourceID, groupTitle: group, seriesKey: "k\(offset)",
                displayTitle: "Die Serie (2019)", importOrder: offset, generation: fixture.generation
            ))
        }
        context.insert(CachedSeries(
            sourceID: fixture.sourceID, groupTitle: "A", seriesKey: "k9", displayTitle: "Ohne Jahr",
            importOrder: 2, generation: fixture.generation
        ))
        try context.save()

        try await fixture.repo.rehealTitleKeysIfNeeded(sourceID: fixture.sourceID)

        let rows = try ModelContext(fixture.container).fetch(FetchDescriptor<CachedSeries>(
            sortBy: [SortDescriptor(\.importOrder)]
        ))
        #expect(rows[0].titleKey.hasPrefix("n:") && rows[0].titleKey == rows[1].titleKey)
        #expect(rows[2].titleKey == "")
        let stamped = try ModelContext(fixture.container).fetch(FetchDescriptor<CachedSourceMeta>()).first
        #expect(stamped?.hasCurrentSeriesDirectoryTitleKeys == true)
    }

    // MARK: - Hilfen

    private static func switchVodGeneration(_ context: ModelContext, _ sourceID: UUID) throws {
        let meta = try #require(try context.fetch(FetchDescriptor<CachedSourceMeta>(
            predicate: #Predicate { $0.sourceID == sourceID }
        )).first)
        meta.activeVodChannelGeneration = UUID()
        try context.save()
    }
}

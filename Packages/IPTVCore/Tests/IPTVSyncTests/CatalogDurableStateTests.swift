import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// Der dauerhafte Katalog-Stand wird abseits des Aufrufers gelesen. Dass die Lesung dort
/// wirklich nicht auf dem Hauptthread läuft, ist nicht direkt messbar (kein Einhängepunkt wie
/// `includeGroup` beim Scan) — geprüft werden Ergebnis und Abbruch vor dem Start.
@Suite("CatalogDurableState")
@MainActor
struct CatalogDurableStateTests {
    private func seededContainer(
        vod: UUID?, series: UUID?, derivation: Int? = nil, withSource: Bool = false
    ) throws -> (ModelContainer, UUID) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        if withSource {
            let source = Source(kind: .m3uURL, displayName: "Test")
            source.id = sourceID
            container.mainContext.insert(source)
        }
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date())
        meta.setActiveChannelGeneration(vod, for: .vod)
        meta.setActiveChannelGeneration(series, for: .series)
        container.mainContext.insert(meta)
        if let derivation {
            container.mainContext.insert(CachedSeriesDerivation(sourceID: sourceID, version: derivation))
        }
        try container.mainContext.save()
        return (container, sourceID)
    }

    @Test func liestDenMarkerDerAngefragtenArt() async throws {
        let vod = UUID()
        let series = UUID()
        let (container, sourceID) = try seededContainer(vod: vod, series: series)

        let gelesenVod = try await CatalogDurableStateReader.read(
            modelContainer: container, sourceID: sourceID, kind: .vod
        )
        let gelesenSerien = try await CatalogDurableStateReader.read(
            modelContainer: container, sourceID: sourceID, kind: .series
        )

        #expect(gelesenVod.generation == vod)
        #expect(gelesenSerien.generation == series)
    }

    @Test func ohneMarkerOderMetaZeileIstDieGenerationNil() async throws {
        let (container, sourceID) = try seededContainer(vod: nil, series: nil)

        let ohneMarker = try await CatalogDurableStateReader.read(
            modelContainer: container, sourceID: sourceID, kind: .vod
        )
        let fremdeQuelle = try await CatalogDurableStateReader.read(
            modelContainer: container, sourceID: UUID(), kind: .vod
        )

        #expect(ohneMarker.generation == nil)
        #expect(fremdeQuelle.generation == nil)
    }

    @Test func keinStempelIstNichtAktuell() async throws {
        let (container, sourceID) = try seededContainer(vod: nil, series: UUID())

        let state = try await CatalogDurableStateReader.read(
            modelContainer: container, sourceID: sourceID, kind: .series
        )

        #expect(state.derivationVersion == 0)
        #expect(!state.derivationIsCurrent)
    }

    @Test func alterStempelIstNichtAktuell() async throws {
        let (container, sourceID) = try seededContainer(
            vod: nil, series: UUID(), derivation: SeriesGrouping.derivationVersion - 1
        )

        let state = try await CatalogDurableStateReader.read(
            modelContainer: container, sourceID: sourceID, kind: .series
        )

        #expect(state.derivationVersion == SeriesGrouping.derivationVersion - 1)
        #expect(!state.derivationIsCurrent)
    }

    @Test func aktuellerStempelIstAktuell() async throws {
        let (container, sourceID) = try seededContainer(
            vod: nil, series: UUID(), derivation: SeriesGrouping.derivationVersion
        )

        let state = try await CatalogDurableStateReader.read(
            modelContainer: container, sourceID: sourceID, kind: .series
        )

        #expect(state.derivationVersion == SeriesGrouping.derivationVersion)
        #expect(state.derivationIsCurrent)
    }

    @Test func meldetObDieQuelleExistiert() async throws {
        let (container, sourceID) = try seededContainer(vod: UUID(), series: nil, withSource: true)

        let mit = try await CatalogDurableStateReader.read(
            modelContainer: container, sourceID: sourceID, kind: .vod
        )
        let fremd = try await CatalogDurableStateReader.read(
            modelContainer: container, sourceID: UUID(), kind: .vod
        )
        // Eine Meta-Zeile allein macht noch keine Quelle (Waise nach einer Fernlöschung).
        let (waise, waisenID) = try seededContainer(vod: UUID(), series: nil)
        let ohneQuelle = try await CatalogDurableStateReader.read(
            modelContainer: waise, sourceID: waisenID, kind: .vod
        )

        #expect(mit.sourceExists)
        #expect(!fremd.sourceExists)
        #expect(!ohneQuelle.sourceExists)
    }

    @Test func einBereitsAbgebrochenerAufruferBekommtKeineLesung() async throws {
        let (container, sourceID) = try seededContainer(vod: UUID(), series: nil)

        let caller = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await CatalogDurableStateReader.read(
                modelContainer: container, sourceID: sourceID, kind: .vod
            )
        }

        await #expect(throws: CancellationError.self) { try await caller.value }
    }

    // MARK: - LiveSourceIDsReader

    @Test func liestDieIDsAllerQuellen() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        var ids: Set<UUID> = []
        for _ in 0..<3 {
            let source = Source(kind: .m3uURL, displayName: "Test")
            ids.insert(source.id)
            container.mainContext.insert(source)
        }
        try container.mainContext.save()

        let gelesen = try await LiveSourceIDsReader.read(modelContainer: container)

        #expect(gelesen == ids)
    }

    @Test func keineQuellenSindEineGueltigeAntwort() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()

        #expect(try await LiveSourceIDsReader.read(modelContainer: container).isEmpty)
    }

    @Test func derLeserReichtDenAbbruchDurch() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let caller = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await LiveSourceIDsReader.read(modelContainer: container)
        }

        await #expect(throws: CancellationError.self) { try await caller.value }
    }
}

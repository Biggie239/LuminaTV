import Foundation
import IPTVDesignSystem
import SwiftData
import Synchronization
import Testing
@testable import IPTVModels
@testable import IPTVPlayer_iOS
@testable import IPTVSync

/// B-972: Die A–Z-Leiste zeigt nur Sprungziele aus **einem** Katalogstand und nur für das Raster, das sie
/// bestellt hat. Der Katalog ist hier eine Namensliste; ein „Import“ tauscht sie im echten Katalog-Tor aus.
@MainActor
@Suite struct CatalogJumpIndexLoaderHostedTests {
    private final class Catalog: Sendable {
        private let state: Mutex<(names: [String], reads: Int)>
        init(_ names: [String]) { state = Mutex((names, 0)) }
        var reads: Int { state.withLock { $0.reads } }
        /// Liest eine Zeile und meldet, die wievielte Lesung das war.
        func read(_ offset: Int) -> (name: String?, read: Int) {
            state.withLock { state in
                state.reads += 1
                return (state.names.indices.contains(offset) ? state.names[offset] : nil, state.reads)
            }
        }
        func replace(_ names: [String]) { state.withLock { $0.names = names } }
    }

    private struct ReadError: Error {}

    private func key() -> CatalogJumpIndexLoader.Store.Key { .init(sourceID: UUID(), kind: .vod, groupTitle: "G") }

    private func offsets(_ loaded: CatalogJumpIndexLoader.Letters?) -> [String: Int]? {
        loaded.map { Dictionary(uniqueKeysWithValues: $0.map { ($0.symbol, $0.offset) }) }
    }

    private func load(
        _ catalog: Catalog, key: CatalogJumpIndexLoader.Store.Key? = nil, expectedCount: Int,
        isCurrent: @escaping @MainActor @Sendable () -> Bool = { true },
        onRead: @escaping @Sendable (Int) async throws -> Void = { _ in }
    ) async throws -> CatalogJumpIndexLoader.Letters? {
        await CatalogJumpIndexLoader.load(
            key ?? self.key(), expectedCount: expectedCount,
            container: try ModelContainerFactory.makeInMemoryContainer(), isCurrent: isCurrent,
            sortKey: { _, offset in
                let result = catalog.read(offset)
                try await onRead(result.read)
                return result.name
            }
        )
    }

    @Test(arguments: [
        ["Anker", "Apfel", "Atlas", "Berg"],
        ["Anker", "Apfel", "Atlas", "Berg", "Yeti", "Zug"],
        ["Berg"],
    ]) func einImportWaehrendDesAufbausErgibtNurDieNeuenSprungziele(imported: [String]) async throws {
        let catalog = Catalog(["Anker", "Berg", "Cello", "Dorf"])
        let source = UUID()
        let key = CatalogJumpIndexLoader.Store.Key(sourceID: source, kind: .vod, groupTitle: "G")
        let loaded = try await load(catalog, key: key, expectedCount: 4, onRead: { read in
            guard read == 2 else { return }
            try await SourceWriteGate.withExclusiveAccess(sourceID: source) { catalog.replace(imported) }
        })
        var expected: [String: Int] = [:]
        for (offset, name) in imported.enumerated() where expected[String(name.prefix(1))] == nil {
            expected[String(name.prefix(1))] = offset
        }
        #expect(offsets(loaded) == expected)
    }

    /// Das Raster kennt die Titelzahl vom Öffnen; nach einem Import kann sie zu klein oder zu groß sein.
    @Test(arguments: [1, 2, 4, 5, 100]) func eineVeralteteTitelzahlKostetKeinenBuchstaben(expectedCount: Int) async throws {
        let loaded = try await load(Catalog(["Anker", "Berg", "Cello", "Zug", "Zwerg"]), expectedCount: expectedCount)
        #expect(offsets(loaded) == ["A": 0, "B": 1, "C": 2, "Z": 3])
    }

    @Test func einUeberholtesRasterBekommtNichts() async throws {
        let catalog = Catalog(["Anker", "Berg"])
        var checks = 0
        let loaded = try await load(catalog, expectedCount: 2, isCurrent: { checks += 1; return checks <= 2 })
        #expect(loaded == nil)
        #expect(catalog.reads <= 1, "nach dem Wechsel wird nicht weitergelesen")
    }

    @Test func einLesefehlerZeigtNichtsUndDerNaechsteLaufLiestNeu() async throws {
        let catalog = Catalog(["Anker", "Berg"])
        let key = key()
        let failed = try await load(catalog, key: key, expectedCount: 2, onRead: { _ in throw ReadError() })
        #expect(failed == nil)
        let first = try await load(catalog, key: key, expectedCount: 2)
        let reads = catalog.reads
        let second = try await load(catalog, key: key, expectedCount: 2)
        #expect(offsets(first) == ["A": 0, "B": 1])
        #expect(offsets(second) == offsets(first))
        #expect(catalog.reads == reads, "der zweite gelungene Lauf kommt aus dem Sitzungsspeicher")
    }
}

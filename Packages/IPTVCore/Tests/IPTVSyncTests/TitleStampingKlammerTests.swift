#if DEBUG
import Testing
import Foundation
import SwiftData
@testable import IPTVModels
@testable import IPTVSync

/// B-908 P7-3a-1: Die letzte frische Prüfung, das Zuweisen und das Speichern laufen unter derselben
/// Katalog-Schreibklammer wie Import-Umschwenk und Kennungs-Heilung (`CacheTableMutationGate` geteilt, dann
/// `SourceWriteGate.shared`; Reihenfolge `syncedUserData → CacheTableMutationGate → shared`). Dazu die Deckel je Stapel und die
/// frühen Rückgaben. Alle Namen und Kennungen sind erfunden.
private enum KlammerChange { case newGeneration, stampFlip }

private struct KlammerRun {
    var order: [String]
    var key: String?
    var world: TitleWorld
}

extension WatchProgressTitleStamp {
    @Suite("Nachstempeln: Katalog-Schreibklammer (B-908 P7-3a-1)") struct NachstempelnKlammer: NachstempelBed {
        /// Ein Katalogschreiber der Quelle, wie der Import-Umschwenk und die Heilung ihn nehmen: dieselben zwei Tore.
        private static func catalogWriter(
            _ world: TitleWorld, favorite: Bool, _ change: KlammerChange, log: NachstempelLog<String>, done: DispatchSemaphore
        ) -> Task<Void, Never> {
            let (container, source) = (world.container, world.source)
            return Task {
                try? await CacheTableMutationGate.withSharedAccess {
                    try await SourceWriteGate.withExclusiveAccess(sourceID: source, on: .shared) {
                        let context = ModelContext(container)
                        for meta in try context.fetch(FetchDescriptor<CachedSourceMeta>()) where meta.sourceID == source {
                            switch change {
                            case .newGeneration: meta.setActiveChannelGeneration(UUID(), for: .vod)
                            case .stampFlip: meta.setTitleKeyVersion(0, for: .vod)
                            }
                        }
                        try context.save()
                        // Beim Eintritt den gespeicherten Stempel prüfen, statt sich auf die Reihenfolge der Log-Einträge zu verlassen.
                        let stamped: Bool
                        if favorite {
                            stamped = try context.fetch(FetchDescriptor<FavoriteChannel>()).contains { !($0.titleKey ?? "").isEmpty }
                        } else {
                            stamped = try context.fetch(FetchDescriptor<WatchProgress>()).contains { !($0.titleKey ?? "").isEmpty }
                        }
                        log.add(stamped ? "katalog:gestempelt" : "katalog:leer")
                    }
                }
                done.signal()
            }
        }

        private func run(favorite: Bool, _ change: KlammerChange) async throws -> KlammerRun {
            let world = try TitleWorld()
            try world.channel("11")
            if favorite { try world.favorite("11") } else { try world.progress("11") }
            let log = NachstempelLog<String>()
            let done = DispatchSemaphore(value: 0)
            let writer = NachstempelLog<Task<Void, Never>>()
            _ = try await stamp(world) { probe, _ in
                probe.beforeSave = {
                    // Der Schreiber startet mitten im Abschluss. Mit Klammer wartet er; ohne sie ist er sofort durch.
                    writer.add(Self.catalogWriter(world, favorite: favorite, change, log: log, done: done))
                    _ = done.wait(timeout: .now() + 0.25)
                }
                probe.afterSave = { _ in log.add("gespeichert") }
            }
            await writer.values.first?.value
            let key = favorite ? try key(world, favorite: "11") : try key(world, progress: "11")
            return KlammerRun(order: log.values, key: key, world: world)
        }

        @Test func einKatalogWechselDerQuelleKannErstNachDemSpeichernLanden() async throws {
            for (favorite, change) in [(false, KlammerChange.newGeneration), (false, .stampFlip), (true, .newGeneration)] {
                let result = try await run(favorite: favorite, change)
                #expect(result.order.contains("katalog:gestempelt"), "Schreiber sieht den Stempel erst nach dem Speichern (favorit: \(favorite))")
                #expect(!result.order.contains("katalog:leer"))
                #expect(result.key == result.world.key)
            }
        }

        @Test func nachstempelnUndKatalogSchreiberDerselbenQuelleVerklemmenNicht() async throws {
            let world = try TitleWorld()
            for index in 0..<30 {
                try world.channel("s\(index)")
                try world.progress("s\(index)", updated: Double(index))
            }
            let cache = ChannelCacheRepository.make(modelContainer: world.container)
            let (source, limits) = (world.source, TitleStamping.Limits(pageSize: 10, scanCap: 100, stampCap: 100, batchSize: 5))
            let finished = try await withThrowingTaskGroup(of: Bool.self) { group in
                group.addTask {
                    for round in 0..<3 {
                        let rows = (0..<5).map { CachedChannelDTO(streamID: "n\(round)\($0)", name: "N", kind: .vod) }
                        try await cache.replaceChannels(sourceID: source, kind: .vod, rows)
                    }
                    return true
                }
                group.addTask { [self] in
                    _ = try await stamp(world) { probe, _ in probe.limits = limits }
                    return true
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(15))
                    return false
                }
                var done = 0
                while let result = try await group.next() {
                    if !result { return false }
                    done += 1
                    if done == 2 { break }
                }
                group.cancelAll()
                return true
            }
            #expect(finished, "beide enden innerhalb der Zeitgrenze")
        }

        // MARK: - Deckel je Stapel

        @Test func zweiNormaleIdentitaetenUeberDerStapelgroesseWerdenGetrenntGespeichert() async throws {
            let world = try TitleWorld()
            for (id, updated) in [("x", 10.0), ("y", 5.0)] {
                try world.channel(id)
                for index in 0..<6 { try world.progress(id, position: Double(index), updated: updated) }
            }
            let saved = NachstempelLog<Int>()
            let limits = TitleStamping.Limits(pageSize: 20, scanCap: 100, stampCap: 100, batchSize: 10)
            let report = try await stamp(world) { probe, _ in
                probe.limits = limits
                probe.afterSave = { saved.add($0) }
            }
            #expect(report.progressStamped == 12)
            #expect(saved.values.filter { $0 > 0 } == [6, 6], "2 × 6 bei Stapelgröße 10: zwei Speicherungen")
        }

        // MARK: - Frühe Rückgaben

        @Test func einSchonAbgebrochenerAufrufWirftAuchBeiVerweigerterFreigabe() async throws {
            let world = try filmWorld()
            let task = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await self.stamp(world, write: false)
            }
            await #expect(throws: CancellationError.self) { try await task.value }
        }

        @Test func einAbbruchBeiDerQuellenLesungWirftBeiFehlenderQuelleUndBeiStalker() async throws {
            for kind in [SourceKind.m3uURL, .stalker] {
                let world = try TitleWorld(kind: kind)
                if kind == .m3uURL {
                    try edit(world) { context in for row in try context.fetch(FetchDescriptor<Source>()) { context.delete(row) } }
                }
                let task = Task {
                    try await self.stamp(world) { probe, _ in
                        probe.fetched = { if case .source = $0 { withUnsafeCurrentTask { $0?.cancel() } } }
                    }
                }
                await #expect(throws: CancellationError.self) { try await task.value }
            }
        }
    }
}
#endif

import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Der Abspiel-Stempel liest das Serienverzeichnis einer Quelle nicht bei jedem Fortschrittstakt neu,
/// sondern hält genau eines im Speicher (`StampDirectoryCache`). Die Lesezahl zählt der Haken `afterDirectoryRead`.
extension WatchProgressTitleStamp {
    @Suite struct Verzeichnisspeicher: StampTestBed {
        /// Takt für eine **unbelegte** Folge (das Verzeichnis trägt eine andere Kennung): Es wird nie gestempelt, jeder Takt versucht es neu.
        private func tick(
            _ world: TitleWorld, cache: StampDirectoryCache, counter: StampReadCounter, quiesce: ActivityQuiesce = ActivityQuiesce()
        ) async throws {
            try await StampDirectoryCache.$current.withValue(cache) {
                try await ActivityQuiesce.$current.withValue(quiesce) {
                    try await WatchProgressRepository.TitleStampProbe.$current.withValue(
                        .init(afterDirectoryRead: { counter.hit() })
                    ) {
                        try await play(world, "e1", .series, claim: claim(episode: "e1", parent: nil, in: world))
                    }
                }
            }
        }

        private func setMeta(_ world: TitleWorld, _ change: (CachedSourceMeta) -> Void) throws {
            let context = ModelContext(world.container)
            for meta in try context.fetch(FetchDescriptor<CachedSourceMeta>()) where meta.sourceID == world.source { change(meta) }
            try context.save()
        }

        @Test func zehnTakteBeiGleichemStandLesenEinmal() async throws {
            let world = try m3uWorld(directoryKey: "t:anderes")
            let cache = StampDirectoryCache(), counter = StampReadCounter()
            for _ in 0..<10 { try await tick(world, cache: cache, counter: counter) }
            #expect(counter.count == 1, "ein Verzeichnis, zehn Takte")
            #expect(try fields(world, "e1") == .none)
            #expect(try position(world, "e1") == 100)
            #expect(cache.holds(sourceID: world.source))
        }

        @Test func generationswechselLiestNeuUndDerAlteIndexStempeltNicht() async throws {
            // Generation A: das Verzeichnis trüge die richtige Kennung; B: eine fremde. Der Eintrag zu A stempelte, wäre er noch gültig.
            let world = try m3uWorld()
            let other = UUID()
            let context = ModelContext(world.container)
            context.insert(CachedChannel(
                streamID: "e1", name: "Titel", groupTitle: "Frei", kind: .series, sourceID: world.source, seriesKey: "serie",
                seasonNumber: 2, episodeNumber: 3, generation: other, titleKey: ""
            ))
            context.insert(CachedSeries(
                sourceID: world.source, groupTitle: "Frei", seriesKey: "serie", displayTitle: "Serie", generation: other,
                titleKey: "t:anderes"
            ))
            try context.save()
            let cache = StampDirectoryCache(), counter = StampReadCounter()
            // Eintrag zu A vorab ablegen (wie ein früherer Takt), ohne zu stempeln.
            let old = try #require(try TitleProof.readDirectory(sourceID: world.source, in: ModelContext(world.container)))
            cache.store(old, sourceID: world.source, epoch: ActivityQuiesce().epoch)
            try setMeta(world) { $0.setActiveChannelGeneration(other, for: .series) }
            try await tick(world, cache: cache, counter: counter)
            #expect(counter.count == 1, "neue Generation: neu gelesen")
            #expect(try fields(world, "e1") == .none, "der alte Index stempelt nicht")
            #expect(try position(world, "e1") == 100)
        }

        @Test func stempelwechselVerwirftDenEintragUndLiestNeu() async throws {
            let world = try m3uWorld(directoryKey: "t:anderes")
            let cache = StampDirectoryCache(), counter = StampReadCounter()
            try await tick(world, cache: cache, counter: counter)
            try setMeta(world) { $0.seriesDirectoryTitleKeyVersion = 0 }
            try await tick(world, cache: cache, counter: counter)
            #expect(counter.count == 1, "ohne aktuellen Stempel wird nicht gelesen")
            #expect(!cache.holds(sourceID: world.source), "der Eintrag ist verworfen")
            try setMeta(world) { $0.seriesDirectoryTitleKeyVersion = TitleIdentity.ruleVersion }
            try await tick(world, cache: cache, counter: counter)
            #expect(counter.count == 2, "nach dem Stempelwechsel neu gelesen")
        }

        @Test func quellenloeschungVerwirftDenEintrag() async throws {
            let world = try m3uWorld(directoryKey: "t:anderes")
            let cache = StampDirectoryCache(), counter = StampReadCounter()
            try await tick(world, cache: cache, counter: counter)
            let context = ModelContext(world.container)
            for meta in try context.fetch(FetchDescriptor<CachedSourceMeta>()) where meta.sourceID == world.source {
                context.delete(meta)
            }
            try context.save()
            try await tick(world, cache: cache, counter: counter)
            #expect(counter.count == 1)
            #expect(!cache.holds(sourceID: world.source))
        }

        /// Ein Schreiber am Katalog-Tor (Heilung): Beginn und Ende zählen die Revision, die Generation und der Stempel bleiben.
        private func writer(_ world: TitleWorld, steps: Int = 2) {
            for _ in 0..<steps { CatalogRevision.shared.bump(sourceID: world.source) }
        }

        @Test func katalogschreiberZwischenVorlesungUndTorStempeltNichts() async throws {
            let world = try m3uWorld()
            let cache = StampDirectoryCache(), counter = StampReadCounter()
            try await StampDirectoryCache.$current.withValue(cache) {
                try await WatchProgressRepository.TitleStampProbe.$current.withValue(
                    .init(afterDirectoryPrepared: { for _ in 0..<2 { CatalogRevision.shared.bump(sourceID: world.source) } })
                ) {
                    try await play(world, "e1", .series, claim: claim(episode: "e1", parent: nil, in: world))
                }
            }
            #expect(counter.count == 0)
            #expect(try fields(world, "e1") == .none, "Heilung zwischen Vorlesung und Tor: kein Stempel")
            #expect(try position(world, "e1") == 100, "der Fortschritt wird gespeichert")
        }

        /// Heilung nur wegen neuer Ableitungsversion: gleiche Generation, gleicher Stempel, aber andere Zeilen. Der Eintrag gilt nicht mehr.
        @Test func schreiberBeiGleichemStempelUndGleicherGenerationUmgehtDenSpeicher() async throws {
            let world = try m3uWorld(directoryKey: "t:anderes")
            let cache = StampDirectoryCache(), counter = StampReadCounter()
            try await tick(world, cache: cache, counter: counter)
            try await tick(world, cache: cache, counter: counter)
            #expect(counter.count == 1)
            writer(world)
            try await tick(world, cache: cache, counter: counter)
            #expect(counter.count == 2, "nach der Heilung neu gelesen, obwohl Generation und Stempel gleich sind")
        }

        @Test func laufenderSchreiberIstKeinBeleg() async throws {
            let world = try m3uWorld()
            let cache = StampDirectoryCache(), counter = StampReadCounter()
            writer(world, steps: 1)
            defer { writer(world, steps: 1) }
            try await tick(world, cache: cache, counter: counter)
            #expect(counter.count == 0, "während der Heilung wird nicht gelesen")
            #expect(try fields(world, "e1") == .none)
            #expect(try position(world, "e1") == 100)
            #expect(!cache.holds(sourceID: world.source))
        }

        @Test func nachResetWirdKeinEintragVerwendet() async throws {
            let world = try m3uWorld(directoryKey: "t:anderes")
            let cache = StampDirectoryCache(), counter = StampReadCounter()
            let quiesce = ActivityQuiesce()
            try await tick(world, cache: cache, counter: counter, quiesce: quiesce)
            quiesce.engage()
            quiesce.release()
            try await tick(world, cache: cache, counter: counter, quiesce: quiesce)
            #expect(counter.count == 2, "die Epoche hat gewechselt: neu gelesen")
            #expect(try position(world, "e1") == 100)
        }
    }
}

/// Zählt Lesungen des Verzeichnisses (Haken laufen `@Sendable`).
final class StampReadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func hit() { lock.lock(); value += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}

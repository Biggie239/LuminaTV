import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 (Nutzerentscheid 2026-12-12): Der **Abschluss** der Titelkennungs-Reparatur ist eine Größe jedes Auftrags,
/// der die Gruppenlesung nutzt. `TitleKeyReheal` meldet ihn genau einmal je Lauf, nach dem gespeicherten Stempel; ohne gespeicherten
/// Stempel meldet es nichts.
@Suite struct TitleKeyRehealStampSignalTests {
    private struct Fixture {
        let container: ModelContainer
        let repo: ChannelCacheRepository
        let sourceID: UUID
    }

    /// Ein Bestand von vor B-908: sechs Filme (und auf Wunsch eine Serie) ohne Kennung, Marker gesetzt, kein Stempel.
    private func legacyStore(withSeries: Bool = false) throws -> Fixture {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        let generation = UUID()
        try seedSource(sourceID: sourceID, kind: .xtream, in: container)
        let context = ModelContext(container)
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        context.insert(meta)
        context.insert(CachedSeriesDerivation(sourceID: sourceID, version: SeriesGrouping.derivationVersion))
        let names = ["Matrix (1999)", "The Matrix (1999)", "Pig (2021)", "Pig (2021)", "Ohne Jahr", "Anderer (2001)"]
        for (offset, name) in names.enumerated() {
            context.insert(CachedChannel(
                streamID: "\(offset)", name: name, groupTitle: "G", kind: .vod, sourceID: sourceID,
                importOrder: offset, generation: generation
            ))
        }
        if withSeries {
            context.insert(CachedChannel(
                streamID: "s1", name: "Serie (2020)", groupTitle: "S", kind: .series, sourceID: sourceID,
                importOrder: 0, generation: generation
            ))
        }
        try context.save()
        return Fixture(container: container, repo: ChannelCacheRepository.make(modelContainer: container), sourceID: sourceID)
    }

    private func vodStamp(_ fixture: Fixture) throws -> Int {
        try ModelContext(fixture.container).fetch(FetchDescriptor<CachedSourceMeta>()).first?.vodTitleKeyVersion ?? -1
    }

    private static func switchVodGeneration(_ context: ModelContext, _ sourceID: UUID) throws {
        let meta = try #require(try context.fetch(FetchDescriptor<CachedSourceMeta>(
            predicate: #Predicate { $0.sourceID == sourceID }
        )).first)
        meta.activeVodChannelGeneration = UUID()
        try context.save()
    }

    /// Zählt die Rückrufe und hält fest, welchen Filmstempel der Speicher **beim Rückruf** trug.
    private final class StampProbe: @unchecked Sendable {
        private let lock = NSLock()
        private var calls = 0
        private var stampSeen: [Int] = []
        var count: Int { lock.withLock { calls } }
        var stamps: [Int] { lock.withLock { stampSeen } }
        func hit(stamp: Int = 0) { lock.withLock { calls += 1; stampSeen.append(stamp) } }
    }

    /// Der Abschluss geht **einmal** und **nach** dem gespeicherten Stempel hinaus, auch wenn mehrere Ziele (Film, Serie, Verzeichnis)
    /// gestempelt werden: Eine ungebündelte Fläche braucht genau einen Nachlauf.
    @Test func abschlussWirdEinmalNachDemGespeichertenStempelGemeldet() async throws {
        let fixture = try legacyStore()
        let probe = StampProbe()
        let container = fixture.container
        try await fixture.repo.rehealTitleKeysIfNeeded(sourceID: fixture.sourceID) {
            let stamp = (try? ModelContext(container).fetch(FetchDescriptor<CachedSourceMeta>()).first?.vodTitleKeyVersion) ?? -1
            probe.hit(stamp: stamp)
        }
        #expect(probe.count == 1, "ein Rückruf je Lauf, nicht je Ziel")
        #expect(probe.stamps == [TitleIdentity.ruleVersion], "der Stempel war beim Rückruf schon gespeichert")
    }

    /// Ohne gespeicherten Stempel gibt es keinen Rückruf: überholter Lauf, Abbruch, fertiger Bestand, laufender Import.
    @Test func ohneGespeichertenStempelKeinRueckruf() async throws {
        let superseded = try legacyStore()
        let probe = StampProbe()
        var batches = 0
        try await superseded.repo.rehealTitleKeys(
            sourceID: superseded.sourceID, batchSize: 2,
            afterBatch: { context in
                batches += 1
                if batches == 1 { try Self.switchVodGeneration(context, superseded.sourceID) }
            },
            onStamped: { probe.hit() }
        )
        #expect(probe.count == 0, "ein überholter Lauf meldet nichts")

        let cancelled = try legacyStore()
        batches = 0
        await #expect(throws: CancellationError.self) {
            try await cancelled.repo.rehealTitleKeys(
                sourceID: cancelled.sourceID, batchSize: 2,
                afterBatch: { _ in
                    batches += 1
                    if batches == 5 { throw CancellationError() }
                },
                onStamped: { probe.hit() }
            )
        }
        #expect(probe.count == 0, "ein Abbruch vor dem Stempel meldet nichts")

        // Ist alles gestempelt, endet der Lauf am Stempel: nichts zu melden.
        try await cancelled.repo.rehealTitleKeysIfNeeded(sourceID: cancelled.sourceID)
        try await cancelled.repo.rehealTitleKeysIfNeeded(sourceID: cancelled.sourceID) { probe.hit() }
        #expect(probe.count == 0, "ein fertiger Bestand meldet nichts")

        let importing = try legacyStore()
        ImportActivityRegistry.shared.begin(sourceID: importing.sourceID)
        defer { ImportActivityRegistry.shared.end(sourceID: importing.sourceID) }
        try await importing.repo.rehealTitleKeysIfNeeded(sourceID: importing.sourceID) { probe.hit() }
        #expect(probe.count == 0, "ein laufender Import setzt den Lauf aus")
    }

    /// Endet der Lauf **nach** dem ersten Stempel durch Abbruch, gilt dieser Stempel trotzdem: Er wird gemeldet (einmal), der spätere nicht.
    @Test func abbruchNachDemErstenStempelMeldetDenFruehherenStempel() async throws {
        let fixture = try legacyStore(withSeries: true)
        let probe = StampProbe()
        var batches = 0
        // Film: 3 Lese- und 3 Schreibstapel (Aufrufe 1–6), danach der Stempel; der erste Stapel der Serie (Aufruf 7) bricht ab.
        await #expect(throws: CancellationError.self) {
            try await fixture.repo.rehealTitleKeys(
                sourceID: fixture.sourceID, batchSize: 2,
                afterBatch: { _ in
                    batches += 1
                    if batches == 7 { throw CancellationError() }
                },
                onStamped: { probe.hit() }
            )
        }
        #expect(try vodStamp(fixture) == TitleIdentity.ruleVersion, "der Filmstempel wurde gespeichert")
        #expect(probe.count == 1, "der gespeicherte Stempel wird trotz Abbruch gemeldet, einmal")
    }
}

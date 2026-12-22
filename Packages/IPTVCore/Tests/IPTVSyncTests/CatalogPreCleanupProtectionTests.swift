import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-938: Kein Vorlauf und kein Aufräumen vor einem gespeicherten Umschwenk löscht
/// einen Bestand, den der Leser sieht.
///
/// **B-939:** Der Leser wählt je Art eine Zeile (`SourceMetaSelection`: jüngste mit Marker, bei
/// Gleichstand kleinste Marker-UUID). Geschützt ist der Bestand, den diese Auswahl nennt — vor und
/// nach der Zusammenführung derselbe. Der Bestand der unterlegenen Zeile eines Gleichstands ist für
/// den Leser unsichtbar und darf geräumt werden — ebenso der generationslose Altbestand, sobald ein
/// Marker der Art gewählt ist (B-612).
@Suite struct CatalogPreCleanupProtectionTests {
    private struct Failure: Error {}

    enum Pairing: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// Zwei verschiedene Katalog-Marker derselben Art.
        case markerAgainstMarker
        /// Ein Marker gegen den Altbestand ohne Marker.
        case markerAgainstLegacy

        var testDescription: String { rawValue }
    }

    private struct Setup {
        let container: ModelContainer
        let cache: ChannelCacheRepository
        let sourceID: UUID
        /// Alle Marker, die die erhaltenen Zeilen nennen (`nil` = Altbestand).
        let markers: [UUID?]
    }

    /// Zwei gleich junge Zeilen (mit unterschiedlichem EPG-Marker) und verschiedenen Katalog-Markern
    /// für `kind`. Zu jedem genannten Bestand gibt es einen Sender.
    private func setUp(_ pairing: Pairing, kind: ChannelKind) throws -> Setup {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let a = UUID()
        let b: UUID? = pairing == .markerAgainstMarker ? UUID() : nil
        let stamp = Date(timeIntervalSince1970: 2_000)
        let context = ModelContext(container)
        for (offset, marker) in [a, b].enumerated() {
            let row = CachedSourceMeta(
                sourceID: sourceID, lastRefreshedAt: stamp,
                activeProgrammeGeneration: offset == 0 ? UUID() : nil
            )
            row.setActiveChannelGeneration(marker, for: kind)
            context.insert(row)
            context.insert(CachedChannel(
                streamID: "s\(offset)", name: "Sender \(offset)", groupTitle: "G", kind: kind,
                sourceID: sourceID, importOrder: offset, generation: marker
            ))
        }
        try context.save()
        return Setup(
            container: container, cache: ChannelCacheRepository.make(modelContainer: container),
            sourceID: sourceID, markers: [a, b]
        )
    }

    private func channelCount(_ s: Setup, kind: ChannelKind, generation: UUID?) throws -> Int {
        let sourceID = s.sourceID
        let kindRaw = kind.rawValue
        return try ModelContext(s.container).fetchCount(FetchDescriptor<CachedChannel>(
            predicate: #Predicate {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw && $0.generation == generation
            }
        ))
    }

    private func metaCount(_ s: Setup) throws -> Int {
        let sourceID = s.sourceID
        return try ModelContext(s.container).fetchCount(
            FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == sourceID })
        )
    }

    /// Der Bestand, den der Leser wählt, findet Sender. Der generationslose Altbestand zählt nicht: Seit
    /// B-612 heißt „Marker gesetzt", dass er nicht mehr sichtbar ist — und der Leser wählt die Zeile
    /// mit Marker.
    private func expectTheReadersChoiceFindsChannels(_ s: Setup, kind: ChannelKind) throws {
        let chosen = try ChannelFetch.activeGeneration(
            sourceID: s.sourceID, kind: kind, in: ModelContext(s.container)
        )
        #expect(chosen != nil, "die Zeile mit Marker gewinnt")
        #expect(try channelCount(s, kind: kind, generation: chosen) == 1, "Bestand der Auswahl")
    }

    // MARK: - Katalog-Vorlauf

    @Test(arguments: Pairing.allCases, ChannelKind.allCases)
    func aFailedImportKeepsTheHoldingTheReaderSees(pairing: Pairing, kind: ChannelKind) async throws {
        let s = try setUp(pairing, kind: kind)
        try expectTheReadersChoiceFindsChannels(s, kind: kind)

        await #expect(throws: Failure.self) {
            try await s.cache.swapForTest(sourceID: s.sourceID, scopedKind: kind) { _, _ in throw Failure() }
        }

        try expectTheReadersChoiceFindsChannels(s, kind: kind)
    }

    @Test(arguments: Pairing.allCases)
    func anAbortedImportKeepsTheHoldingTheReaderSees(pairing: Pairing) async throws {
        let s = try setUp(pairing, kind: .live)

        await #expect(throws: CancellationError.self) {
            try await s.cache.swapForTest(sourceID: s.sourceID, scopedKind: nil) { _, _ in throw CancellationError() }
        }

        try expectTheReadersChoiceFindsChannels(s, kind: .live)
    }

    /// Gegenprobe: Nach einem gespeicherten Umschwenk wird aufgeräumt.
    @Test(arguments: Pairing.allCases)
    func aSuccessfulSwapReclaimsTheOldHoldings(pairing: Pairing) async throws {
        let s = try setUp(pairing, kind: .live)
        let sourceID = s.sourceID

        try await s.cache.swapForTest(sourceID: sourceID, scopedKind: .live) { staging, context in
            context.insert(CachedChannel(
                streamID: "neu", name: "Neu", groupTitle: "G", kind: .live, sourceID: sourceID,
                importOrder: 0, generation: staging
            ))
        }

        #expect(try metaCount(s) == 1, "auf eine Zeile zusammengeführt")
        for marker in s.markers { #expect(try channelCount(s, kind: .live, generation: marker) == 0) }
        let active = try #require(try ChannelFetch.activeGeneration(
            sourceID: sourceID, kind: .live, in: ModelContext(s.container)
        ))
        #expect(try channelCount(s, kind: .live, generation: active) == 1)
    }

    /// Nicht zu viel überspringen: Nennen alle erhaltenen Zeilen denselben Marker, räumt der Vorlauf
    /// weiterhin Waisen abgebrochener Läufe.
    @Test func aUniqueMarkerAcrossKeptRowsStillReclaimsAbandonedGenerations() async throws {
        let s = try setUp(.markerAgainstMarker, kind: .live)
        let sourceID = s.sourceID
        let shared = UUID()
        let context = ModelContext(s.container)
        for row in try context.fetch(FetchDescriptor<CachedSourceMeta>()) {
            row.setActiveChannelGeneration(shared, for: .live)
        }
        context.insert(CachedChannel(
            streamID: "waise", name: "Waise", groupTitle: "G", kind: .live, sourceID: sourceID,
            importOrder: 9, generation: UUID()
        ))
        context.insert(CachedChannel(
            streamID: "sichtbar", name: "Sichtbar", groupTitle: "G", kind: .live, sourceID: sourceID,
            importOrder: 8, generation: shared
        ))
        try context.save()

        await #expect(throws: Failure.self) {
            try await s.cache.swapForTest(sourceID: sourceID, scopedKind: .live) { _, _ in throw Failure() }
        }

        #expect(try channelCount(s, kind: .live, generation: shared) == 1)
        let all = try ModelContext(s.container).fetchCount(FetchDescriptor<CachedChannel>())
        #expect(all == 1, "alles außer dem gemeinsamen Marker ist geräumt")
    }

    /// Eindeutig jüngste Zeile OHNE Katalog-Marker, dazu eine strikt ältere MIT Marker. Seit B-939 zeigt
    /// der Leser den Bestand der Marker-Zeile (vorher: den Altbestand). Ein scheiternder Import darf
    /// diesen nicht löschen; der generationslose Altbestand ist unsichtbar und wird (B-612) mit
    /// geräumt. Geprüft aus einem FRISCHEN Kontext.
    @Test func aNewestRowWithoutMarkerKeepsTheMarkerRowsHoldingWhenTheImportFails() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let marker = UUID()
        let context = ModelContext(container)
        let olderRow = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date(timeIntervalSince1970: 1_000))
        olderRow.setActiveChannelGeneration(marker, for: .live)
        context.insert(olderRow)
        context.insert(CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date(timeIntervalSince1970: 2_000)))
        for (streamID, generation) in [("alt", UUID?.none), ("gen", marker)] {
            context.insert(CachedChannel(
                streamID: streamID, name: streamID, groupTitle: "G", kind: .live, sourceID: sourceID,
                importOrder: 0, generation: generation
            ))
        }
        try context.save()
        let cache = ChannelCacheRepository.make(modelContainer: container)

        await #expect(throws: Failure.self) {
            try await cache.swapForTest(sourceID: sourceID, scopedKind: .live) { _, _ in throw Failure() }
        }

        let fresh = ModelContext(container)
        let kindRaw = ChannelKind.live.rawValue
        let streamIDs = try fresh.fetch(FetchDescriptor<CachedChannel>(
            predicate: #Predicate { $0.sourceID == sourceID && $0.kindRawValue == kindRaw }
        )).map(\.streamID).sorted()
        #expect(streamIDs == ["gen"], "der Bestand der Marker-Zeile ist da, der unsichtbare Altbestand geräumt")
        let active = try ChannelFetch.activeGeneration(sourceID: sourceID, kind: .live, in: fresh)
        #expect(active == marker, "der Leser zeigt den Bestand der Marker-Zeile")
    }

    // MARK: - Programm-Vorlauf und -Nachlauf

    /// Zwei gleich junge Zeilen mit verschiedenen EPG-Markern: Der Vorlauf entfällt (strengere Variante
    /// aus B-938), nichts wird vor dem gespeicherten Umschwenk geräumt.
    @Test func aFailedProgrammeSwapKeepsEveryGenerationNamedByAKeptRow() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let g1 = UUID()
        let g2 = UUID()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let context = ModelContext(container)
        for generation in [g1, g2] {
            context.insert(CachedSourceMeta(
                sourceID: sourceID, lastRefreshedAt: Date(timeIntervalSince1970: 2_000),
                activeProgrammeGeneration: generation
            ))
            context.insert(CachedProgramme(
                channelTvgID: "tvg-1", title: "P", start: start, stop: start.addingTimeInterval(900),
                sourceID: sourceID, generation: generation
            ))
        }
        try context.save()
        let cache = ChannelCacheRepository.make(modelContainer: container)

        await #expect(throws: Failure.self) {
            try await cache.withProgrammeSwapForTest(sourceID: sourceID) { _ in throw Failure() }
        }

        let rows = try ModelContext(container).fetch(FetchDescriptor<CachedProgramme>())
        #expect(Set(rows.compactMap(\.generation)) == [g1, g2])

        // Gegenprobe: Nach dem gespeicherten Umschwenk ist aufgeräumt.
        try await cache.replaceProgrammes(sourceID: sourceID, [CachedProgrammeDTO(
            channelTvgID: "tvg-1", title: "Neu", start: start, stop: start.addingTimeInterval(900)
        )])
        let after = try ModelContext(container).fetch(FetchDescriptor<CachedProgramme>())
        #expect(after.map(\.title) == ["Neu"])
    }
}

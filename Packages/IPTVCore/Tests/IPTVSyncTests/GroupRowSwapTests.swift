import Testing
import Foundation
import Synchronization
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 F1a (Plan §20.5 Schritt 1, §20.11 A2/A3): Die beiden Heiler tauschen die Gruppenzeilen der
/// aktiven Generation in EINEM Speichervorgang aus.
///
/// **Warum ein dateibasierter Store:** Der Zwei-Kontext-Test braucht echte Transaktionsgrenzen. Ein
/// zweiter Kontext liest, während der Heiler seine Änderungen nur vorgemerkt hat; im Speicher-Store
/// teilten sich beide Kontexte keine Isolation, auf die man sich beim Lesen verlassen dürfte.
@Suite struct GroupRowSwapTests {
    private struct Store {
        let container: ModelContainer
        let directory: URL
        func remove() { try? FileManager.default.removeItem(at: directory) }
    }

    private func makeFileStore() throws -> Store {
        let directory = URL.temporaryDirectory.appending(path: "group-swap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let container = try ModelContainer(
            for: ModelContainerFactory.fullSchema,
            configurations: ModelContainerFactory.makeSyncedConfiguration(
                syncEnabled: false, url: directory.appending(path: "synced.store")
            ),
            ModelContainerFactory.makeLocalConfiguration(url: directory.appending(path: "local.store"))
        )
        return Store(container: container, directory: directory)
    }

    private struct Row: Equatable {
        let title: String?
        let count: Int
        let adult: Int
    }

    private func rows(_ container: ModelContainer, kind: ChannelKind) throws -> [Row] {
        try ModelContext(container).fetch(FetchDescriptor<CachedChannelGroup>())
            .filter { $0.kindRawValue == kind.rawValue }
            .map { Row(title: $0.groupTitle, count: $0.channelCount, adult: $0.adultChannelCount) }
            .sorted { ($0.title ?? "") < ($1.title ?? "") }
    }

    private func sorted(_ summaries: [ChannelGroupSummary]) -> [Row] {
        summaries.map { Row(title: $0.groupTitle, count: $0.channelCount, adult: $0.adultChannelCount) }
            .sorted { ($0.title ?? "") < ($1.title ?? "") }
    }

    // MARK: - Gruppen-Heiler

    /// Live-Bestand: „Mix" 3 Kanäle (Altzeile sagt 4, davon 4 erwachsen), „Gleich" 2 Kanäle (Altzeile
    /// 2/1), „Dublette" 2 Kanäle (zwei Altzeilen, eine erkannt), „Neu" 1 Kanal ohne Altzeile.
    private func seedLive(_ store: Store, sourceID: UUID, active: UUID) throws {
        let container = store.container
        try seedSource(sourceID: sourceID, in: container)
        let context = ModelContext(container)
        func add(_ group: String, _ count: Int) {
            for index in 0..<count {
                context.insert(CachedChannel(
                    streamID: "\(group)-\(index)", name: "\(group) \(index)", groupTitle: group,
                    kind: .live, sourceID: sourceID, generation: active
                ))
            }
        }
        add("Mix", 3); add("Gleich", 2); add("Dublette", 2); add("Neu", 1)
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date())
        meta.setActiveChannelGeneration(active, for: .live)
        context.insert(meta)
        func old(_ title: String, _ count: Int, _ adult: Int) {
            context.insert(CachedChannelGroup(
                sourceID: sourceID, kind: .live, groupTitle: title, channelCount: count,
                generation: active, adultChannelCount: adult
            ))
        }
        old("Mix", 4, 4); old("Gleich", 2, 1); old("Dublette", 2, 0); old("Dublette", 2, 2)
        // Fremde Generation: darf der Austausch nie anfassen.
        context.insert(CachedChannelGroup(
            sourceID: sourceID, kind: .live, groupTitle: "Fremd", channelCount: 9, generation: UUID()
        ))
        try context.save()
    }

    @Test func gruppenHeilerZweiterKontextSiehtVorDemSpeichernAlteDanachNeueZeilen() async throws {
        let store = try makeFileStore()
        defer { store.remove() }
        let (sourceID, active) = (UUID(), UUID())
        try seedLive(store, sourceID: sourceID, active: active)
        let before = try rows(store.container, kind: .live)
        let container = store.container
        let seenBeforeSave = Mutex<[Row]?>(nil)
        let repo = ChannelCacheRepository.make(modelContainer: container)
        await repo.setFailBeforeGroupSaveForTest {
            // Läuft synchron zwischen Vormerkung und `save()` auf dem Heiler-Kontext.
            seenBeforeSave.withLock { $0 = try? ModelContext(container).fetch(FetchDescriptor<CachedChannelGroup>())
                .filter { $0.kindRawValue == ChannelKind.live.rawValue }
                .map { Row(title: $0.groupTitle, count: $0.channelCount, adult: $0.adultChannelCount) }
                .sorted { ($0.title ?? "") < ($1.title ?? "") } }
        }
        let returned = try await repo.healForTest(sourceID: sourceID, kind: .live)

        let during = try #require(seenBeforeSave.withLock { $0 })
        #expect(during == before, "vor dem save() sieht ein zweiter Kontext unverändert die alten Zeilen")
        #expect(!during.isEmpty)
        let after = try rows(store.container, kind: .live)
        #expect(!after.isEmpty)
        #expect(after != before)
        // Die fremde Generation bleibt stehen.
        let foreign = try ModelContext(container).fetch(FetchDescriptor<CachedChannelGroup>())
            .filter { $0.groupTitle == "Fremd" }
        #expect(foreign.count == 1)
        // A2: erstes Rückgabeergebnis == spätere Neulesung (der Fremdzeile-Filter: nur aktive Generation).
        let activeRows = try ModelContext(container).fetch(FetchDescriptor<CachedChannelGroup>())
            .filter { $0.generation == active }
            .map { Row(title: $0.groupTitle, count: $0.channelCount, adult: $0.adultChannelCount) }
        #expect(sorted(returned) == activeRows.sorted { ($0.title ?? "") < ($1.title ?? "") })
    }

    @Test func gruppenHeilerErkennungsUrteilBleibtUeberDieHeilung() async throws {
        let store = try makeFileStore()
        defer { store.remove() }
        let (sourceID, active) = (UUID(), UUID())
        try seedLive(store, sourceID: sourceID, active: active)
        let repo = ChannelCacheRepository.make(modelContainer: store.container)
        let returned = try await repo.healForTest(sourceID: sourceID, kind: .live)

        let byTitle = Dictionary(uniqueKeysWithValues: sorted(returned).map { ($0.title ?? "", $0) })
        #expect(byTitle["Mix"] == Row(title: "Mix", count: 3, adult: 3), "Größe geändert, war erkannt: Mehrheit")
        #expect(byTitle["Gleich"] == Row(title: "Gleich", count: 2, adult: 1), "Größe gleich: genauer Altwert")
        #expect(byTitle["Dublette"] == Row(title: "Dublette", count: 2, adult: 2), "eine erkannte Zeile genügt")
        #expect(byTitle["Neu"] == Row(title: "Neu", count: 1, adult: 0))
        // Und es gibt nach der Heilung genau eine Zeile je Kategorie der aktiven Generation.
        let persisted = try ModelContext(store.container).fetch(FetchDescriptor<CachedChannelGroup>())
            .filter { $0.generation == active }
        #expect(persisted.count == 4)
    }

    @Test func gruppenHeilerNichtErkannteKategorieMitGeaenderterGroesseBleibtUnerkannt() async throws {
        let store = try makeFileStore()
        defer { store.remove() }
        let (sourceID, active) = (UUID(), UUID())
        try seedLive(store, sourceID: sourceID, active: active)
        // „Gleich" wird größer: Altzeile 2/1 war nicht erkannt → bleibt 0.
        let context = ModelContext(store.container)
        context.insert(CachedChannel(
            streamID: "Gleich-9", name: "x", groupTitle: "Gleich", kind: .live, sourceID: sourceID, generation: active
        ))
        try context.save()
        let repo = ChannelCacheRepository.make(modelContainer: store.container)
        let returned = try await repo.healForTest(sourceID: sourceID, kind: .live)
        #expect(returned.first { $0.groupTitle == "Gleich" }?.adultChannelCount == 0)
    }

    private struct Boom: Error {}

    @Test func gruppenHeilerFehlerVorDemSpeichernLaesstAlteZeilenUndSchreibtNichtMit() async throws {
        let store = try makeFileStore()
        defer { store.remove() }
        let (sourceID, active) = (UUID(), UUID())
        try seedLive(store, sourceID: sourceID, active: active)
        let before = try rows(store.container, kind: .live)
        let repo = ChannelCacheRepository.make(modelContainer: store.container)
        await repo.setFailBeforeGroupSaveForTest { throw Boom() }
        await #expect(throws: Boom.self) { try await repo.healForTest(sourceID: sourceID, kind: .live) }
        #expect(try rows(store.container, kind: .live) == before)

        // Ein sachfremdes Speichern auf demselben langlebigen Kontext darf die Vormerkung nicht mitschreiben.
        await repo.setFailBeforeGroupSaveForTest(nil)
        let other = UUID()
        try seedSource(sourceID: other, in: store.container)
        try await repo.replaceChannelGroups(
            sourceID: other, scopedKind: .live, channels: [], generation: UUID()
        )
        #expect(try rows(store.container, kind: .live) == before)
    }

    // MARK: - Serien-Heiler

    private func seedSeries(_ store: Store, sourceID: UUID) throws {
        try seedSource(sourceID: sourceID, in: store.container)
        let context = ModelContext(store.container)
        let episodes = [
            ("w1", "The Walking Dead S01 E01"), ("w2", "The Walking Dead S01 E02"),
            ("w3", "Better Call Saul S02 E03")
        ]
        for (offset, (streamID, name)) in episodes.enumerated() {
            context.insert(CachedChannel(
                streamID: streamID, name: name, groupTitle: "Serien Top", kind: .series, sourceID: sourceID,
                normalizedStreamKey: "key-\(streamID)", seriesKey: name.lowercased(), importOrder: offset
            ))
        }
        // Altzeile: 3 (Episoden), als erwachsen erkannt. Nach dem Heal zählt sie 2 Serien → Mehrheit.
        context.insert(CachedChannelGroup(
            sourceID: sourceID, kind: .series, groupTitle: "Serien Top", channelCount: 3, adultChannelCount: 3
        ))
        try context.save()
    }

    @Test func serienHeilerZweiterKontextSiehtVorDemSpeichernAlteDanachNeueZeilenUndUrteilBleibt() async throws {
        let store = try makeFileStore()
        defer { store.remove() }
        let sourceID = UUID()
        try seedSeries(store, sourceID: sourceID)
        let before = try rows(store.container, kind: .series)
        #expect(before == [Row(title: "Serien Top", count: 3, adult: 3)])
        let container = store.container
        let seen = Mutex<[Row]?>(nil)
        let repo = ChannelCacheRepository.make(modelContainer: container)
        await repo.setFailBeforeGroupSaveForTest {
            seen.withLock { $0 = try? ModelContext(container).fetch(FetchDescriptor<CachedChannelGroup>())
                .map { Row(title: $0.groupTitle, count: $0.channelCount, adult: $0.adultChannelCount) } }
        }
        try await repo.healSeriesDirectoryIfNeeded(sourceIDs: [sourceID])
        #expect(seen.withLock { $0 } == before)
        #expect(try rows(store.container, kind: .series) == [Row(title: "Serien Top", count: 2, adult: 2)])
    }

    @Test func serienHeilerFehlerVorDemSpeichernSchreibtVormerkungenNichtMit() async throws {
        let store = try makeFileStore()
        defer { store.remove() }
        let sourceID = UUID()
        try seedSeries(store, sourceID: sourceID)
        let repo = ChannelCacheRepository.make(modelContainer: store.container)
        await repo.setFailBeforeGroupSaveForTest { throw Boom() }
        await #expect(throws: Boom.self) {
            try await repo.healSeriesDirectoryIfNeeded(sourceIDs: [sourceID])
        }
        await repo.setFailBeforeGroupSaveForTest(nil)
        let other = UUID()
        try seedSource(sourceID: other, in: store.container)
        try await repo.replaceChannelGroups(
            sourceID: other, scopedKind: .live, channels: [], generation: UUID()
        )
        // Weder neue Verzeichniszeilen noch Stempel noch getauschte Gruppenzeilen wurden mitgeschrieben.
        #expect(try rows(store.container, kind: .series) == [Row(title: "Serien Top", count: 3, adult: 3)])
        let derivations = try ModelContext(store.container).fetch(FetchDescriptor<CachedSeriesDerivation>())
        #expect(derivations.isEmpty)
        #expect(try ModelContext(store.container).fetch(FetchDescriptor<CachedSeries>()).isEmpty)
    }

    /// Die alten Verzeichniszeilen werden nur vorgemerkt gelöscht. Scheitert
    /// der Abschluss, bleiben sie samt `firstSeenAt` stehen — der nächste Lauf trägt sie weiter.
    @Test func serienHeilerFehlerVorDemSpeichernLaesstAlteVerzeichniszeilenSamtStempelStehen() async throws {
        let store = try makeFileStore()
        defer { store.remove() }
        let sourceID = UUID()
        try seedSeries(store, sourceID: sourceID)
        let seenAt = Date(timeIntervalSince1970: 1_700_000_000)
        let context = ModelContext(store.container)
        context.insert(CachedSeries(
            sourceID: sourceID, groupTitle: "Serien Top", seriesKey: "the walking dead",
            displayTitle: "The Walking Dead", sortTitle: "The Walking Dead", logoURL: nil,
            episodeCount: 2, importOrder: 0, firstSeenAt: seenAt, generation: nil, plot: nil
        ))
        try context.save()
        let repo = ChannelCacheRepository.make(modelContainer: store.container)
        await repo.setFailBeforeGroupSaveForTest { throw Boom() }
        await #expect(throws: Boom.self) {
            try await repo.healSeriesDirectoryIfNeeded(sourceIDs: [sourceID])
        }
        let remaining = try ModelContext(store.container).fetch(FetchDescriptor<CachedSeries>())
        #expect(remaining.map(\.seriesKey) == ["the walking dead"])
        #expect(remaining.first?.firstSeenAt == seenAt)
    }
}

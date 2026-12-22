import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// **Werkzeuge der Kennungslisten-Tests** (B-905 Stufe 2, Teil B).
///
/// Bestände mit gültiger Liste entstehen auf zwei Wegen: über die echten Importwege des Repositorys
/// (Sammler an der Einfügestelle, Listenzeile in ②, Marke in ③) oder — wo ein Test etwas braucht, das
/// kein Produktionsweg schreibt, etwa eine Rohkennung in einer Generation — über `swapWithList`. Auch
/// dort entsteht die Liste über **Sammler und Kodierer des Produktionscodes**; nur die Marke setzt die
/// Naht selbst (Plan §21.8).
enum ChannelListStoreEdits {
    /// Ein Umschwenk in Kurzform **mit** Liste: Zeilen unter einer neuen Generation (Kennungen genau wie
    /// übergeben, auch roh), Namen, die Listenzeile aus dem Produktions-Sammler, dann Marker und Marke
    /// auf allen Meta-Zeilen des Bestands — alles in einem Speichervorgang.
    @discardableResult
    static func swapWithList(
        _ storeID: UUID, _ shows: [ReadOrderShow], names: [(name: String, id: String)] = [],
        in container: ModelContainer
    ) throws -> UUID {
        let generation = UUID()
        let context = ModelContext(container)
        var collector = EPGChannelListCollector()
        for show in shows {
            let row = CachedProgramme(
                channelTvgID: show.id, title: show.title, desc: show.desc, start: EPGReadOrderFixture.at(show.from),
                stop: EPGReadOrderFixture.at(show.to), sourceID: storeID, generation: generation
            )
            context.insert(row)
            collector.note(row.channelTvgID, stop: row.stop)
        }
        for entry in names {
            context.insert(CachedEPGChannelName(
                displayName: CachedEPGChannelName.canonical(entry.name) ?? entry.name,
                channelTvgID: entry.id, sourceID: storeID, generation: generation
            ))
        }
        let payload = try #require(collector.payload())
        context.insert(CachedEPGChannelList(
            sourceID: storeID, generation: generation, formatVersion: payload.formatVersion,
            entryCount: payload.entryCount, entries: payload.entries
        ))
        let rows = try context.fetch(FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == storeID }))
        if rows.isEmpty {
            let meta = CachedSourceMeta(
                sourceID: storeID, lastRefreshedAt: CachedSourceMeta.neverRefreshed, activeProgrammeGeneration: generation
            )
            meta.programmeChannelListGeneration = generation
            context.insert(meta)
        }
        for row in rows {
            row.activeProgrammeGeneration = generation
            row.programmeChannelListGeneration = generation
        }
        try context.save()
        return generation
    }

    /// Setzt oder leert die Listenmarke aller Meta-Zeilen eines Bestands (fremder Kontext).
    static func setMark(_ mark: UUID?, of storeID: UUID, in container: ModelContainer) throws {
        let context = ModelContext(container)
        for row in try context.fetch(FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == storeID })) {
            row.programmeChannelListGeneration = mark
        }
        try context.save()
    }

    /// Die Marke der Zeile, die der Leser wählt — über einen frischen Kontext.
    static func mark(of storeID: UUID, in container: ModelContainer) throws -> UUID? {
        try SourceMetaSelection.selectMetaRow(for: .programme, sourceID: storeID, in: ModelContext(container))?
            .programmeChannelListGeneration
    }

    /// Alle Listenzeilen eines Bestands — über einen frischen Kontext.
    static func lists(of storeID: UUID, in container: ModelContainer) throws -> [CachedEPGChannelList] {
        try ModelContext(container).fetch(
            FetchDescriptor<CachedEPGChannelList>(predicate: #Predicate { $0.sourceID == storeID })
        )
    }

    /// Ist die Liste des Bestands gültig (Marke gleich Marker der gewählten Zeile, genau eine Zeile)?
    static func hasValidList(_ storeID: UUID, in container: ModelContainer) throws -> Bool {
        let context = ModelContext(container)
        guard let meta = try SourceMetaSelection.selectMetaRow(for: .programme, sourceID: storeID, in: context),
              let generation = meta.activeProgrammeGeneration, meta.programmeChannelListGeneration == generation
        else { return false }
        return try context.fetch(ProgrammeFetch.channelList(sourceID: storeID, generation: generation)).count == 1
    }
}

/// Ein **dateigestützter** Container mit genau den Configurations der App, an einem Wegwerf-Ort. Die
/// Marke muss aus einem zweiten und aus einem schon benutzten Kontext sichtbar sein — das belegt nur
/// ein echter Store, kein In-Memory-Speicher.
final class FileBackedStore {
    let directory: URL
    let container: ModelContainer

    init() throws {
        directory = URL.temporaryDirectory.appending(path: "b905-list-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        container = try ModelContainer(
            for: ModelContainerFactory.fullSchema,
            configurations: ModelContainerFactory.makeSyncedConfiguration(
                syncEnabled: false, url: directory.appending(path: "synced.store")
            ),
            ModelContainerFactory.makeLocalConfiguration(url: directory.appending(path: "local.store"))
        )
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }
}

extension EPGReadOrderFixture {
    /// Jetzt/Gleich eines Senders über die **Seitenlesung** — nur sie (und das Raster) nutzt Kennungslisten;
    /// die Einzellesung des Players nimmt den Weg aus PR 3.
    func pageNowNext(_ store: ProgrammeStore, _ lookup: LiveProgrammeLayout.ChannelLookup) async throws -> NowNext {
        try await store.nowNextBatch(lookups: [lookup], sourceID: playlist, at: Self.t0).results[lookup]
            ?? NowNext(now: nil, next: nil)
    }

    func pageTitle(_ store: ProgrammeStore, _ id: String) async throws -> String? {
        try await pageNowNext(store, lookup(id)).now?.title
    }
}

extension ProgrammeStore {
    /// Der Schnappschuss, den der nächste Leseversuch sähe — nur für Tests (ohne die Zähler zu ändern).
    func listedStoresForTesting(playlist: UUID) throws -> Set<EPGReadStore> {
        let (queries, attempts) = (readQueryCount, readAttemptCount)
        defer { (readQueryCount, readAttemptCount) = (queries, attempts) }
        return try readSnapshot(playlist: playlist).listedStores
    }
}

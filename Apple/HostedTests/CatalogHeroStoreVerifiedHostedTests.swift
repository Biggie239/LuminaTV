import Foundation
import SwiftData
import Testing
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

// B-980: Nach einem Import oder einer geänderten Kategorienwahl erscheint die gespeicherte Bühne
// sofort, aber nur mit Plätzen, die im aktuellen Katalog noch stehen und erlaubt sind. Der Neubau
// läuft still und erscheint beim nächsten Aufruf. Welche Zeilen gelten, prüft das Paket
// (`CatalogHeroStoredCheckTests`); hier geht es um die Verdrahtung im Speicher.

@Suite("CatalogHeroStore · Geprüft ausleihen", .timeLimit(.minutes(1)))
@MainActor
struct CatalogHeroStoreVerifiedHostedTests {
    private let bed = HeroStoreBed()

    /// Ein Katalog mit zwei Filmen, dessen Bühne schon als Datei liegt.
    private struct Saved {
        let container: ModelContainer
        let sourceID: UUID
        let meta: CachedSourceMeta
        let directory: URL

        var files: CatalogHeroFileStore { CatalogHeroFileStore(directoryURL: directory) }
        func cleanUp() { try? FileManager.default.removeItem(at: directory) }
    }

    private func insert(
        _ id: String, group: String = "Kino", generation: UUID, daysAgo: Double, into saved: Saved
    ) throws {
        let film = try bed.insertMovie(
            saved.container, streamID: id, name: "Film \(id)", sourceID: saved.sourceID, group: group,
            logoURL: "https://anbieter.test/\(id).jpg", firstSeenDaysAgo: daysAgo
        )
        film.generation = generation
        try saved.container.mainContext.save()
    }

    private func savedStage() async throws -> Saved {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        let generation = UUID()
        try bed.insertSource(container, id: sourceID)
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date())
        meta.setActiveChannelGeneration(generation, for: .vod)
        container.mainContext.insert(meta)
        let saved = Saved(
            container: container, sourceID: sourceID, meta: meta, directory: bed.makeTemporaryDirectory()
        )
        try insert("A", generation: generation, daysAgo: 2, into: saved)
        try insert("B", group: "Spezial", generation: generation, daysAgo: 3, into: saved)
        let slides = await bed.makeStore(container, fileStore: saved.files)
            .slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        #expect(slides.map(\.title) == ["Film A", "Film B"])
        return saved
    }

    /// Ein Import: neue Generation mit den genannten Filmen, der Marker zeigt danach auf sie.
    private func reimport(_ ids: [String], groups: [String] = [], into saved: Saved) throws {
        let generation = UUID()
        for (index, id) in ids.enumerated() {
            let group = groups.indices.contains(index) ? groups[index] : "Kino"
            try insert(id, group: group, generation: generation, daysAgo: Double(index) + 1, into: saved)
        }
        saved.meta.setActiveChannelGeneration(generation, for: .vod)
        try saved.container.mainContext.save()
    }

    private func heldStore(_ saved: Saved, _ held: HeldBuild) -> CatalogHeroStore {
        bed.makeStore(saved.container, fileStore: saved.files, prefetchPoster: { _, _, _ in
            held.enteredSignal.yield(())
            for await _ in held.release { break }
        })
    }

    private func waitUntilIdle(_ store: CatalogHeroStore) async {
        while !store.activeWork.isEmpty { await Task.yield() }
    }

    private func hidden(_ group: String, _ saved: Saved) -> Set<HiddenGroupKey> {
        [HiddenGroupKey(sourceID: saved.sourceID, kind: .vod, groupTitle: group)]
    }

    @Test func nachEinemImportStehtDieBuehneSofortOhneVerschwundeneTitel() async throws {
        let saved = try await savedStage()
        defer { saved.cleanUp() }
        try reimport(["C", "A"], into: saved)   // B ist fort, C ist neu
        let held = HeldBuild()
        defer { held.finish() }
        let store = heldStore(saved, held)

        // Kehrt zurück, OBWOHL der Neubau noch angehalten ist.
        let sofort = await store.slides(sourceID: saved.sourceID, kind: .vod, hiddenGroupKeys: [])
        let reached = await held.waitUntilHeld()

        #expect(reached)
        #expect(sofort.map(\.title) == ["Film A"])
        #expect(store.memo.isEmpty)

        held.finish()
        await waitUntilIdle(store)
        let danach = await store.slides(sourceID: saved.sourceID, kind: .vod, hiddenGroupKeys: [])
        #expect(danach.map(\.title) == ["Film C", "Film A"])
        let datei = await saved.files.stored(sourceID: saved.sourceID, kind: .vod)
        #expect(datei?.slides.map(\.title) == ["Film C", "Film A"])
    }

    @Test func eineNeuAusgeblendeteKategorieFehltSchonInDerSofortigenBuehne() async throws {
        let saved = try await savedStage()
        defer { saved.cleanUp() }
        let held = HeldBuild()
        defer { held.finish() }
        let store = heldStore(saved, held)

        let sofort = await store.slides(
            sourceID: saved.sourceID, kind: .vod, hiddenGroupKeys: hidden("Spezial", saved)
        )
        let reached = await held.waitUntilHeld()

        #expect(reached)
        #expect(sofort.map(\.title) == ["Film A"])
        held.finish()
        await waitUntilIdle(store)
    }

    @Test func eineNeueStartkategorieZeigtErstDenAltenDannDenNeuenStand() async throws {
        let saved = try await savedStage()
        defer { saved.cleanUp() }
        let store = bed.makeStore(saved.container, fileStore: saved.files)

        let sofort = await store.slides(
            sourceID: saved.sourceID, kind: .vod, hiddenGroupKeys: [], startGroupTitles: ["Spezial"]
        )
        await waitUntilIdle(store)
        let danach = await store.slides(
            sourceID: saved.sourceID, kind: .vod, hiddenGroupKeys: [], startGroupTitles: ["Spezial"]
        )

        #expect(sofort.map(\.title) == ["Film A", "Film B"])
        #expect(danach.map(\.title) == ["Film B"])
    }

    /// Kein gespeicherter Titel übrig: Es wird gewartet und frisch gebaut, nie Überholtes gezeigt.
    @Test func bleibtKeinPlatzUebrigWirdFrischGebaut() async throws {
        let saved = try await savedStage()
        defer { saved.cleanUp() }
        try reimport(["C"], into: saved)
        let store = bed.makeStore(saved.container, fileStore: saved.files)

        let slides = await store.slides(sourceID: saved.sourceID, kind: .vod, hiddenGroupKeys: [])

        #expect(slides.map(\.title) == ["Film C"])
        #expect(store.lent.isEmpty)
    }

    /// Ein geänderter Sperrstand leiht nie aus, auch wenn jeder Titel noch erlaubt wäre.
    @Test func einAndererSperrstandLeihtNichtsAus() async throws {
        let saved = try await savedStage()
        defer { saved.cleanUp() }
        let list = try #require(ContentLockList(
            locksRecognizedAdult: false,
            lockedGroups: [HiddenGroupKey(sourceID: saved.sourceID, kind: .vod, groupTitle: "Spezial")]
        ))
        let store = bed.makeStore(saved.container, fileStore: saved.files)

        let slides = await store.slides(
            sourceID: saved.sourceID, kind: .vod, hiddenGroupKeys: [], locks: .enforced(list)
        )

        #expect(slides.map(\.title) == ["Film A"])
        #expect(store.lent.isEmpty)
        #expect(store.activeWork.isEmpty)
    }

    /// Schwenkt ein Import zwischen Schlüssel und Prüfung um, gehört die Prüfung nicht zu diesem
    /// Schlüssel: nichts wird ausgeliehen.
    @Test func einImportZwischenSchluesselUndPruefungLeihtNichtsAus() async throws {
        let saved = try await savedStage()
        defer { saved.cleanUp() }
        try reimport(["A"], into: saved)
        let later = UUID()
        try insert("A", generation: later, daysAgo: 1, into: saved)
        let store = bed.makeStore(
            saved.container, fileStore: saved.files,
            readStored: { files, sourceID, kind in
                let file = await files.stored(sourceID: sourceID, kind: kind)
                await MainActor.run {
                    saved.meta.setActiveChannelGeneration(later, for: .vod)
                    try? saved.container.mainContext.save()
                }
                return file
            }
        )

        _ = await store.slides(sourceID: saved.sourceID, kind: .vod, hiddenGroupKeys: [])

        #expect(store.lent.isEmpty)
        #expect(store.activeWork.isEmpty)
    }

    /// Wird die Quelle während der Prüfung gelöscht, erscheint nichts (Epoche nach dem `await`).
    @Test func eineWaehrendDerPruefungGeloeschteQuelleLeihtNichtsAus() async throws {
        let saved = try await savedStage()
        defer { saved.cleanUp() }
        try reimport(["A"], into: saved)
        var store: CatalogHeroStore?
        let built = bed.makeStore(
            saved.container, fileStore: saved.files,
            readStored: { files, sourceID, kind in
                let file = await files.stored(sourceID: sourceID, kind: kind)
                await MainActor.run {
                    let context = saved.container.mainContext
                    for source in (try? context.fetch(FetchDescriptor<Source>())) ?? [] { context.delete(source) }
                    try? context.save()
                }
                await store?.reconcile()
                return file
            }
        )
        store = built

        let slides = await built.slides(sourceID: saved.sourceID, kind: .vod, hiddenGroupKeys: [])

        #expect(slides.isEmpty)
        #expect(built.lent.isEmpty)
        #expect(built.memo.isEmpty)
    }

    /// Ergibt der aktuelle Stand einen leeren Kopf, verschwindet die Datei: Sonst zeigte jeder Start
    /// die überholten Plätze erneut.
    @Test func einLeererNeubauRaeumtDieUeberholteDatei() async throws {
        let saved = try await savedStage()
        defer { saved.cleanUp() }
        let store = bed.makeStore(saved.container, fileStore: saved.files)

        let sofort = await store.slides(
            sourceID: saved.sourceID, kind: .vod, hiddenGroupKeys: [], startGroupTitles: []
        )
        await waitUntilIdle(store)

        #expect(sofort.count == 2)
        #expect(await saved.files.stored(sourceID: saved.sourceID, kind: .vod) == nil)
    }
}

// MARK: - Nur der gültige, jüngste Auftrag zeigt und verändert

extension CatalogHeroStoreVerifiedHostedTests {
    /// Der Import schwenkt um, **nachdem** die Prüfung ihre Zeilen gelesen hat: Der darin entfernte
    /// Titel erscheint nicht, der zweite Versuch prüft gegen den neuen Katalog.
    @Test func einImportNachDerPruefungZeigtKeinenEntferntenTitel() async throws {
        let saved = try await savedStage()
        defer { saved.cleanUp() }
        try reimport(["A", "B"], groups: ["Kino", "Spezial"], into: saved)
        var reads = 0
        let store = bed.makeStore(
            saved.container, fileStore: saved.files,
            readStoredRows: { container, key, wanted, locks in
                let rows = try await CatalogHeroStore.currentRows(container, key, wanted, locks)
                try await MainActor.run {
                    reads += 1
                    guard reads == 1 else { return }
                    try reimport(["A"], into: saved)
                    DetailCatalogGeneration.shared.bump(sourceID: saved.sourceID)
                }
                return rows
            }
        )

        let slides = await store.slides(sourceID: saved.sourceID, kind: .vod, hiddenGroupKeys: [])

        #expect(reads == 2)
        #expect(slides.map(\.title) == ["Film A"])
        await waitUntilIdle(store)
    }

    /// Ein abgebrochener Aufruf leiht nichts aus und stößt keinen Neubau an.
    @Test func einAbbruchWaehrendDerPruefungStartetNichts() async throws {
        let saved = try await savedStage()
        defer { saved.cleanUp() }
        try reimport(["A"], into: saved)
        var call: Task<[CatalogHeroSlideModel], Never>?
        let store = bed.makeStore(
            saved.container, fileStore: saved.files,
            readStoredRows: { container, key, wanted, locks in
                let rows = try await CatalogHeroStore.currentRows(container, key, wanted, locks)
                await MainActor.run { call?.cancel() }
                return rows
            }
        )
        call = Task { await store.slides(sourceID: saved.sourceID, kind: .vod, hiddenGroupKeys: []) }

        let slides = await call?.value

        #expect(slides == [])
        #expect(store.lent.isEmpty)
        #expect(store.buildTask.isEmpty)
        #expect(store.activeWork.isEmpty)
    }

    /// „Nicht lesbar“ ist nicht „leer“: Datei und Wiederholbarkeit bleiben, bei Fehler wie Abbruch.
    @Test(arguments: [false, true])
    func einGescheiterterScanLaesstDateiUndNaechstenVersuchStehen(cancelled: Bool) async throws {
        struct ScanFailure: Error {}
        let saved = try await savedStage()
        defer { saved.cleanUp() }
        try reimport(["C", "A"], into: saved)
        var scans = 0
        let store = bed.makeStore(
            saved.container, fileStore: saved.files,
            readRecentAdditions: { container, scan in
                let first = await MainActor.run { scans += 1; return scans == 1 }
                if first {
                    if cancelled { throw CancellationError() }
                    throw ScanFailure()
                }
                return try await CatalogHeroStore.scanRecentAdditions(container, scan)
            }
        )

        let sofort = await store.slides(sourceID: saved.sourceID, kind: .vod, hiddenGroupKeys: [])
        await waitUntilIdle(store)

        #expect(sofort.map(\.title) == ["Film A"])
        #expect(store.memo.isEmpty)
        #expect(await saved.files.stored(sourceID: saved.sourceID, kind: .vod)?.slides.count == 2)

        _ = await store.slides(sourceID: saved.sourceID, kind: .vod, hiddenGroupKeys: [])
        await waitUntilIdle(store)
        let danach = await store.slides(sourceID: saved.sourceID, kind: .vod, hiddenGroupKeys: [])
        #expect(danach.map(\.title) == ["Film C", "Film A"])
    }

    /// Ein alter Aufbau (leer oder gefüllt) endet nach einem jüngeren: Die jüngere Datei bleibt.
    @Test(arguments: [[String?](), ["Kino"]])
    func einVerspaeteterAlterAufbauVeraendertDieJuengereDateiNicht(alteWahl: [String?]) async throws {
        let saved = try await savedStage()
        defer { saved.cleanUp() }
        let held = HeldBuild()
        defer { held.finish() }
        var scans = 0
        let store = bed.makeStore(
            saved.container, fileStore: saved.files,
            readRecentAdditions: { container, scan in
                if await MainActor.run(body: { scans += 1; return scans == 1 }) {
                    held.enteredSignal.yield(())
                    for await _ in held.release { break }
                }
                return try await CatalogHeroStore.scanRecentAdditions(container, scan)
            }
        )

        _ = await store.slides(sourceID: saved.sourceID, kind: .vod, hiddenGroupKeys: [], startGroupTitles: alteWahl)
        #expect(await held.waitUntilHeld())
        _ = await store.slides(sourceID: saved.sourceID, kind: .vod, hiddenGroupKeys: [], startGroupTitles: ["Spezial"])
        while store.activeWork[saved.sourceID] != 1 { await Task.yield() }   // der jüngere ist fertig
        #expect(await saved.files.stored(sourceID: saved.sourceID, kind: .vod)?.slides.map(\.title) == ["Film B"])

        held.finish()
        await waitUntilIdle(store)

        #expect(await saved.files.stored(sourceID: saved.sourceID, kind: .vod)?.slides.map(\.title) == ["Film B"])
    }

    /// Der Import schwenkt um, **während** der Schlüssel gelesen wird. Die Lesung liefert noch
    /// die alte Generation, die gespeicherte Datei sähe also frisch aus. Gezeigt wird trotzdem nur der
    /// neue Katalog — für jeden Rückgabeweg, auch für die frische Datei und das Memo.
    @Test func einImportWaehrendDerSchluessellesungZeigtNieDenAltenStand() async throws {
        let saved = try await savedStage()
        defer { saved.cleanUp() }
        var reads = 0
        let store = bed.makeStore(
            saved.container, fileStore: saved.files,
            readDurableState: { container, sourceID, kind in
                let state = try await CatalogDurableStateReader.read(
                    modelContainer: container, sourceID: sourceID, kind: kind
                )
                try await MainActor.run {
                    reads += 1
                    guard reads == 1 else { return }
                    try reimport(["A"], into: saved)
                    DetailCatalogGeneration.shared.bump(sourceID: saved.sourceID)
                }
                return state
            }
        )

        let slides = await store.slides(sourceID: saved.sourceID, kind: .vod, hiddenGroupKeys: [])
        await waitUntilIdle(store)
        let danach = await store.slides(sourceID: saved.sourceID, kind: .vod, hiddenGroupKeys: [])

        #expect(!slides.map(\.title).contains("Film B"))
        #expect(danach.map(\.title) == ["Film A"])
    }

    /// Der Import schwenkt um, während `settle` den Schlüssel nachliest. Der überholte (leere)
    /// Neubau verändert die Datei dann nicht und wird nicht gemerkt.
    @Test func einImportWaehrendDerNachpruefungLaesstDieDateiStehen() async throws {
        let saved = try await savedStage()
        defer { saved.cleanUp() }
        var reads = 0
        let store = bed.makeStore(
            saved.container, fileStore: saved.files,
            readDurableState: { container, sourceID, kind in
                let state = try await CatalogDurableStateReader.read(
                    modelContainer: container, sourceID: sourceID, kind: kind
                )
                try await MainActor.run {
                    reads += 1
                    guard reads == 2 else { return }   // 1 = Schlüssel, 2 = Nachprüfung
                    try reimport(["A", "B"], groups: ["Kino", "Spezial"], into: saved)
                    DetailCatalogGeneration.shared.bump(sourceID: saved.sourceID)
                }
                return state
            }
        )

        _ = await store.slides(
            sourceID: saved.sourceID, kind: .vod, hiddenGroupKeys: [], startGroupTitles: []
        )
        await waitUntilIdle(store)

        #expect(reads >= 2)
        #expect(store.memo.isEmpty)
        #expect(await saved.files.stored(sourceID: saved.sourceID, kind: .vod)?.slides.count == 2)
    }
}

import Foundation
import Testing
import IPTVModels
@testable import IPTVMetadata

@Suite("CatalogHeroFileStore")
struct CatalogHeroFileStoreTests {
    private func makeStore() -> (store: CatalogHeroFileStore, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "catalog-hero-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        return (CatalogHeroFileStore(directoryURL: directory), directory)
    }

    private func fileNames(in directory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
    }

    @Test func hinUndRueckwegLiefertDieselbenPlaetze() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = CatalogHeroTestSupport.key()
        let slides = [CatalogHeroTestSupport.slide("a"), CatalogHeroTestSupport.slide("b")]

        try await store.write(slides: slides, key: key)

        #expect(await store.read(key: key) == slides)
        #expect(fileNames(in: directory) == ["catalog-hero-v7-\(key.sourceID.uuidString)-vod.json"])
    }

    @Test func fehlendeDateiLiefertNil() async {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        #expect(await store.read(key: CatalogHeroTestSupport.key()) == nil)
    }

    @Test func kaputteDateiLiefertNil() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = CatalogHeroTestSupport.key()
        try await store.write(slides: [CatalogHeroTestSupport.slide("a")], key: key)
        let file = directory.appending(path: "catalog-hero-v7-\(key.sourceID.uuidString)-vod.json")
        try Data("{ kein json".utf8).write(to: file)

        #expect(await store.read(key: key) == nil)
    }

    @Test func abweichenderSchluesselLiefertNil() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = CatalogHeroTestSupport.key()
        try await store.write(slides: [CatalogHeroTestSupport.slide("a")], key: key)
        let andereGeneration = CatalogHeroTestSupport.key(
            sourceID: key.sourceID, generation: UUID(), trendFetchedAt: key.trendFetchedAt
        )

        #expect(await store.read(key: andereGeneration) == nil)
    }

    /// Beim Schreiben fallen nur die **eigenen** v1- und v2-Dateien weg. Fremde Dateien, Verzeichnisse und
    /// symbolische Links bleiben liegen — auch wenn ihr Name wie eine v1-Datei aussieht.
    @Test func beimSchreibenFaelltNurDieEigeneV1DateiWeg() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = FileManager.default
        let key = CatalogHeroTestSupport.key()
        // Eine gültige v1-Datei: aus einer echt geschriebenen Datei umbenannt.
        try await store.write(slides: [CatalogHeroTestSupport.slide("a")], key: key)
        let v3 = directory.appending(path: "catalog-hero-v7-\(key.sourceID.uuidString)-vod.json")
        let v1 = directory.appending(path: "catalog-hero-v1-\(key.sourceID.uuidString)-vod.json")
        try manager.moveItem(at: v3, to: v1)
        // Fremdes: Datei, unbekannte Fassung, Verzeichnis (mit Inhalt), Verzeichnis im v1-Namen,
        // Symlink im v1-Namen auf eine Datei außerhalb.
        let notiz = directory.appending(path: "notiz.txt")
        let v0 = directory.appending(path: "catalog-hero-v0-\(UUID().uuidString)-vod.json")
        let ordner = directory.appending(path: "ordner", directoryHint: .isDirectory)
        let v1Ordner = directory.appending(
            path: "catalog-hero-v1-\(UUID().uuidString)-series.json", directoryHint: .isDirectory
        )
        let ziel = manager.temporaryDirectory.appending(path: "catalog-hero-symlink-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: ziel) }
        let link = directory.appending(path: "catalog-hero-v1-\(UUID().uuidString)-vod.json")
        try Data("x".utf8).write(to: notiz)
        try Data("{}".utf8).write(to: v0)
        try manager.createDirectory(at: ordner, withIntermediateDirectories: true)
        try Data("y".utf8).write(to: ordner.appending(path: "innen.txt"))
        try manager.createDirectory(at: v1Ordner, withIntermediateDirectories: true)
        try Data("z".utf8).write(to: ziel)
        try manager.createSymbolicLink(at: link, withDestinationURL: ziel)

        #expect(await store.read(key: key) == nil)
        try await store.write(slides: [CatalogHeroTestSupport.slide("a")], key: key)

        #expect(fileNames(in: directory) == [
            v0.lastPathComponent, v1Ordner.lastPathComponent, link.lastPathComponent,
            v3.lastPathComponent, "notiz.txt", "ordner",
        ].sorted())
        #expect(!manager.fileExists(atPath: v1.path))
        #expect(manager.fileExists(atPath: ordner.appending(path: "innen.txt").path))
        #expect(manager.fileExists(atPath: ziel.path))
        #expect((try? manager.destinationOfSymbolicLink(atPath: link.path)) != nil)
    }

    /// B-822 PR 5a-2: v1-Dateien trugen TMDB-Wertungen. Auch mit sonst **gültigem, gleichem**
    /// Schlüssel und lesbarem Inhalt liest die aktuelle Fassung sie nicht mehr; der nächste
    /// Schreibvorgang räumt sie.
    @Test func eineV1DateiMitGueltigemSchluesselWirdNichtMehrGelesen() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = CatalogHeroTestSupport.key()
        try await store.write(slides: [CatalogHeroTestSupport.slide("a")], key: key)
        let current = directory.appending(path: "catalog-hero-v7-\(key.sourceID.uuidString)-vod.json")
        let legacy = directory.appending(path: "catalog-hero-v1-\(key.sourceID.uuidString)-vod.json")
        try FileManager.default.moveItem(at: current, to: legacy)

        #expect(await store.read(key: key) == nil)
        try await store.write(slides: [CatalogHeroTestSupport.slide("b")], key: key)

        #expect(fileNames(in: directory) == [current.lastPathComponent])
    }

    /// B-902 PR 4b: v4-Dateien tragen TheTVDB-Bilder. Auch mit sonst **gültigem, gleichem** Schlüssel
    /// liest die aktuelle Fassung sie nicht (auch nicht als Leihgabe bei geänderter Trendliste); der
    /// nächste Schreibvorgang räumt sie.
    @Test func eineV4DateiMitGueltigemSchluesselWirdNichtMehrGelesen() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = CatalogHeroTestSupport.key()
        try await store.write(slides: [CatalogHeroTestSupport.slide("a")], key: key)
        let current = directory.appending(path: "catalog-hero-v7-\(key.sourceID.uuidString)-vod.json")
        let legacy = directory.appending(path: "catalog-hero-v4-\(key.sourceID.uuidString)-vod.json")
        try FileManager.default.moveItem(at: current, to: legacy)

        #expect(await store.read(key: key) == nil)
        #expect(await store.read(key: CatalogHeroTestSupport.key(
            sourceID: key.sourceID, generation: key.catalogGeneration, trendFetchedAt: Date()
        )) == nil, "Auch nicht als Leihgabe bei geänderter Trendliste.")
        try await store.write(slides: [CatalogHeroTestSupport.slide("b")], key: key)

        #expect(fileNames(in: directory) == [current.lastPathComponent])
    }

    /// B-975: v5-Dateien tragen den Katalognamen statt des Titels der Detailseite.
    @Test func eineV5DateiMitGueltigemSchluesselWirdNichtMehrGelesen() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = CatalogHeroTestSupport.key()
        try await store.write(slides: [CatalogHeroTestSupport.slide("a")], key: key)
        let current = directory.appending(path: "catalog-hero-v7-\(key.sourceID.uuidString)-vod.json")
        let legacy = directory.appending(path: "catalog-hero-v6-\(key.sourceID.uuidString)-vod.json")
        try FileManager.default.moveItem(at: current, to: legacy)

        #expect(await store.read(key: key) == nil)
        try await store.write(slides: [CatalogHeroTestSupport.slide("b")], key: key)

        #expect(fileNames(in: directory) == [current.lastPathComponent])
    }

    /// Gerätetest 2026-10-15: v3-Dateien tragen Szenenbilder nach der alten Auswahl (nur `score`).
    /// Auch mit gültigem, gleichem Schlüssel liest die aktuelle Fassung sie nicht; der nächste
    /// Schreibvorgang räumt sie.
    @Test func eineV3DateiMitGueltigemSchluesselWirdNichtMehrGelesen() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = CatalogHeroTestSupport.key()
        try await store.write(slides: [CatalogHeroTestSupport.slide("a")], key: key)
        let current = directory.appending(path: "catalog-hero-v7-\(key.sourceID.uuidString)-vod.json")
        let legacy = directory.appending(path: "catalog-hero-v3-\(key.sourceID.uuidString)-vod.json")
        try FileManager.default.moveItem(at: current, to: legacy)

        #expect(await store.read(key: key) == nil)
        try await store.write(slides: [CatalogHeroTestSupport.slide("b")], key: key)

        #expect(fileNames(in: directory) == [current.lastPathComponent])
    }

    /// B-822 PR 5a-3: v2-Dateien tragen noch TMDB-Plakate und -Szenenbilder. Auch mit sonst
    /// **gültigem, gleichem** Schlüssel und lesbarem Inhalt liest die aktuelle Fassung sie nicht;
    /// der nächste Schreibvorgang räumt sie. Ohne diese Hebung liehe der Kopf eine v2-Datei bei
    /// geänderter Trendliste als `trendOnly` aus und zeigte die TMDB-Bilder sofort.
    @Test func eineV2DateiMitGueltigemSchluesselWirdNichtMehrGelesen() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = CatalogHeroTestSupport.key()
        try await store.write(slides: [CatalogHeroTestSupport.slide("a")], key: key)
        let current = directory.appending(path: "catalog-hero-v7-\(key.sourceID.uuidString)-vod.json")
        let legacy = directory.appending(path: "catalog-hero-v2-\(key.sourceID.uuidString)-vod.json")
        try FileManager.default.moveItem(at: current, to: legacy)

        #expect(await store.read(key: key) == nil)
        #expect(await store.read(key: CatalogHeroTestSupport.key(
            sourceID: key.sourceID, generation: key.catalogGeneration, trendFetchedAt: Date()
        )) == nil, "Auch nicht als Leihgabe bei geänderter Trendliste.")
        try await store.write(slides: [CatalogHeroTestSupport.slide("b")], key: key)

        #expect(fileNames(in: directory) == [current.lastPathComponent])
    }

    @Test func schreibenInEinUnbeschreibbaresVerzeichnisWirft() async throws {
        let blocker = FileManager.default.temporaryDirectory
            .appending(path: "catalog-hero-blocker-\(UUID().uuidString)")
        try Data().write(to: blocker)
        defer { try? FileManager.default.removeItem(at: blocker) }
        let store = CatalogHeroFileStore(directoryURL: blocker.appending(path: "CatalogHero"))

        await #expect(throws: CatalogHeroFileStoreError.self) {
            try await store.write(slides: [CatalogHeroTestSupport.slide("a")], key: CatalogHeroTestSupport.key())
        }
    }

    @Test func derDeckelVerdraengtDieAeltestenNachBuiltAt() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let basis = Date(timeIntervalSince1970: 1_700_000_000)
        var keys: [CatalogHeroCacheKey] = []
        for index in 0..<(CatalogHeroFileStore.maxFileCount + 2) {
            let key = CatalogHeroTestSupport.key()
            keys.append(key)
            // Absichtlich NICHT in Schreibreihenfolge der Zeit: gezählt wird `builtAt`.
            let builtAt = basis.addingTimeInterval(Double(index == 3 ? -100 : index))
            try await store.write(slides: [CatalogHeroTestSupport.slide("s\(index)")], key: key, builtAt: builtAt)
        }

        #expect(fileNames(in: directory).count == CatalogHeroFileStore.maxFileCount)
        // Index 3 (builtAt -100) und Index 0 (älteste Zeit danach) sind verdrängt.
        #expect(await store.read(key: keys[3]) == nil)
        #expect(await store.read(key: keys[0]) == nil)
        #expect(await store.read(key: keys[1]) != nil)
        #expect(await store.read(key: keys[keys.count - 1]) != nil)
    }

    @Test func reconcileRaeumtNurDieGenanntenToten() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let lebt = UUID()
        let tot = UUID()
        let lebendig = CatalogHeroTestSupport.key(sourceID: lebt, kind: .vod)
        let totFilme = CatalogHeroTestSupport.key(sourceID: tot, kind: .vod)
        let totSerien = CatalogHeroTestSupport.key(sourceID: tot, kind: .series)
        for key in [lebendig, totFilme, totSerien] {
            try await store.write(slides: [CatalogHeroTestSupport.slide("a")], key: key)
        }
        // Eine Datei fremden Namensmusters ist nicht Sache des Abgleichs.
        let fremd = directory.appending(path: "notiz.txt")
        try Data("x".utf8).write(to: fremd)

        await store.reconcile(removing: [tot], invalidateTickets: false)

        #expect(await store.read(key: lebendig) != nil)
        #expect(await store.read(key: totFilme) == nil)
        #expect(await store.read(key: totSerien) == nil)
        #expect(FileManager.default.fileExists(atPath: fremd.path))
    }

    @Test func sourceIDsOnDiskNenntNurDieQuellenMitDatei() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let eins = CatalogHeroTestSupport.key(kind: .vod)
        let zwei = CatalogHeroTestSupport.key(kind: .series)
        for key in [eins, zwei] {
            try await store.write(slides: [CatalogHeroTestSupport.slide("a")], key: key)
        }
        try Data("x".utf8).write(to: directory.appending(path: "notiz.txt"))

        #expect(await store.sourceIDsOnDisk() == [eins.sourceID, zwei.sourceID])
    }

    @Test func reconcileEntwertetTicketsNurMitFlag() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = CatalogHeroTestSupport.key()
        let ticket = await store.currentTicket()

        await store.reconcile(removing: [UUID()], invalidateTickets: false)
        try await store.write(slides: [CatalogHeroTestSupport.slide("a")], key: key, ticket: ticket)

        await store.reconcile(removing: [UUID()], invalidateTickets: true)
        await #expect(throws: CatalogHeroTicketRevoked.self) {
            try await store.write(slides: [CatalogHeroTestSupport.slide("a")], key: key, ticket: ticket)
        }
    }

    /// B-985: Die Gegenprüfung im Dateispeicher (`confirmingDead`) entscheidet unmittelbar vor dem Löschen. Eine inzwischen wieder
    /// lebende Quelle behält ihre Datei; bestätigt sie nichts, bleiben auch die Tickets gültig. Rot: `confirmingDead` übergehen.
    @Test func reconcileLoeschtNurBestaetigteToteUndEntwertetSonstNichts() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let wiederDa = CatalogHeroTestSupport.key(kind: .vod)
        let tot = CatalogHeroTestSupport.key(kind: .vod)
        for key in [wiederDa, tot] {
            try await store.write(slides: [CatalogHeroTestSupport.slide("a")], key: key)
        }
        await store.reconcile(removing: [wiederDa.sourceID, tot.sourceID], invalidateTickets: false) { $0.subtracting([wiederDa.sourceID]) }
        #expect(await store.read(key: wiederDa) != nil, "eine wieder lebende Quelle behält ihre Datei")
        #expect(await store.read(key: tot) == nil)

        let ticket = await store.currentTicket()
        await store.reconcile(removing: [wiederDa.sourceID], invalidateTickets: true) { _ in [] }
        #expect(await store.read(key: wiederDa) != nil)
        try await store.write(slides: [CatalogHeroTestSupport.slide("b")], key: wiederDa, ticket: ticket)
    }

    /// B-985: Mit Gegenprüfung entwertet die Bereinigung nur die Tickets der geräumten Quelle. Ein Aufbau einer
    /// lebenden Quelle, der sein Ticket vorher holte, schreibt weiter; die geräumte Quelle nicht. Rot: global entwerten.
    @Test func eineBestaetigteBereinigungEntwertetNurDieTicketsDerGeraeumtenQuelle() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let lebt = CatalogHeroTestSupport.key(kind: .vod)
        let tot = CatalogHeroTestSupport.key(kind: .vod)
        let ticket = await store.currentTicket()
        await store.reconcile(removing: [tot.sourceID], invalidateTickets: true) { $0 }
        try await store.write(slides: [CatalogHeroTestSupport.slide("a")], key: lebt, ticket: ticket)
        #expect(await store.read(key: lebt) != nil, "die lebende Quelle schreibt mit ihrem älteren Ticket")
        await #expect(throws: CatalogHeroTicketRevoked.self) {
            try await store.write(slides: [CatalogHeroTestSupport.slide("a")], key: tot, ticket: ticket)
        }
        try await store.write(slides: [CatalogHeroTestSupport.slide("b")], key: tot, ticket: await store.currentTicket())
    }

    @Test func reconcileOhneOrdnerIstFolgenlos() async {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        await store.reconcile(removing: [UUID()], invalidateTickets: false)

        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }
}

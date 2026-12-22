import Foundation
import Testing
import IPTVSync
@testable import IPTVMetadata

/// Baustoff der Abgleich-Dateitests: ein Schlüssel und ein Datensatz ohne Datenbank.
enum TrendingMatchTestSupport {
    /// Ganzsekündiger Zeitstempel — so liefert ihn der Lader der Wochenliste.
    static func wholeSecond(_ date: Date = Date()) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }

    static func key(
        sourceID: UUID = UUID(), vod: UUID? = UUID(), series: UUID? = UUID(), derivation: Int = 3,
        listFetchedAt: Date = wholeSecond()
    ) -> TrendingMatchKey {
        TrendingMatchKey(
            sourceID: sourceID, vodGeneration: vod, seriesGeneration: series,
            seriesDerivationVersion: derivation, listFetchedAt: listFetchedAt
        )
    }

    static func record(_ id: Int = 7) -> TrendingMatchRecord {
        TrendingMatchRecord(
            movies: [.init(tmdbID: id, streamIDs: ["a", "b"])],
            series: [.init(tmdbID: 1, streamIDs: [], directory: [.init(groupTitle: "DE", seriesKey: "dark")])]
        )
    }
}

extension TrendingMatchFileStore {
    /// Schreibt mit einem soeben geholten Ticket — für Tests, die das Ticket nicht prüfen.
    func write(record: TrendingMatchRecord, key: TrendingMatchKey, builtAt: Date = Date()) throws {
        try write(record: record, key: key, ticket: currentTicket(), builtAt: builtAt)
    }

    /// Der Datensatz, wenn der Schlüssel der Datei exakt `key` ist.
    func read(key: TrendingMatchKey) -> TrendingMatchRecord? {
        guard let file = stored(sourceID: key.sourceID), file.key == key else { return nil }
        return file.record
    }
}

@Suite("TrendingMatchFileStore")
struct TrendingMatchFileStoreTests {
    private func makeStore() -> (store: TrendingMatchFileStore, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "trending-match-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        return (TrendingMatchFileStore(directoryURL: directory), directory)
    }

    private func fileNames(in directory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
    }

    @Test func hinUndRueckwegMitGanzsekuendigemListenstempelTrifft() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = TrendingMatchTestSupport.key()

        try await store.write(record: TrendingMatchTestSupport.record(), key: key)

        #expect(await store.read(key: key) == TrendingMatchTestSupport.record())
        #expect(fileNames(in: directory) == ["trending-matches-v3-\(key.sourceID.uuidString).json"])
    }

    @Test func einLeererDatensatzIstEineGueltigeDatei() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = TrendingMatchTestSupport.key()
        let leer = TrendingMatchRecord(movies: [], series: [])

        try await store.write(record: leer, key: key)

        #expect(await store.read(key: key) == leer)
    }

    @Test func fehlendeUndKaputteDateiLiefernNil() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = TrendingMatchTestSupport.key()
        #expect(await store.read(key: key) == nil)

        try await store.write(record: TrendingMatchTestSupport.record(), key: key)
        let file = directory.appending(path: "trending-matches-v3-\(key.sourceID.uuidString).json")
        try Data("{ kein json".utf8).write(to: file)

        #expect(await store.read(key: key) == nil)
    }

    @Test func jedeAbweichungImSchluesselLiefertNil() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = TrendingMatchTestSupport.key()
        try await store.write(record: TrendingMatchTestSupport.record(), key: key)

        let abweichungen = [
            TrendingMatchTestSupport.key(
                sourceID: key.sourceID, vod: UUID(), series: key.seriesGeneration,
                derivation: key.seriesDerivationVersion, listFetchedAt: key.listFetchedAt
            ),
            TrendingMatchTestSupport.key(
                sourceID: key.sourceID, vod: key.vodGeneration, series: UUID(),
                derivation: key.seriesDerivationVersion, listFetchedAt: key.listFetchedAt
            ),
            TrendingMatchTestSupport.key(
                sourceID: key.sourceID, vod: key.vodGeneration, series: key.seriesGeneration,
                derivation: key.seriesDerivationVersion + 1, listFetchedAt: key.listFetchedAt
            ),
            TrendingMatchTestSupport.key(
                sourceID: key.sourceID, vod: key.vodGeneration, series: key.seriesGeneration,
                derivation: key.seriesDerivationVersion,
                listFetchedAt: key.listFetchedAt.addingTimeInterval(1)
            )
        ]
        for andere in abweichungen {
            #expect(await store.read(key: andere) == nil)
        }
    }

    @Test func eineFremdeQuelleLiefertNil() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = TrendingMatchTestSupport.key()
        try await store.write(record: TrendingMatchTestSupport.record(), key: key)
        // Die Datei einer Quelle wird unter dem Namen einer anderen abgelegt.
        let fremd = UUID()
        try FileManager.default.copyItem(
            at: directory.appending(path: "trending-matches-v3-\(key.sourceID.uuidString).json"),
            to: directory.appending(path: "trending-matches-v3-\(fremd.uuidString).json")
        )

        #expect(await store.stored(sourceID: fremd) == nil)
    }

    @Test func eineDateiEinerAnderenFassungWirdNichtGelesen() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = TrendingMatchTestSupport.key()
        try await store.write(record: TrendingMatchTestSupport.record(), key: key)
        let aktuell = directory.appending(path: "trending-matches-v3-\(key.sourceID.uuidString).json")
        let anders = directory.appending(path: "trending-matches-v4-\(key.sourceID.uuidString).json")
        try FileManager.default.moveItem(at: aktuell, to: anders)

        #expect(await store.read(key: key) == nil)
        #expect(await store.sourceIDsOnDisk().isEmpty)
    }

    /// B-902 PR 6: `v1` trug TheTVDB-Nummern. Die Dateien werden nie gelesen, nie gezählt und beim Start
    /// gelöscht; die Dateien der aktuellen Fassung und Fremdes bleiben.
    @Test func dateienDerFassungV1WerdenNieGelesenUndBeimStartGeloescht() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let key = TrendingMatchTestSupport.key()
        // v2 trug Bindungen des früheren Titelrückfalls: Eine Datei, die zum Schlüssel
        // „passen" würde, darf trotzdem nie gelten.
        let alt = directory.appending(path: "trending-matches-v2-\(key.sourceID.uuidString).json")
        try await store.write(record: TrendingMatchTestSupport.record(), key: key)
        let aktuell = directory.appending(path: "trending-matches-v3-\(key.sourceID.uuidString).json")
        try manager.moveItem(at: aktuell, to: alt)
        let notiz = directory.appending(path: "notiz.txt")
        try Data("x".utf8).write(to: notiz)

        #expect(await store.read(key: key) == nil)
        #expect(await store.sourceIDsOnDisk().isEmpty)

        await store.removeLegacyFiles()
        #expect(!manager.fileExists(atPath: alt.path))
        #expect(manager.fileExists(atPath: notiz.path))

        // Idempotent, und die aktuelle Fassung bleibt bei jedem Lauf.
        try await store.write(record: TrendingMatchTestSupport.record(), key: key)
        await store.removeLegacyFiles()
        await store.removeLegacyFiles()
        #expect(await store.read(key: key) == TrendingMatchTestSupport.record())
    }

    @Test func einSchreibenRaeumtDieDateienDerFassungV1() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let alt = directory.appending(path: "trending-matches-v1-\(UUID().uuidString).json")
        let alt2 = directory.appending(path: "trending-matches-v2-\(UUID().uuidString).json")
        try Data("{}".utf8).write(to: alt)
        try Data("{}".utf8).write(to: alt2)

        try await store.write(record: TrendingMatchTestSupport.record(), key: TrendingMatchTestSupport.key())

        #expect(!FileManager.default.fileExists(atPath: alt.path))
        #expect(!FileManager.default.fileExists(atPath: alt2.path), "auch v2 (früherer Titelrückfall) wird nie gelesen")
    }

    @Test func derDeckelVerdraengtDieAeltestenNachBuiltAt() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let basis = Date(timeIntervalSince1970: 1_700_000_000)
        var keys: [TrendingMatchKey] = []
        for index in 0..<(TrendingMatchFileStore.maxFileCount + 2) {
            let key = TrendingMatchTestSupport.key()
            keys.append(key)
            let builtAt = basis.addingTimeInterval(Double(index == 3 ? -100 : index))
            try await store.write(record: TrendingMatchTestSupport.record(index), key: key, builtAt: builtAt)
        }

        #expect(fileNames(in: directory).count == TrendingMatchFileStore.maxFileCount)
        #expect(await store.read(key: keys[3]) == nil)
        #expect(await store.read(key: keys[0]) == nil)
        #expect(await store.read(key: keys[1]) != nil)
        #expect(await store.read(key: keys[keys.count - 1]) != nil)
    }

    /// Fremdes bleibt liegen: Datei, Verzeichnis (mit Inhalt), Verzeichnis und Symlink im Namen
    /// einer Abgleich-Datei — auch wenn der Deckel greift.
    @Test func fremdesBleibtBeimAufraeumenLiegen() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let notiz = directory.appending(path: "notiz.txt")
        let ordner = directory.appending(path: "ordner", directoryHint: .isDirectory)
        let namensOrdner = directory.appending(
            path: "trending-matches-v3-\(UUID().uuidString).json", directoryHint: .isDirectory
        )
        let ziel = manager.temporaryDirectory.appending(path: "trending-match-symlink-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: ziel) }
        let link = directory.appending(path: "trending-matches-v3-\(UUID().uuidString).json")
        try Data("x".utf8).write(to: notiz)
        try manager.createDirectory(at: ordner, withIntermediateDirectories: true)
        try Data("y".utf8).write(to: ordner.appending(path: "innen.txt"))
        try manager.createDirectory(at: namensOrdner, withIntermediateDirectories: true)
        try Data("z".utf8).write(to: ziel)
        try manager.createSymbolicLink(at: link, withDestinationURL: ziel)

        for _ in 0..<(TrendingMatchFileStore.maxFileCount + 2) {
            try await store.write(record: TrendingMatchTestSupport.record(), key: TrendingMatchTestSupport.key())
        }

        #expect(manager.fileExists(atPath: notiz.path))
        #expect(manager.fileExists(atPath: ordner.appending(path: "innen.txt").path))
        #expect(manager.fileExists(atPath: namensOrdner.path))
        #expect((try? manager.destinationOfSymbolicLink(atPath: link.path)) != nil)
        #expect(manager.fileExists(atPath: ziel.path))
    }

    @Test func schreibenInEinUnbeschreibbaresVerzeichnisWirft() async throws {
        let blocker = FileManager.default.temporaryDirectory
            .appending(path: "trending-match-blocker-\(UUID().uuidString)")
        try Data().write(to: blocker)
        defer { try? FileManager.default.removeItem(at: blocker) }
        let store = TrendingMatchFileStore(directoryURL: blocker.appending(path: "TrendingMatches"))

        await #expect(throws: TrendingMatchFileStoreError.self) {
            try await store.write(
                record: TrendingMatchTestSupport.record(), key: TrendingMatchTestSupport.key()
            )
        }
    }

    // MARK: - reconcile

    @Test func reconcileRaeumtNurDieGenanntenToten() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let lebendig = TrendingMatchTestSupport.key()
        let tot = TrendingMatchTestSupport.key()
        for key in [lebendig, tot] {
            try await store.write(record: TrendingMatchTestSupport.record(), key: key)
        }
        let fremd = directory.appending(path: "notiz.txt")
        try Data("x".utf8).write(to: fremd)

        await store.reconcile(removing: [tot.sourceID], invalidateTickets: false)

        #expect(await store.read(key: lebendig) != nil)
        #expect(await store.read(key: tot) == nil)
        #expect(FileManager.default.fileExists(atPath: fremd.path))
    }

    @Test func sourceIDsOnDiskNenntNurDieQuellenMitDatei() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let eins = TrendingMatchTestSupport.key()
        let zwei = TrendingMatchTestSupport.key()
        for key in [eins, zwei] {
            try await store.write(record: TrendingMatchTestSupport.record(), key: key)
        }
        try Data("x".utf8).write(to: directory.appending(path: "notiz.txt"))

        #expect(await store.sourceIDsOnDisk() == [eins.sourceID, zwei.sourceID])
    }

    @Test func reconcileEntwertetTicketsNurMitFlag() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = TrendingMatchTestSupport.key()
        let ticket = await store.currentTicket()

        await store.reconcile(removing: [UUID()], invalidateTickets: false)
        try await store.write(record: TrendingMatchTestSupport.record(), key: key, ticket: ticket)

        await store.reconcile(removing: [UUID()], invalidateTickets: true)
        await #expect(throws: TrendingMatchTicketRevoked.self) {
            try await store.write(record: TrendingMatchTestSupport.record(), key: key, ticket: ticket)
        }
    }

    @Test func reconcileOhneOrdnerIstFolgenlos() async {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        await store.reconcile(removing: [UUID()], invalidateTickets: false)

        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }
}

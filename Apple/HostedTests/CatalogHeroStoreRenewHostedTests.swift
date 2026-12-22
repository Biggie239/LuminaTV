import Foundation
import SwiftData
import Testing
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

// Schritt 2: Das gespeicherte Karussell erscheint sofort; eine neue Trendliste wird still im
// Hintergrund eingebaut und erst beim nächsten Aufruf gezeigt. Alle Zusagen aus Schritt 1
// (Registrierung, Ticket, Epoche, Nachprüfung) gelten für diese Hintergrundarbeit unverändert.
// Die Tests laufen mit `nil`-Generation (das Bett legt keine Marker an), wo nichts anderes steht.
// Jeder Handshake hat einen Ausgang: die Haltepunkte werden im `defer` freigegeben, und das
// Zeitlimit beendet einen Test, dessen Aufruf wider Erwarten wartet.

/// Eine Trend-Quelle mit umlegbarem Stand. Der Auflösungsweg bleibt leer (ohne Schlüssel).
@MainActor
final class MutableTrendSource: CatalogHeroTrendSource {
    var list: TrendingWeekSnapshot?
    init(fetchedAt: Date?) { self.list = fetchedAt.map { Self.snapshot($0) } }

    static func snapshot(_ date: Date) -> TrendingWeekSnapshot {
        TrendingWeekSnapshot(fetchedAt: date, contentLanguage: "en-US", movies: [], series: [])
    }

    func cachedList() async -> TrendingWeekSnapshot? { list }

    func resolvedEntries(
        matching list: TrendingWeekSnapshot, mediaType: TitleMediaType, sourceID: UUID,
        catalogGeneration: Int
    ) async -> [CatalogHeroTrendMatch]? { [] }
}

@Suite("CatalogHeroStore · Still erneuern", .timeLimit(.minutes(1)))
@MainActor
struct CatalogHeroStoreRenewHostedTests {
    private let bed = HeroStoreBed()
    private let gestern = Date(timeIntervalSince1970: 1_700_000_000)
    private let heute = Date(timeIntervalSince1970: 1_700_090_000)

    private func files(in directory: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    }

    private func seed(_ container: ModelContainer, sourceID: UUID) throws {
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(
            container, streamID: "a", name: "Film A", sourceID: sourceID,
            logoURL: "https://anbieter.test/a.jpg"
        )
    }

    private func addMovieB(_ container: ModelContainer, sourceID: UUID) throws {
        try bed.insertMovie(
            container, streamID: "b", name: "Film B", sourceID: sourceID,
            logoURL: "https://anbieter.test/b.jpg", firstSeenDaysAgo: 1
        )
    }

    private func deleteSource(_ container: ModelContainer, id: UUID) throws {
        let context = container.mainContext
        for source in try context.fetch(FetchDescriptor<Source>(predicate: #Predicate { $0.id == id })) {
            context.delete(source)
        }
        try context.save()
    }

    /// Schreibt die Datei eines „Vortags-Starts": ein Store mit dem Trend-Stand `gestern`.
    private func writeYesterdaysFile(
        _ container: ModelContainer, directory: URL, sourceID: UUID
    ) async -> [CatalogHeroSlideModel] {
        let store = bed.makeStore(
            container, fileStore: CatalogHeroFileStore(directoryURL: directory),
            trending: MutableTrendSource(fetchedAt: gestern)
        )
        return await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
    }

    /// Wartet kooperativ (ohne Schlafen), bis keine Arbeit mehr angemeldet ist; das Zeitlimit der
    /// Suite ist der Ausgang, falls sie nie endet.
    private func waitUntilIdle(_ store: CatalogHeroStore) async {
        while !store.activeWork.isEmpty { await Task.yield() }
    }

    private func heldPrefetch(_ held: HeldBuild, counter: PrefetchCounter? = nil)
        -> (URL, CGSize, CGFloat) async -> Void {
        { _, _, _ in
            counter?.count += 1
            held.enteredSignal.yield(())
            for await _ in held.release { break }
        }
    }

    private func release(_ held: HeldBuild) {
        held.releaseSignal.yield(())
        held.releaseSignal.finish()
    }

    // MARK: - Der Gutfall

    @Test func nurDieTrendlisteAbweichendLiefertDieGespeichertenPlaetzeSofortUndErneuertStill() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let alt = await writeYesterdaysFile(container, directory: directory, sourceID: sourceID)
        try addMovieB(container, sourceID: sourceID)
        let held = HeldBuild()
        defer { held.finish() }
        let store = bed.makeStore(
            container, fileStore: CatalogHeroFileStore(directoryURL: directory),
            trending: MutableTrendSource(fetchedAt: heute), prefetchPoster: heldPrefetch(held)
        )

        // Der Aufruf kehrt zurück, OBWOHL der Neubau noch angehalten ist.
        let sofort = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        let reached = await held.waitUntilHeld()

        #expect(reached)
        #expect(sofort == alt)
        #expect(sofort.map(\.title) == ["Film A"])
        #expect(store.memo.isEmpty)
        #expect(store.activeWork[sourceID] == 1)   // die Hintergrundarbeit, nicht der Aufrufer
        #expect(store.lent.count == 1)

        release(held)
        await waitUntilIdle(store)

        #expect(store.lent.isEmpty)
        let neu = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        #expect(neu.map(\.title) == ["Film B", "Film A"])
        let datei = await CatalogHeroFileStore(directoryURL: directory).stored(sourceID: sourceID, kind: .vod)
        #expect(datei?.key.trendFetchedAt == heute)
    }

    @Test func wiederholteAufrufeWaehrendDesHintergrundbausBekommenDieselbenPlaetzeOhneZweitenBau() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await writeYesterdaysFile(container, directory: directory, sourceID: sourceID)
        try addMovieB(container, sourceID: sourceID)
        let held = HeldBuild()
        defer { held.finish() }
        let builds = PrefetchCounter()
        let store = bed.makeStore(
            container, fileStore: CatalogHeroFileStore(directoryURL: directory),
            trending: MutableTrendSource(fetchedAt: heute),
            prefetchPoster: heldPrefetch(held, counter: builds)
        )

        let erste = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        let reached = await held.waitUntilHeld()
        let zweite = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        let dritte = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        #expect(reached)
        #expect(zweite == erste)
        #expect(dritte == erste)
        #expect(builds.count == 1)
        #expect(store.activeWork[sourceID] == 1)
        release(held)
        await waitUntilIdle(store)
        // Der EINE Bau hat zwei Plätze vorgewärmt (Film B, Film A); ein zweiter Bau gäbe vier.
        #expect(builds.count == 2)
    }

    // MARK: - Harte Abweichung, ausgeliehene Plätze nur unter Bedingungen

    @Test func einLesefehlerDerZustandslesungLeihtNichtsAus() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await writeYesterdaysFile(container, directory: directory, sourceID: sourceID)
        try addMovieB(container, sourceID: sourceID)
        let store = bed.makeStore(
            container, fileStore: CatalogHeroFileStore(directoryURL: directory),
            trending: MutableTrendSource(fetchedAt: heute),
            readDurableState: { _, _, _ in throw RenewFailure() }
        )

        let slides = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        #expect(slides.map(\.title) == ["Film B", "Film A"])   // frisch gebaut, nicht ausgeliehen
        #expect(store.lent.isEmpty)
        #expect(store.activeWork.isEmpty)
        let datei = await CatalogHeroFileStore(directoryURL: directory).stored(sourceID: sourceID, kind: .vod)
        #expect(datei?.key.trendFetchedAt == gestern)          // und nichts überschrieben
    }

}

extension CatalogHeroStoreRenewHostedTests {
    // MARK: - Die Nachbedingung für die Hintergrundarbeit

    @Test func drehtSichDerSchluesselWaehrendDesHintergrundbausWirdNichtsAbgelegt() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await writeYesterdaysFile(container, directory: directory, sourceID: sourceID)
        let held = HeldBuild()
        defer { held.finish() }
        let trend = MutableTrendSource(fetchedAt: heute)
        let store = bed.makeStore(
            container, fileStore: CatalogHeroFileStore(directoryURL: directory),
            trending: trend, prefetchPoster: heldPrefetch(held)
        )

        _ = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        let reached = await held.waitUntilHeld()
        trend.list = MutableTrendSource.snapshot(heute.addingTimeInterval(3_600))   // der Schlüssel dreht
        release(held)
        await waitUntilIdle(store)

        #expect(reached)
        #expect(store.memo.isEmpty)
        let datei = await CatalogHeroFileStore(directoryURL: directory).stored(sourceID: sourceID, kind: .vod)
        #expect(datei?.key.trendFetchedAt == gestern)
        #expect(store.lent.isEmpty)
    }

    @Test func eineWaehrendDesHintergrundbausGeloeschteQuelleLegtNichtsAb() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await writeYesterdaysFile(container, directory: directory, sourceID: sourceID)
        let held = HeldBuild()
        defer { held.finish() }
        let store = bed.makeStore(
            container, fileStore: CatalogHeroFileStore(directoryURL: directory),
            trending: MutableTrendSource(fetchedAt: heute), prefetchPoster: heldPrefetch(held)
        )

        _ = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        let reached = await held.waitUntilHeld()
        try deleteSource(container, id: sourceID)
        await store.reconcile()
        release(held)
        await waitUntilIdle(store)

        #expect(reached)
        #expect(store.memo.isEmpty)
        #expect(store.lent.isEmpty)
        #expect(files(in: directory).isEmpty)
    }

    /// Das Fenster nach Aufbauende: Die Nachprüfung (zweite Zustandslesung der Hintergrundarbeit)
    /// hat die Quelle noch gesehen und hängt — die Hintergrundarbeit ist selbst angemeldet.
    @Test func eineQuelleDieWaehrendDerNachpruefungDerErneuerungStirbtWirdNichtAbgelegt() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await writeYesterdaysFile(container, directory: directory, sourceID: sourceID)
        let held = HeldBuild()
        defer { held.finish() }
        let reads = RenewCounter()
        let store = bed.makeStore(
            container, fileStore: CatalogHeroFileStore(directoryURL: directory),
            trending: MutableTrendSource(fetchedAt: heute),
            readDurableState: { container, sourceID, kind in
                let state = try await CatalogDurableStateReader.read(
                    modelContainer: container, sourceID: sourceID, kind: kind
                )
                if await reads.next() == 2 {   // Lesung 1: Aufruf; Lesung 2: Nachprüfung
                    held.enteredSignal.yield(())
                    for await _ in held.release { break }
                }
                return state
            }
        )

        let sofort = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        let reached = await held.waitUntilHeld()
        #expect(store.activeWork[sourceID] == 1)
        try deleteSource(container, id: sourceID)
        await store.reconcile()
        release(held)
        await waitUntilIdle(store)

        #expect(reached)
        #expect(sofort.map(\.title) == ["Film A"])
        #expect(store.memo.isEmpty)
        #expect(files(in: directory).isEmpty)
    }

    @Test func einResetWaehrendDesHintergrundbausLaesstKeineDateiZurueck() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await writeYesterdaysFile(container, directory: directory, sourceID: sourceID)
        let held = HeldBuild()
        defer { held.finish() }
        let gate = ActivityQuiesce()
        let store = bed.makeStore(
            container, fileStore: CatalogHeroFileStore(directoryURL: directory),
            trending: MutableTrendSource(fetchedAt: heute), prefetchPoster: heldPrefetch(held)
        )

        await ActivityQuiesce.$current.withValue(gate) {
            _ = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
            let reached = await held.waitUntilHeld()
            #expect(reached)
            gate.engage(.resetInProgress)
            await store.cancelInFlightWork()                       // R
            try? FileManager.default.removeItem(at: directory)     // L
            gate.release()                                         // F
            release(held)
            await waitUntilIdle(store)
        }

        #expect(store.lent.isEmpty)
        #expect(store.memo.isEmpty)
        #expect(files(in: directory).isEmpty)
    }

    /// Nach einem Ende ohne Ablage (Lesefehler in der Nachprüfung) ist nichts mehr angemeldet.
    @Test func einLesefehlerInDerNachpruefungBautDieRegistrierungAb() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await writeYesterdaysFile(container, directory: directory, sourceID: sourceID)
        let reads = RenewCounter()
        let store = bed.makeStore(
            container, fileStore: CatalogHeroFileStore(directoryURL: directory),
            trending: MutableTrendSource(fetchedAt: heute),
            readDurableState: { container, sourceID, kind in
                if await reads.next() == 2 { throw RenewFailure() }
                return try await CatalogDurableStateReader.read(
                    modelContainer: container, sourceID: sourceID, kind: kind
                )
            }
        )

        _ = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        await waitUntilIdle(store)

        #expect(store.activeWork.isEmpty)
        #expect(store.lent.isEmpty)
        let datei = await CatalogHeroFileStore(directoryURL: directory).stored(sourceID: sourceID, kind: .vod)
        #expect(datei?.key.trendFetchedAt == gestern)          // ohne lesbaren Stand keine Ablage
    }
}

private struct RenewFailure: Error {}

private actor RenewCounter {
    private var value = 0
    func next() -> Int {
        value += 1
        return value
    }
}

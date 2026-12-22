import Foundation
import SwiftData
import Testing
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

// Ein Aufruf, dessen Startkontext während seiner vorbereitenden Unterbrechungen entwertet wird
// (Reset, Abgleich), veröffentlicht nichts: keine Leihgabe, kein Aufbau, kein Memo. Er setzt einmal
// mit frischem Startkontext neu an. Gehalten wird in der Dateilesung (`readStored`, zwischen
// Lesung und Veröffentlichung) — beide Lesungen des Stores sind injizierbar. Jeder Haltepunkt wird
// im `defer` freigegeben, das Zeitlimit beendet einen Test, der wider Erwarten wartet.

@Suite("CatalogHeroStore · Entwerteter Startkontext", .timeLimit(.minutes(1)))
@MainActor
struct CatalogHeroStoreInvalidationHostedTests {
    private let bed = HeroStoreBed()
    private let gestern = Date(timeIntervalSince1970: 1_700_000_000)
    private let heute = Date(timeIntervalSince1970: 1_700_090_000)

    private func files(in directory: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    }

    private func seed(_ container: ModelContainer, sourceID: UUID, streamID: String = "a") throws {
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(
            container, streamID: streamID, name: "Film \(streamID.uppercased())", sourceID: sourceID,
            logoURL: "https://anbieter.test/\(streamID).jpg"
        )
    }

    private func deleteSource(_ container: ModelContainer, id: UUID) throws {
        let context = container.mainContext
        for source in try context.fetch(FetchDescriptor<Source>(predicate: #Predicate { $0.id == id })) {
            context.delete(source)
        }
        try context.save()
    }

    private func writeFile(
        _ container: ModelContainer, directory: URL, sourceID: UUID, trend: Date
    ) async -> [CatalogHeroSlideModel] {
        await bed.makeStore(
            container, fileStore: CatalogHeroFileStore(directoryURL: directory),
            trending: MutableTrendSource(fetchedAt: trend)
        ).slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
    }

    /// Ein Store, dessen ERSTE Dateilesung nach dem Lesen anhält; weitere laufen durch.
    private func storeHoldingFirstFileRead(
        _ container: ModelContainer, directory: URL, held: HeldBuild, trend: Date,
        prefetches: PrefetchCounter? = nil
    ) -> CatalogHeroStore {
        let reads = InvalidationCounter()
        return bed.makeStore(
            container, fileStore: CatalogHeroFileStore(directoryURL: directory),
            trending: MutableTrendSource(fetchedAt: trend),
            prefetchPoster: { _, _, _ in prefetches?.count += 1 },
            readStored: { store, sourceID, kind in
                let file = await store.stored(sourceID: sourceID, kind: kind)
                if await reads.next() == 1 {
                    held.enteredSignal.yield(())
                    for await _ in held.release { break }
                }
                return file
            }
        )
    }

    private func startCall(
        _ store: CatalogHeroStore, sourceID: UUID, held: HeldBuild
    ) -> Task<[CatalogHeroSlideModel], Never> {
        Task { @MainActor in
            let slides = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
            held.enteredSignal.finish()  // Ausgang, falls der Haltepunkt nie erreicht wird
            return slides
        }
    }

    private func release(_ held: HeldBuild) {
        held.releaseSignal.yield(())
        held.releaseSignal.finish()
    }

    private func waitUntilIdle(_ store: CatalogHeroStore) async {
        while !store.activeWork.isEmpty { await Task.yield() }
    }

    private func expectNothingPublished(_ store: CatalogHeroStore) {
        #expect(store.lent.isEmpty)
        #expect(store.buildTask.isEmpty)
        #expect(store.memo.isEmpty)
        #expect(store.activeWork.isEmpty)
    }

    // MARK: - Quelle gelöscht + Abgleich im Fenster

    @Test func eineImFensterGeloeschteQuelleLeihtNichtsAus() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await writeFile(container, directory: directory, sourceID: sourceID, trend: gestern)
        let held = HeldBuild()
        defer { held.finish() }
        let prefetches = PrefetchCounter()
        let store = storeHoldingFirstFileRead(
            container, directory: directory, held: held, trend: heute, prefetches: prefetches
        )

        let call = startCall(store, sourceID: sourceID, held: held)
        let reached = await held.waitUntilHeld()
        try deleteSource(container, id: sourceID)
        await store.reconcile()
        release(held)
        let slides = await call.value
        await waitUntilIdle(store)

        #expect(reached)
        #expect(slides.isEmpty)
        #expect(prefetches.count == 0)
        expectNothingPublished(store)
        #expect(files(in: directory).isEmpty)
    }

    @Test func dasGleicheFensterBeiFrischerDateiVeroeffentlichtKeinMemo() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await writeFile(container, directory: directory, sourceID: sourceID, trend: heute)
        let held = HeldBuild()
        defer { held.finish() }
        let store = storeHoldingFirstFileRead(container, directory: directory, held: held, trend: heute)

        let call = startCall(store, sourceID: sourceID, held: held)
        let reached = await held.waitUntilHeld()
        try deleteSource(container, id: sourceID)
        await store.reconcile()
        release(held)
        let slides = await call.value
        await waitUntilIdle(store)

        #expect(reached)
        #expect(slides.isEmpty)
        expectNothingPublished(store)
    }

    @Test func dasGleicheFensterBeimNormalenBauStartetKeinenBau() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let held = HeldBuild()
        defer { held.finish() }
        let prefetches = PrefetchCounter()
        let store = storeHoldingFirstFileRead(
            container, directory: directory, held: held, trend: heute, prefetches: prefetches
        )

        let call = startCall(store, sourceID: sourceID, held: held)
        let reached = await held.waitUntilHeld()
        try deleteSource(container, id: sourceID)
        await store.reconcile()
        release(held)
        let slides = await call.value
        await waitUntilIdle(store)

        #expect(reached)
        #expect(slides.isEmpty)
        #expect(prefetches.count == 0)
        expectNothingPublished(store)
        #expect(files(in: directory).isEmpty)
    }

    // MARK: - Reset im Fenster

    /// Voller Ablauf R, L, F im Fenster; der Reset hat die Quelle mit entfernt. Nach der Freigabe
    /// entsteht nichts: keine Leihgabe, kein Bau, kein Memo, keine Datei.
    @Test func einResetImFensterLaesstNichtsEntstehen() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await writeFile(container, directory: directory, sourceID: sourceID, trend: gestern)
        let held = HeldBuild()
        defer { held.finish() }
        let prefetches = PrefetchCounter()
        let store = storeHoldingFirstFileRead(
            container, directory: directory, held: held, trend: heute, prefetches: prefetches
        )
        let gate = ActivityQuiesce()

        let slides = await ActivityQuiesce.$current.withValue(gate) { () async -> [CatalogHeroSlideModel] in
            let call = startCall(store, sourceID: sourceID, held: held)
            let reached = await held.waitUntilHeld()
            #expect(reached)
            gate.engage(.resetInProgress)
            await store.cancelInFlightWork()                       // R
            try? deleteSource(container, id: sourceID)             // der Reset räumt die Quellen
            try? FileManager.default.removeItem(at: directory)     // L
            gate.release()                                         // F
            release(held)
            let result = await call.value
            await waitUntilIdle(store)
            return result
        }

        #expect(slides.isEmpty)
        #expect(prefetches.count == 0)
        expectNothingPublished(store)
        #expect(files(in: directory).isEmpty)
    }

    // MARK: - Löschung einer ANDEREN Quelle

    /// Die Epoche zählt für alle Quellen: Der entwertete Aufruf der lebenden Quelle setzt einmal
    /// neu an und liefert danach ihren Kopf — kein dauerhaft leerer Kopf.
    @Test func dieLoeschungEinerAnderenQuelleLaesstDenKopfDerLebendenNichtLeer() async throws {
        let container = try bed.makeContainer()
        let lebend = UUID()
        let andere = UUID()
        try seed(container, sourceID: lebend, streamID: "a")
        try seed(container, sourceID: andere, streamID: "b")
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let alt = await writeFile(container, directory: directory, sourceID: lebend, trend: gestern)
        _ = await writeFile(container, directory: directory, sourceID: andere, trend: gestern)
        let held = HeldBuild()
        defer { held.finish() }
        let store = storeHoldingFirstFileRead(container, directory: directory, held: held, trend: heute)

        let call = startCall(store, sourceID: lebend, held: held)
        let reached = await held.waitUntilHeld()
        try deleteSource(container, id: andere)
        await store.reconcile()                                    // Epoche steigt (Datei der anderen tot)
        release(held)
        let slides = await call.value
        await waitUntilIdle(store)

        #expect(reached)
        #expect(slides == alt)                                     // zweiter Versuch: gespeicherte Plätze
        #expect(slides.map(\.title) == ["Film A"])
        // Die Erneuerung des zweiten Versuchs hat still geliefert.
        #expect(store.lent.isEmpty)
        #expect(store.memo.count == 1)
    }

    @Test func dieLoeschungEinerAnderenQuelleLaesstAuchDenNormalenBauNichtLeer() async throws {
        let container = try bed.makeContainer()
        let lebend = UUID()
        let andere = UUID()
        try seed(container, sourceID: lebend, streamID: "a")
        try seed(container, sourceID: andere, streamID: "b")
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await writeFile(container, directory: directory, sourceID: andere, trend: gestern)
        let held = HeldBuild()
        defer { held.finish() }
        let store = storeHoldingFirstFileRead(container, directory: directory, held: held, trend: heute)

        let call = startCall(store, sourceID: lebend, held: held)
        let reached = await held.waitUntilHeld()
        try deleteSource(container, id: andere)
        await store.reconcile()
        release(held)
        let slides = await call.value

        #expect(reached)
        #expect(slides.map(\.title) == ["Film A"])
        #expect(store.activeWork.isEmpty)
    }
}

extension CatalogHeroStoreInvalidationHostedTests {
    // MARK: - Weitere Fälle der Hintergrunderneuerung

    private func insertSeries(_ container: ModelContainer, streamID: String, sourceID: UUID, daysAgo: Double) throws {
        let channel = CachedChannel(
            streamID: streamID, name: "Serie \(streamID)", logoURL: "https://anbieter.test/\(streamID).jpg",
            groupTitle: "Serien", kind: .series, sourceID: sourceID
        )
        channel.firstSeenAt = bed.now.addingTimeInterval(-daysAgo * 24 * 3600)
        container.mainContext.insert(channel)
        try container.mainContext.save()
    }

    /// Ausstehende Serien-Nachpflege (`derivationIsCurrent == false`) neben einer gespeicherten
    /// Serien-Datei: nichts wird ausgeliehen, die Plätze sind frisch gebaut, die Datei bleibt.
    @Test func eineAusstehendeNachpflegeLeihtKeineGespeichertenSerienPlaetzeAus() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID, kind: .xtream)
        try insertSeries(container, streamID: "s1", sourceID: sourceID, daysAgo: 2)
        let stempel = CachedSeriesDerivation(sourceID: sourceID, version: 1_000)
        container.mainContext.insert(stempel)
        try container.mainContext.save()
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let alt = await bed.makeStore(
            container, fileStore: CatalogHeroFileStore(directoryURL: directory),
            trending: MutableTrendSource(fetchedAt: gestern)
        ).slides(sourceID: sourceID, kind: .series, hiddenGroupKeys: [])
        try insertSeries(container, streamID: "s2", sourceID: sourceID, daysAgo: 1)
        stempel.version = 1                                        // Nachpflege steht aus
        try container.mainContext.save()
        let store = bed.makeStore(
            container, fileStore: CatalogHeroFileStore(directoryURL: directory),
            trending: MutableTrendSource(fetchedAt: heute)
        )

        let slides = await store.slides(sourceID: sourceID, kind: .series, hiddenGroupKeys: [])
        await waitUntilIdle(store)

        #expect(alt.map(\.title) == ["Serie s1"])
        #expect(slides.map(\.title) == ["Serie s2", "Serie s1"])   // frisch gebaut, nicht ausgeliehen
        #expect(store.lent.isEmpty)
        let datei = await CatalogHeroFileStore(directoryURL: directory).stored(sourceID: sourceID, kind: .series)
        #expect(datei?.key.trendFetchedAt == gestern)
        #expect(datei?.key.derivationVersion == 1_000)
    }

    /// Nach einer verworfenen Erneuerung (der Schlüssel dreht sich während des Baus) löst dieselbe
    /// Anfrage genau einen neuen Bau aus; er landet im Memo, weitere Aufrufe bauen nicht.
    @Test func nachEinerVerworfenenErneuerungBautDieNaechsteAnfrageGenauEinmalNeu() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await writeFile(container, directory: directory, sourceID: sourceID, trend: gestern)
        let held = HeldBuild()
        defer { held.finish() }
        let builds = PrefetchCounter()
        let trend = MutableTrendSource(fetchedAt: heute)
        let store = bed.makeStore(
            container, fileStore: CatalogHeroFileStore(directoryURL: directory), trending: trend,
            prefetchPoster: { _, _, _ in
                builds.count += 1
                held.enteredSignal.yield(())
                for await _ in held.release { break }
            }
        )

        _ = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        let reached = await held.waitUntilHeld()
        trend.list = MutableTrendSource.snapshot(heute.addingTimeInterval(3_600))   // Schlüssel dreht
        release(held)
        await waitUntilIdle(store)
        #expect(reached)
        #expect(store.memo.isEmpty)                                // verworfen
        #expect(builds.count == 1)

        trend.list = MutableTrendSource.snapshot(heute)            // derselbe Schlüssel wie zuvor
        let zweite = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        await waitUntilIdle(store)
        let dritte = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        await waitUntilIdle(store)

        #expect(zweite.map(\.title) == ["Film A"])
        #expect(dritte == zweite)
        #expect(builds.count == 2)                                 // genau ein neuer Bau
        #expect(store.memo.count == 1)
        let datei = await CatalogHeroFileStore(directoryURL: directory).stored(sourceID: sourceID, kind: .vod)
        #expect(datei?.key.trendFetchedAt == heute)
    }
}

private actor InvalidationCounter {
    private var value = 0
    func next() -> Int {
        value += 1
        return value
    }
}

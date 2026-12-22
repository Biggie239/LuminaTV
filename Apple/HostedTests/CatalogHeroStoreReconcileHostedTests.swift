import Foundation
import SwiftData
import Testing
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

// Die eine Zusage: Eine Kopfdatei und ein Memo-Eintrag existieren nur für eine Quelle, deren
// `Source`-Zeile existiert. Diese Tests löschen die Quelle ohne jede Kenntnis des Kopfes
// (direkt über den Kontext) und rufen nur den Abgleich (`reconcile()`), den `AppRootView` bei jeder
// Änderung von `allSources` anstößt — der Abgleich liest die Wahrheit selbst, es gibt keinen
// vorbereitenden Abgleich. B0 = Aufbau startet, Bw = Aufbau endet, D = Quelle weg, R = Abgleich,
// N = neuer Aufruf. Alle Fälle laufen mit `nil`-Generation (das Bett legt keine Marker an).

private struct ReadFailure: Error {}

/// Zählt Aufrufe thread-sicher (die injizierte Lesefunktion läuft nicht auf dem Hauptakteur).
private actor CallCounter {
    private var value = 0
    func next() -> Int {
        value += 1
        return value
    }
}

@Suite("CatalogHeroStore · Quellenabgleich")
@MainActor
struct CatalogHeroStoreReconcileHostedTests {
    private let bed = HeroStoreBed()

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

    /// Löscht die Quelle, wie es jeder Löschweg tut: über die `Source`-Tabelle, sonst nichts.
    private func deleteSource(_ container: ModelContainer, id: UUID) throws {
        let context = container.mainContext
        for source in try context.fetch(FetchDescriptor<Source>(predicate: #Predicate { $0.id == id })) {
            context.delete(source)
        }
        try context.save()
    }

    private func heldStore(
        _ container: ModelContainer, directory: URL, held: HeldBuild
    ) -> CatalogHeroStore {
        bed.makeStore(
            container, fileStore: CatalogHeroFileStore(directoryURL: directory),
            prefetchPoster: { _, _, _ in
                held.enteredSignal.yield(())
                for await _ in held.release { break }
            }
        )
    }

    private func startBuild(_ store: CatalogHeroStore, sourceID: UUID, held: HeldBuild)
        -> Task<[CatalogHeroSlideModel], Never> {
        Task { @MainActor in
            let slides = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
            held.enteredSignal.finish()  // Ausgang, falls der Aufbau das Vorwärmen nie erreicht
            return slides
        }
    }

    private func letBuildFinish(_ held: HeldBuild) {
        held.releaseSignal.yield(())
        held.releaseSignal.finish()
    }

    // MARK: - Die Reihenfolgen

    /// B0 Bw D R, ohne vorbereitenden Abgleich: Datei und Memo gehen beim ERSTEN Abgleich.
    @Test func eineGeloeschteQuelleVerliertDateiUndMemoBeimErstenAbgleich() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = bed.makeStore(container, fileStore: CatalogHeroFileStore(directoryURL: directory))
        _ = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        #expect(files(in: directory).count == 1)
        #expect(!store.memo.isEmpty)

        try deleteSource(container, id: sourceID)
        await store.reconcile()

        #expect(files(in: directory).isEmpty)
        #expect(store.memo.isEmpty)
        // Taucht dieselbe Quelle wieder auf, wird neu gebaut statt das Alte gezeigt.
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(
            container, streamID: "b", name: "Film B", sourceID: sourceID,
            logoURL: "https://anbieter.test/b.jpg", firstSeenDaysAgo: 1
        )
        let neu = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        #expect(neu.map(\.title) == ["Film B", "Film A"])
    }

    /// B0 D Bw R: Die Nachprüfung sieht die tote Quelle — kein Memo, keine Datei.
    @Test func eineWaehrendDesAufbausGeloeschteQuelleWirdNichtAbgelegt() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let held = HeldBuild()
        defer { held.finish() }
        let store = heldStore(container, directory: directory, held: held)

        let build = startBuild(store, sourceID: sourceID, held: held)
        let reached = await held.waitUntilHeld()
        try deleteSource(container, id: sourceID)                  // D
        letBuildFinish(held)                                       // Bw
        _ = await build.value
        await store.reconcile()                                    // R

        #expect(reached)
        #expect(files(in: directory).isEmpty)
        #expect(store.memo.isEmpty)
        let danach = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        #expect(danach.isEmpty)
    }

    /// B0 D R Bw: Der erste Abgleich bricht den Aufbau ab und entwertet seine Tickets — nichts wird
    /// gemerkt oder geschrieben, auch wenn die Quelle zurückkehrt, bevor der Aufbau endet.
    @Test func einAufbauDerNachDemErstenAbgleichEndetSchreibtNichts() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let held = HeldBuild()
        defer { held.finish() }
        let store = heldStore(container, directory: directory, held: held)

        let build = startBuild(store, sourceID: sourceID, held: held)
        let reached = await held.waitUntilHeld()
        try deleteSource(container, id: sourceID)                  // D
        await store.reconcile()                                    // R
        try bed.insertSource(container, id: sourceID)
        letBuildFinish(held)                                       // Bw
        _ = await build.value

        #expect(reached)
        #expect(files(in: directory).isEmpty)
        #expect(store.memo.isEmpty)
    }

    /// D B0 Bw: Die Quelle ist schon weg — kein Aufbau, kein Memo, kein Vorwärmen.
    @Test func fuerEineToteQuelleStartetKeinAufbau() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        try deleteSource(container, id: sourceID)
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let prefetches = PrefetchCounter()
        let store = bed.makeStore(
            container, fileStore: CatalogHeroFileStore(directoryURL: directory),
            prefetchPoster: { _, _, _ in prefetches.count += 1 }
        )

        let slides = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        #expect(slides.isEmpty)
        #expect(prefetches.count == 0)
        #expect(files(in: directory).isEmpty)
    }

    /// D R N: Nach dem Abgleich liefert ein neuer Aufruf sofort `[]`.
    @Test func nachDemAbgleichLiefertEinNeuerAufrufNichts() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let store = bed.makeStore(container)
        _ = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        try deleteSource(container, id: sourceID)
        await store.reconcile()
        let slides = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        #expect(slides.isEmpty)
    }

    /// B0(A) D(B) R Bw(A): Hatte die gelöschte Quelle B Kopf-Zustand (hier eine Datei, von einem
    /// anderen Speicher geschrieben), entwertet der Abgleich auch den laufenden Aufbau von A; ein
    /// neuer Aufruf für A baut neu und schreibt. Hatte B nichts, bleibt A unberührt (Entwertung
    /// nur bei Totem).
    @Test func dieLoeschungEinerQuelleMitKopfEntwertetDenLaufendenAufbauDerAnderen() async throws {
        let container = try bed.makeContainer()
        let quelleA = UUID()
        let quelleB = UUID()
        try seed(container, sourceID: quelleA, streamID: "a")
        try seed(container, sourceID: quelleB, streamID: "b")
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await bed.makeStore(
            container, fileStore: CatalogHeroFileStore(directoryURL: directory)
        ).slides(sourceID: quelleB, kind: .vod, hiddenGroupKeys: [])
        #expect(files(in: directory).count == 1)
        let held = HeldBuild()
        defer { held.finish() }
        let store = heldStore(container, directory: directory, held: held)

        let build = startBuild(store, sourceID: quelleA, held: held)
        let reached = await held.waitUntilHeld()
        try deleteSource(container, id: quelleB)                   // D(B)
        await store.reconcile()                                    // R
        letBuildFinish(held)                                       // Bw(A)
        _ = await build.value
        #expect(reached)
        #expect(files(in: directory).isEmpty)

        try bed.insertMovie(
            container, streamID: "c", name: "Film C", sourceID: quelleA,
            logoURL: "https://anbieter.test/c.jpg", firstSeenDaysAgo: 1
        )
        let neu = await store.slides(sourceID: quelleA, kind: .vod, hiddenGroupKeys: [])

        #expect(neu.map(\.title) == ["Film C", "Film A"])
        #expect(files(in: directory).count == 1)
    }

    /// Start mit Waisen-Datei auf der Platte: Der erste Abgleich räumt sie; der folgende Aufbau
    /// holt ein frisches Ticket und schreibt normal.
    @Test func derErsteAbgleichRaeumtWaisenUndDerFolgendeAufbauSchreibt() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileStore = CatalogHeroFileStore(directoryURL: directory)
        let waise = CatalogHeroCacheKey(
            sourceID: UUID(), kind: .vod, catalogGeneration: nil, derivationVersion: 0,
            trendFetchedAt: nil, contentLanguage: "de-DE", hiddenGroups: [], startGroups: "",
            allowsArtwork: true, allowsInformation: true, hasAPIKey: false
        )
        try await fileStore.write(
            slides: [], key: waise, ticket: await fileStore.currentTicket()
        )
        let store = bed.makeStore(container, fileStore: fileStore)

        await store.reconcile()
        #expect(files(in: directory).isEmpty)
        let slides = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        #expect(slides.map(\.title) == ["Film A"])
        #expect(files(in: directory).count == 1)
    }

}

extension CatalogHeroStoreReconcileHostedTests {
    // MARK: - Der Abgleich vertraut keiner Oberflächenliste

    /// Befund „leere Liste beim Start": Der Auslöser kommt, während die Datenbank die Quelle
    /// enthält (die Ansicht war noch leer) — die gültige Datei bleibt, eine neue Instanz übernimmt
    /// sie ohne Scan.
    @Test func einAbgleichBeiLebenderQuelleLaesstDieDateiStehen() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let erste = await bed.makeStore(
            container, fileStore: CatalogHeroFileStore(directoryURL: directory)
        ).slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        let neustart = bed.makeStore(container, fileStore: CatalogHeroFileStore(directoryURL: directory))
        await neustart.reconcile()
        try bed.insertMovie(
            container, streamID: "b", name: "Film B", sourceID: sourceID,
            logoURL: "https://anbieter.test/b.jpg", firstSeenDaysAgo: 1
        )
        let zweite = await neustart.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        #expect(files(in: directory).count == 1)
        #expect(zweite == erste)
    }

    /// Gegenfall: Die LETZTE Quelle zu löschen räumt weiterhin — die leere Menge aus der
    /// Datenbank ist eine gültige Wahrheit.
    @Test func dieLoeschungDerLetztenQuelleRaeumtWeiterhin() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await bed.makeStore(
            container, fileStore: CatalogHeroFileStore(directoryURL: directory)
        ).slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        let neustart = bed.makeStore(container, fileStore: CatalogHeroFileStore(directoryURL: directory))

        try deleteSource(container, id: sourceID)
        await neustart.reconcile()

        #expect(files(in: directory).isEmpty)
    }

    /// Ein Lesefehler heißt nicht „keine Quellen": Es wird nichts geräumt, kein Ticket entwertet.
    /// (Der Fehler kommt über die injizierbare Lesefunktion; Vorgabe ist der Produktionsweg.)
    @Test func einLesefehlerRaeumtNichts() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = bed.makeStore(container, fileStore: CatalogHeroFileStore(directoryURL: directory))
        _ = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        try deleteSource(container, id: sourceID)

        await store.reconcile { _ in throw ReadFailure() }

        #expect(files(in: directory).count == 1)
        #expect(!store.memo.isEmpty)
    }

    /// Eine Quelle, die erst während des Abgleichs entsteht und schon einen Kopf baut, verliert ihn
    /// nicht — auch dann nicht, wenn die gelesene Menge sie noch nicht kennt: Geräumt werden nur
    /// Kandidaten aus dem Schnappschuss VOR dem Lesen.
    @Test func eineWaehrendDesAbgleichsAngelegteQuelleBehaeltIhrenKopf() async throws {
        let container = try bed.makeContainer()
        let alt = UUID()
        let neu = UUID()
        try seed(container, sourceID: alt, streamID: "a")
        try seed(container, sourceID: neu, streamID: "n")
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = bed.makeStore(container, fileStore: CatalogHeroFileStore(directoryURL: directory))
        _ = await store.slides(sourceID: alt, kind: .vod, hiddenGroupKeys: [])

        await store.reconcile { _ in
            // Mitten im Abgleich (nach dem Schnappschuss) baut die neue Quelle ihren Kopf; die
            // zurückgegebene Menge ist veraltet und kennt sie nicht.
            _ = await store.slides(sourceID: neu, kind: .vod, hiddenGroupKeys: [])
            return [alt]
        }

        #expect(files(in: directory).count == 2)
        #expect(store.memo.keys.contains { $0.sourceID == neu })
    }

    // MARK: - Arbeit zwischen Aufbauende und Ablage

    /// Das Fenster nach dem Aufbau: Die Nachprüfung (zweite Zustandslesung) hat die Quelle noch
    /// gesehen und hängt, die Quelle wird gelöscht, der Abgleich läuft — danach darf der
    /// Aufrufer weder Memo noch Datei anlegen. Weder Memo noch Datei existieren in diesem Moment,
    /// nur die registrierte Arbeit macht die Quelle zum Kandidaten. nil-Generation.
    @Test func eineQuelleDieWaehrendDerNachpruefungStirbtWirdNichtAbgelegt() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let held = HeldBuild()
        defer { held.finish() }
        let reads = CallCounter()
        let store = bed.makeStore(
            container, fileStore: CatalogHeroFileStore(directoryURL: directory),
            readDurableState: { container, sourceID, kind in
                let state = try await CatalogDurableStateReader.read(
                    modelContainer: container, sourceID: sourceID, kind: kind
                )
                // Die zweite Lesung ist die Nachprüfung: Sie hat die Quelle gesehen und hängt dann.
                if await reads.next() == 2 {
                    held.enteredSignal.yield(())
                    for await _ in held.release { break }
                }
                return state
            }
        )

        let call = Task { @MainActor in
            let slides = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
            held.enteredSignal.finish()  // Ausgang, falls die Nachprüfung nie erreicht wird
            return slides
        }
        let reached = await held.waitUntilHeld()
        #expect(store.memo.isEmpty)
        #expect(files(in: directory).isEmpty)
        try deleteSource(container, id: sourceID)                  // D
        await store.reconcile()                                    // R
        letBuildFinish(held)                                       // Nachprüfung kehrt zurück
        let slides = await call.value

        #expect(reached)
        #expect(slides.map(\.title) == ["Film A"])
        #expect(store.memo.isEmpty)
        #expect(files(in: directory).isEmpty)
    }

    /// Ein zweiter Aufrufer, der auf einen laufenden Aufbau wartet, zählt als laufende Arbeit.
    @Test func auchWartendeMitnutzerEinesAufbausSindRegistriert() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let held = HeldBuild()
        defer { held.finish() }
        let (reads, readSignal) = AsyncStream<Void>.makeStream()
        defer { readSignal.finish() }
        let store = bed.makeStore(
            container,
            prefetchPoster: { _, _, _ in
                held.enteredSignal.yield(())
                for await _ in held.release { break }
            },
            readDurableState: { container, sourceID, kind in
                readSignal.yield(())
                return try await CatalogDurableStateReader.read(
                    modelContainer: container, sourceID: sourceID, kind: kind
                )
            }
        )
        let first = startBuild(store, sourceID: sourceID, held: held)
        let reached = await held.waitUntilHeld()
        var iterator = reads.makeAsyncIterator()
        _ = await iterator.next()                                  // Lesung des ersten Aufrufs

        let second = Task { @MainActor in
            await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        }
        _ = await iterator.next()                                  // Lesung des zweiten Aufrufs

        #expect(reached)
        #expect(store.activeWork[sourceID] == 2)
        letBuildFinish(held)
        _ = await first.value
        _ = await second.value
        #expect(store.activeWork.isEmpty)
    }

    // MARK: - Jeder Rückgabeweg baut die Registrierung ab

    @Test func nachEinemNormalenAufrufIstNichtsRegistriert() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let store = bed.makeStore(container)

        _ = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        #expect(store.activeWork.isEmpty)
    }

    @Test func nachEinerToterQuelleIstNichtsRegistriert() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        try deleteSource(container, id: sourceID)
        let store = bed.makeStore(container)

        let slides = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        #expect(slides.isEmpty)
        #expect(store.activeWork.isEmpty)
    }

    @Test func nachGeschlossenerResetSperreIstNichtsRegistriert() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let store = bed.makeStore(container)
        let gate = ActivityQuiesce()
        gate.engage(.resetInProgress)

        let slides = await ActivityQuiesce.$current.withValue(gate) {
            await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        }

        #expect(slides.isEmpty)
        #expect(store.activeWork.isEmpty)
    }

    @Test func nachEinemLesefehlerIstNichtsRegistriert() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let store = bed.makeStore(container, readDurableState: { _, _, _ in throw ReadFailure() })

        let slides = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        #expect(slides.map(\.title) == ["Film A"])
        #expect(store.activeWork.isEmpty)
    }

    @Test func nachEinemAbgebrochenenAufrufIstNichtsRegistriert() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let held = HeldBuild()
        defer { held.finish() }
        let store = heldStore(container, directory: bed.makeTemporaryDirectory(), held: held)

        let call = startBuild(store, sourceID: sourceID, held: held)
        let reached = await held.waitUntilHeld()
        call.cancel()
        letBuildFinish(held)
        _ = await call.value

        #expect(reached)
        #expect(store.activeWork.isEmpty)
    }

    // MARK: - Fern-Aufräumen

    /// B-817: Der Poster-Cache gehört dazu — Bilder einer per Fernlöschung entfernten Quelle
    /// blieben sonst auf dem Gerät.
    @Test func derAufraeumWegRaeumtPosterCacheKopfUndAbgleichWurzelUndNurSie() throws {
        let head = AppResetController.catalogResetRoots()
        let heroRoot = try CatalogHeroFileStore.productionDirectoryURL()
        let matchesRoot = try TrendingMatchFileStore.productionDirectoryURL()
        let trending = try TrendingListFileStore.productionDirectoryURL()

        #expect(head == [PosterDiskStore.productionCacheDirectory(), heroRoot, matchesRoot])
        #expect(!head.contains(trending))
        #if os(iOS)
        #expect(!head.contains(DownloadService.downloadsRoot))
        #endif
    }
}

// MARK: - Nur der jüngste Abgleich räumt (B-985)

extension CatalogHeroStoreReconcileHostedTests {
    /// Ein älterer Abgleich liest die Quelle als fehlend, kehrt aber erst zurück, nachdem ein jüngerer sie als lebend gelesen hat:
    /// Er ändert danach nichts mehr (keine Epoche, kein Abbruch laufender Arbeit, keine Löschung). Rot: die Abgleichsnummer in
    /// `CatalogHeroStore.reconcile` nicht prüfen.
    @Test func anOlderReconcileReturningAfterANewerOneChangesNothing() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let store = bed.makeStore(container)
        let sourceID = UUID()
        store.beginWork(sourceID) // macht die Quelle zum Kandidaten des Abgleichs
        defer { store.endWork(sourceID) }
        let (entered, enter) = AsyncStream.makeStream(of: Void.self)
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let epochBefore = store.epoch
        let older = Task { @MainActor in
            await store.reconcile(readLiveSources: { _ in
                enter.yield()
                for await _ in gate { break }
                return []
            })
        }
        for await _ in entered { break }
        await store.reconcile(readLiveSources: { _ in [sourceID] })
        open.yield()
        open.finish()
        await older.value
        #expect(store.epoch == epochBefore, "der ältere Abgleich hat nach dem jüngeren noch geräumt")
    }

    /// B-985: Ein schon abgebrochener Lauf zieht keine Abgleichsnummer und verdrängt so keinen gültigen
    /// Abgleich, der gerade liest. Rot: die Prüfung vor der Nummernvergabe weglassen.
    @Test func aCancelledReconcileDrawsNoSequence() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let store = bed.makeStore(container)
        let before = store.reconcileSequence
        let cancelled = Task { @MainActor in await store.reconcile(readLiveSources: { _ in [] }) }
        cancelled.cancel()
        await cancelled.value
        #expect(store.reconcileSequence == before)
    }
}

import Foundation
import SwiftData
import Testing
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

// Was der Store mit der Kopf-Datei NICHT tun darf: Adressen mit Zugangsdaten ablegen, während der
// Serien-Nachpflege ablegen, über einen App-Reset hinweg schreiben. Der Gutfall steht in
// `CatalogHeroStoreHostedTests` (Suite „Datei").

/// Ein Aufbau, der im Vorwärmen angehalten wird. Handshake ohne Schlafen: `entered` meldet
/// „steht im Vorwärmen", `release` hält ihn dort. Jeder Weg schließt beide Ströme.
struct HeldBuild {
    let entered: AsyncStream<Void>
    let enteredSignal: AsyncStream<Void>.Continuation
    let release: AsyncStream<Void>
    let releaseSignal: AsyncStream<Void>.Continuation

    init() {
        (entered, enteredSignal) = AsyncStream<Void>.makeStream()
        (release, releaseSignal) = AsyncStream<Void>.makeStream()
    }

    func finish() {
        enteredSignal.finish()
        releaseSignal.finish()
    }

    /// Wartet, bis der Aufbau angehalten steht — oder ohne ihn zu erreichen endet.
    func waitUntilHeld() async -> Bool {
        for await _ in entered { return true }
        return false
    }
}

@MainActor
final class PrefetchCounter {
    var count = 0
}

/// Derselbe Schlüssel mit anderem `trendFetchedAt` — der `trendOnly`-Fall der Leihgabe.
private func withTrend(_ key: CatalogHeroCacheKey, _ trend: Date?) -> CatalogHeroCacheKey {
    CatalogHeroCacheKey(
        sourceID: key.sourceID, kind: key.kind, catalogGeneration: key.catalogGeneration,
        derivationVersion: key.derivationVersion, trendFetchedAt: trend,
        contentLanguage: key.contentLanguage, hiddenGroups: key.hiddenGroups,
        startGroups: key.startGroups, allowsArtwork: key.allowsArtwork,
        allowsInformation: key.allowsInformation, hasAPIKey: key.hasAPIKey,
        lockFingerprint: key.lockFingerprint
    )
}

@Suite("CatalogHeroStore · Datei-Sperren")
@MainActor
struct CatalogHeroStorePersistenceHostedTests {
    private let bed = HeroStoreBed()
    /// Ein Stempel, der sicher nicht unter `SeriesGrouping.derivationVersion` (intern, derzeit 5) liegt.
    private static let currentStamp = 1_000

    private func files(in directory: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    }

    private func insertSeries(
        _ container: ModelContainer, streamID: String, sourceID: UUID, daysAgo: Double, providerRating: String? = nil
    ) throws {
        let channel = CachedChannel(
            streamID: streamID, name: "Serie \(streamID)",
            logoURL: "https://anbieter.test/\(streamID).jpg", groupTitle: "Serien",
            kind: .series, sourceID: sourceID, providerRating: providerRating
        )
        channel.firstSeenAt = bed.now.addingTimeInterval(-daysAgo * 24 * 3600)
        container.mainContext.insert(channel)
        try container.mainContext.save()
    }

    // MARK: - Adressen

    @Test func eineAdresseMitTokenBleibtImMemoUndNieAufDerPlatte() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(
            container, streamID: "a", name: "Film A", sourceID: sourceID,
            logoURL: "https://anbieter.test/a.jpg?token=GEHEIM-4711"
        )
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = bed.makeStore(container, fileStore: CatalogHeroFileStore(directoryURL: directory))

        let slides = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        #expect(slides.map(\.title) == ["Film A"])
        #expect(files(in: directory).isEmpty)
    }

    // MARK: - Serien-Nachpflege

    @Test func ohneAktuellenAbleitungsstempelWirdEinSerienKopfGebautAberNichtGeschrieben() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID, kind: .xtream)
        try insertSeries(container, streamID: "s1", sourceID: sourceID, daysAgo: 2)
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        // Kein Stempel, dann ein alter Stempel.
        for stempel in [nil, 1] {
            if let stempel {
                container.mainContext.insert(CachedSeriesDerivation(sourceID: sourceID, version: stempel))
                try container.mainContext.save()
            }
            let slides = await bed.makeStore(
                container, fileStore: CatalogHeroFileStore(directoryURL: directory)
            ).slides(sourceID: sourceID, kind: .series, hiddenGroupKeys: [])

            #expect(slides.map(\.title) == ["Serie s1"])
            #expect(files(in: directory).isEmpty)
        }
    }

    @Test func einFilmKopfBleibtVonFehlendemSerienStempelUnberuehrt() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(
            container, streamID: "a", name: "Film A", sourceID: sourceID,
            logoURL: "https://anbieter.test/a.jpg"
        )
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        _ = await bed.makeStore(
            container, fileStore: CatalogHeroFileStore(directoryURL: directory)
        ).slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        #expect(files(in: directory).count == 1)
    }

    @Test func eineGeaenderteAbleitungsversionEntwertetDieSerienDatei() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID, kind: .xtream)
        try insertSeries(container, streamID: "s1", sourceID: sourceID, daysAgo: 2)
        let stempel = CachedSeriesDerivation(sourceID: sourceID, version: Self.currentStamp)
        container.mainContext.insert(stempel)
        try container.mainContext.save()
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let erste = await bed.makeStore(
            container, fileStore: CatalogHeroFileStore(directoryURL: directory)
        ).slides(sourceID: sourceID, kind: .series, hiddenGroupKeys: [])
        #expect(files(in: directory).count == 1)

        // Eine Nachpflege hat den Bestand umgebaut: neuer Stempel, eine Serie mehr.
        stempel.version = Self.currentStamp + 1
        try insertSeries(container, streamID: "s2", sourceID: sourceID, daysAgo: 1)
        let zweite = await bed.makeStore(
            container, fileStore: CatalogHeroFileStore(directoryURL: directory)
        ).slides(sourceID: sourceID, kind: .series, hiddenGroupKeys: [])

        #expect(erste.map(\.title) == ["Serie s1"])
        #expect(zweite.map(\.title) == ["Serie s2", "Serie s1"])
    }

    // MARK: - Alte Dateien (B-822 PR 5a-2 und 5a-3)

    /// Ein vor der Umstellung gespeicherter Kopf (v2-Datei) trug TMDB-Wertungen **und TMDB-Bilder**.
    /// Er darf nicht zurückkommen, selbst wenn sein Schlüssel sonst genau passt: Film und Xtream-Serie
    /// zeigen die Wertung ihrer Katalogzeile (Serie seit B-835), und das Plakat ist nie das der Datei.
    ///
    /// Die Serie prüft zusätzlich die **Leihgabe**: Weicht nur `trendFetchedAt` ab (sonst gleicher
    /// Schlüssel), liehe der Kopf die gespeicherten Plätze aus und zeigte sie sofort — samt der
    /// TMDB-Bilder. Genau das verhindert die Dateifassung v3.
    @Test func eineAlteKopfDateiMitTMDBBildernKommtNichtZurueck() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID, kind: .xtream)
        let film = try bed.insertMovie(container, streamID: "f1", name: "Film F1", sourceID: sourceID, logoURL: "https://anbieter.test/f1.jpg")
        film.providerRating = "6.1"
        try insertSeries(container, streamID: "s1", sourceID: sourceID, daysAgo: 2, providerRating: "7.0")
        container.mainContext.insert(CachedSeriesDerivation(sourceID: sourceID, version: Self.currentStamp))
        try container.mainContext.save()
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileStore = CatalogHeroFileStore(directoryURL: directory)

        for kind in [ChannelKind.vod, .series] {
            _ = await bed.makeStore(container, fileStore: fileStore)
                .slides(sourceID: sourceID, kind: kind, hiddenGroupKeys: [])
        }
        // Beide Dateien in den Zustand vor der Umstellung versetzen: v2-Name, TMDB-Wertung "9.9" und
        // ein TMDB-Plakat. Der Serien-Schlüssel weicht nur in `trendFetchedAt` ab (Leihgabe-Fall).
        for kind in [ChannelKind.vod, .series] {
            let current = try #require(await fileStore.stored(sourceID: sourceID, kind: kind))
            let key = kind == .series ? withTrend(current.key, Date()) : current.key
            let aged = CatalogHeroCacheFile(
                key: key, builtAt: current.builtAt,
                slides: current.slides.map {
                    CatalogHeroSlideModel(
                        id: $0.id, target: $0.target, posterURL: "https://image.tmdb.org/t/p/w500/alt.jpg",
                        title: $0.title,
                        categoryTitle: $0.categoryTitle, overview: $0.overview, ratingText: "9.9",
                        yearText: $0.yearText, genreText: $0.genreText, pot: $0.pot
                    )
                }
            )
            let name = "-\(sourceID.uuidString)-\(kind.rawValue).json"
            try FileManager.default.removeItem(at: directory.appending(path: "catalog-hero-v7" + name))
            try JSONEncoder().encode(aged).write(to: directory.appending(path: "catalog-hero-v2" + name))
        }
        #expect(files(in: directory).count == 2, "Vorbedingung: nur noch die zwei alten Dateien.")

        let neuerFilm = await bed.makeStore(container, fileStore: fileStore).slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        let neueSerie = await bed.makeStore(container, fileStore: fileStore).slides(sourceID: sourceID, kind: .series, hiddenGroupKeys: [])

        #expect(neuerFilm.map(\.ratingText) == ["6.1"])
        #expect(neueSerie.map(\.title) == ["Serie s1"])
        #expect(neueSerie.map(\.ratingText) == ["7.0"])
        #expect((neuerFilm + neueSerie).compactMap(\.posterURL).allSatisfy { !$0.contains("tmdb.org") }, "Kein TMDB-Plakat.")
        #expect(!files(in: directory).contains { $0.hasPrefix("catalog-hero-v2-") }, "Die alten Dateien sind geräumt.")
    }

    // MARK: - App-Reset (R = Ruhigstellung, L = Löschen, F = Freigabe)

    /// Fall D (mit `nil`-Generation, das Bett legt keine Marker an): Der Aufbau beginnt vor R und
    /// endet nach F. Er merkt nichts und schreibt nichts; danach (F2) schreibt ein neuer Aufbau.
    @Test func einAufbauDerNachDerFreigabeEndetSchreibtNichts() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(
            container, streamID: "a", name: "Film A", sourceID: sourceID,
            logoURL: "https://anbieter.test/a.jpg"
        )
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let held = HeldBuild()
        defer { held.finish() }
        let gate = ActivityQuiesce()
        let store = bed.makeStore(
            container, fileStore: CatalogHeroFileStore(directoryURL: directory),
            prefetchPoster: { _, _, _ in
                held.enteredSignal.yield(())
                for await _ in held.release { break }
            }
        )

        let danach = try await ActivityQuiesce.$current.withValue(gate) { () async throws -> [CatalogHeroSlideModel] in
            let build = Task { @MainActor in
                let slides = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
                held.enteredSignal.finish()  // Ausgang, falls der Aufbau das Vorwärmen nie erreicht
                return slides
            }
            let reachedPrewarm = await held.waitUntilHeld()
            #expect(reachedPrewarm)
            gate.engage(.resetInProgress)
            await store.cancelInFlightWork()                       // R
            try? FileManager.default.removeItem(at: directory)     // L
            gate.release()                                         // F
            held.releaseSignal.yield(())
            held.releaseSignal.finish()
            let slides = await build.value
            #expect(slides.map(\.title) == ["Film A"])
            #expect(!FileManager.default.fileExists(atPath: directory.path))

            // F2: Ein Aufbau nach F schreibt normal.
            try bed.insertMovie(
                container, streamID: "b", name: "Film B", sourceID: sourceID,
                logoURL: "https://anbieter.test/b.jpg", firstSeenDaysAgo: 1
            )
            return await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        }

        #expect(danach.map(\.title) == ["Film B", "Film A"])
        #expect(files(in: directory).count == 1)
    }

    /// Fall C auf Store-Ebene, das Ticket allein (die Epoche bleibt unverändert, `nil`-Generation):
    /// Der Schreibauftrag mit dem beim Start geholten Ticket erreicht den Datei-Actor erst nach F.
    @Test func einAltesTicketNachDerFreigabeSchreibtNichts() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(
            container, streamID: "a", name: "Film A", sourceID: sourceID,
            logoURL: "https://anbieter.test/a.jpg"
        )
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let held = HeldBuild()
        defer { held.finish() }
        let gate = ActivityQuiesce()
        let fileStore = CatalogHeroFileStore(directoryURL: directory)
        let store = bed.makeStore(
            container, fileStore: fileStore,
            prefetchPoster: { _, _, _ in
                held.enteredSignal.yield(())
                for await _ in held.release { break }
            }
        )

        await ActivityQuiesce.$current.withValue(gate) {
            let build = Task { @MainActor in
                let slides = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
                held.enteredSignal.finish()
                return slides
            }
            let reachedPrewarm = await held.waitUntilHeld()
            #expect(reachedPrewarm)
            gate.engage(.resetInProgress)
            await fileStore.invalidateTickets()                    // R, nur die Tickets
            try? FileManager.default.removeItem(at: directory)     // L
            gate.release()                                         // F
            held.releaseSignal.yield(())
            held.releaseSignal.finish()
            let slides = await build.value
            #expect(slides.map(\.title) == ["Film A"])
        }

        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    /// Fall E: `slides` zwischen R und F startet keinen Aufbau — auch nach F steht keine Datei da.
    @Test func einAufrufWaehrendDesResetsBautNichtsUndSchreibtNichts() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(
            container, streamID: "a", name: "Film A", sourceID: sourceID,
            logoURL: "https://anbieter.test/a.jpg"
        )
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let gate = ActivityQuiesce()
        let prefetches = PrefetchCounter()
        let store = bed.makeStore(
            container, fileStore: CatalogHeroFileStore(directoryURL: directory),
            prefetchPoster: { _, _, _ in prefetches.count += 1 }
        )

        await ActivityQuiesce.$current.withValue(gate) {
            gate.engage(.resetInProgress)
            await store.cancelInFlightWork()                       // R
            let waehrend = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
            gate.release()                                         // F
            #expect(waehrend.isEmpty)
        }

        #expect(prefetches.count == 0)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func derRegistrierteStoreIstTeilnehmerDerRuhigstellung() throws {
        let store = bed.makeStore(try bed.makeContainer())
        CatalogHeroStore.registered = store
        defer { CatalogHeroStore.registered = nil }

        let participants = AppResetController.makeParticipants(importFlowController: nil)

        #expect(participants.contains { ($0 as AnyObject) === store })
    }
}

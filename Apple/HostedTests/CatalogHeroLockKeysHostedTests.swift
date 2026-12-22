import Foundation
import SwiftData
import Testing
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-876 PR 7a: Das Sperr-Urteil des Plakat-Kopfes fällt im Scan selbst, in dessen
/// Konsistenz-Klammer — nie aus einer vorab gelesenen Menge, die einen Import überlebt. Hat ein
/// Import zwischen Schlüssel und Scan umgeschwenkt, geht das Ergebnis an **niemanden**: weder an den
/// Besitzer noch an Mitwartende des Aufbaus.
@Suite("CatalogHeroStore · Sperr-Kategorien")
@MainActor
struct CatalogHeroLockKeysHostedTests {
    private let bed = HeroStoreBed()
    private let snapshot = ContentLockSnapshot.enforced(ContentLockList()!)

    /// Zwei Generationen derselben Quelle: Die alte hat nur „Kino"; die neue (noch unsichtbar, solange
    /// der Marker auf der alten steht) bringt eine erkannte Erwachsenen-Kategorie mit.
    private struct Catalog {
        let container: ModelContainer
        let sourceID: UUID
        let meta: CachedSourceMeta
        let old: UUID
        let new: UUID
    }

    private func makeCatalog() throws -> Catalog {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        let old = UUID()
        let new = UUID()
        try bed.insertSource(container, id: sourceID)
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date())
        meta.setActiveChannelGeneration(old, for: .vod)
        container.mainContext.insert(meta)
        func film(_ id: String, _ name: String, group: String, generation: UUID, days: Double) throws {
            let channel = try bed.insertMovie(
                container, streamID: id, name: name, sourceID: sourceID, group: group,
                logoURL: "https://anbieter.test/\(id).jpg", firstSeenDaysAgo: days
            )
            channel.generation = generation
        }
        func group(_ title: String, adult: Int, generation: UUID) {
            container.mainContext.insert(CachedChannelGroup(
                sourceID: sourceID, kind: .vod, groupTitle: title, channelCount: 10,
                generation: generation, adultChannelCount: adult
            ))
        }
        try film("kino", "Film Kino", group: "Kino", generation: old, days: 5)
        group("Kino", adult: 0, generation: old)
        try film("kino", "Film Kino", group: "Kino", generation: new, days: 5)
        try film("adult", "Film Nachts", group: "Spezial", generation: new, days: 1)
        group("Kino", adult: 0, generation: new)
        group("Spezial", adult: 10, generation: new)
        try container.mainContext.save()
        return Catalog(container: container, sourceID: sourceID, meta: meta, old: old, new: new)
    }

    private func switchMarker(_ catalog: Catalog, to generation: UUID) {
        catalog.meta.setActiveChannelGeneration(generation, for: .vod)
        try? catalog.container.mainContext.save()
    }

    /// Ein Scan, der vor dem Lesen den Marker umlegt — ein Import, der zwischen Schlüssel und Scan
    /// umschwenkt. Danach läuft der echte Scan.
    private func scanAfter(
        _ catalog: Catalog, flipTo generation: @escaping @Sendable () -> UUID, gate: ScanGate? = nil
    ) -> (ModelContainer, HeroRecentScan) async throws -> RecentAdditionsRead {
        let meta = catalog.meta
        let container = catalog.container
        return { _, scan in
            if let gate { await gate.arrive() }
            await MainActor.run {
                meta.setActiveChannelGeneration(generation(), for: .vod)
                try? container.mainContext.save()
            }
            return try await CatalogHeroStore.scanRecentAdditions(container, scan)
        }
    }

    /// Wartet höchstens fünf Sekunden auf eine Bedingung; `false` heißt, sie trat nie ein.
    private func waitBounded(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            await Task.yield()
        }
        return true
    }

    /// Parkt jeden Scan, solange er zu ist; `open()` gibt alle geparkten genau einmal frei (ein zweiter Scan
    /// darf den ersten nicht überschreiben, sonst hinge dieser).
    @MainActor
    private final class ScanGate {
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private var isOpen = false
        private(set) var arrivals = 0

        func arrive() async {
            arrivals += 1
            guard !isOpen else { return }
            await withCheckedContinuation { waiting.append($0) }
        }

        func open() {
            isOpen = true
            let parked = waiting
            waiting = []
            parked.forEach { $0.resume() }
        }
    }

    @Test func generationSwitchWithUnchangedSnapshotExcludesTheNewRecognizedCategory() async throws {
        let catalog = try makeCatalog()
        let store = bed.makeStore(catalog.container)

        let before = await store.slides(
            sourceID: catalog.sourceID, kind: .vod, hiddenGroupKeys: [], locks: snapshot
        )
        #expect(before.map(\.title) == ["Film Kino"])

        // Ein Import schwenkt auf Generation B um; der Sperr-Snapshot bleibt derselbe.
        switchMarker(catalog, to: catalog.new)
        let after = await store.slides(
            sourceID: catalog.sourceID, kind: .vod, hiddenGroupKeys: [], locks: snapshot
        )
        #expect(after.map(\.title) == ["Film Kino"], "Namen aus B dürfen nicht erscheinen")
        #expect(!after.contains { $0.posterURL?.contains("adult") == true }, "und keine Poster aus B")

        // Gegenprobe: ohne Sperre erscheint der Titel — der Test unterscheidet also etwas.
        let open = await bed.makeStore(catalog.container).slides(
            sourceID: catalog.sourceID, kind: .vod, hiddenGroupKeys: []
        )
        #expect(open.map(\.title).contains("Film Nachts"))
    }

    /// Zwei Aufrufer mit demselben Schlüssel, der zweite wartet auf den
    /// Aufbau des ersten. Schwenkt der Katalog vor dem Scan um, darf **keiner** von beiden Namen oder
    /// Poster aus B bekommen — und nichts wird gemerkt.
    @Test func twoCoWaitersWithASwitchBeforeTheScanBothGetNoNamesFromTheNewGeneration() async throws {
        let catalog = try makeCatalog()
        let gate = ScanGate()
        let new = catalog.new
        let store = bed.makeStore(
            catalog.container, readRecentAdditions: scanAfter(catalog, flipTo: { new }, gate: gate)
        )
        let sourceID = catalog.sourceID
        let locks = snapshot

        let owner = Task { await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [], locks: locks) }
        // Der Scan geht auf jedem Ausgang auf, auch wenn ein Warten unten scheitert: sonst hinge der Besitzer.
        defer { gate.open() }
        try #require(await waitBounded { gate.arrivals > 0 }, "der Scan des Besitzers wurde nie erreicht")
        let waiter = Task { await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [], locks: locks) }
        // Erst wenn der zweite Aufrufer am Aufbau des ersten wartet, ist er ein Mitwartender (B-986): Das Betreten von
        // `slides` allein reicht nicht, sein Schlüssel kann sonst schon die neue Generation tragen.
        let joined = await waitBounded { store.buildJoins > 0 }
        gate.open()
        guard joined else {
            Issue.record("der zweite Aufruf hat sich dem Aufbau des ersten nie angeschlossen (Scans: \(gate.arrivals))")
            _ = await (owner.value, waiter.value)
            return
        }

        let first = await owner.value
        let second = await waiter.value
        for slides in [first, second] {
            #expect(!slides.contains { $0.title == "Film Nachts" }, "kein Name aus B")
            #expect(!slides.contains { $0.posterURL?.contains("adult") == true }, "kein Poster aus B")
        }
        #expect(first.map(\.title) == second.map(\.title), "beide bekommen dasselbe Ergebnis")
        #expect(store.memo.isEmpty, "ein entwertetes Ergebnis wird nicht gemerkt")
        #expect(store.buildTask.isEmpty)
        #expect(gate.arrivals == 1, "ein Scan für beide: der zweite Aufruf baut nicht selbst")
    }

    @Test func aSwitchBeforeTheScanLeavesNoNamesFromTheNewGenerationForASingleCaller() async throws {
        let catalog = try makeCatalog()
        let new = catalog.new
        let store = bed.makeStore(catalog.container, readRecentAdditions: scanAfter(catalog, flipTo: { new }))

        let slides = await store.slides(
            sourceID: catalog.sourceID, kind: .vod, hiddenGroupKeys: [], locks: snapshot
        )

        #expect(!slides.contains { $0.title == "Film Nachts" })
        #expect(store.memo.isEmpty)
    }

    @Test func aGenerationThatKeepsMovingStaysFailClosed() async throws {
        let catalog = try makeCatalog()
        let store = bed.makeStore(catalog.container, readRecentAdditions: scanAfter(catalog, flipTo: { UUID() }))
        let slides = await store.slides(
            sourceID: catalog.sourceID, kind: .vod, hiddenGroupKeys: [], locks: snapshot
        )
        #expect(slides.isEmpty, "Ohne zum Schlüssel passenden Scan wird nichts gezeigt")
    }

    @Test func aFailingScanBuildsNothing() async throws {
        let catalog = try makeCatalog()
        struct ScanFailure: Error {}
        let store = bed.makeStore(catalog.container, readRecentAdditions: { _, _ in throw ScanFailure() })
        let slides = await store.slides(
            sourceID: catalog.sourceID, kind: .vod, hiddenGroupKeys: [], locks: snapshot
        )
        #expect(slides.isEmpty)
    }

    @Test func withoutALockNothingChanges() async throws {
        let catalog = try makeCatalog()
        let slides = await bed.makeStore(catalog.container).slides(
            sourceID: catalog.sourceID, kind: .vod, hiddenGroupKeys: []
        )
        #expect(slides.map(\.title) == ["Film Kino"], "Marker steht auf A: nur Generation A ist sichtbar")
    }

    /// Ohne greifende Sperre bleibt das Verhalten beim Umschwenken wie bisher: Das Ergebnis wird
    /// nicht entwertet (keine Prüfung, kein zusätzlicher Aufbau).
    @Test func withoutAnEnforcingLockASwitchBeforeTheScanIsNotInvalidated() async throws {
        let catalog = try makeCatalog()
        let new = catalog.new
        let store = bed.makeStore(catalog.container, readRecentAdditions: scanAfter(catalog, flipTo: { new }))
        let slides = await store.slides(sourceID: catalog.sourceID, kind: .vod, hiddenGroupKeys: [])
        #expect(slides.map(\.title).contains("Film Nachts"))
    }

    @Test func everythingLockedBuildsNothingAndReadsNothing() async throws {
        let catalog = try makeCatalog()
        let scans = PrefetchCounter()
        let store = bed.makeStore(catalog.container, readRecentAdditions: { _, _ in
            await MainActor.run { scans.count += 1 }
            throw CancellationError()
        })
        let slides = await store.slides(
            sourceID: catalog.sourceID, kind: .vod, hiddenGroupKeys: [], locks: .lockEverything
        )
        #expect(slides.isEmpty)
        #expect(scans.count == 0)
    }

    /// Eine Datei aus offener Sitzung (Abdruck `nil`) gilt unter greifender Sperre als veraltet: Der
    /// Kopf wird neu gebaut statt aus der Datei gelesen — sonst stünden dort die Namen der
    /// Erwachsenen-Kategorie.
    @Test func aFileBuiltInAnOpenSessionIsStaleWhileLocked() async throws {
        let catalog = try makeCatalog()
        switchMarker(catalog, to: catalog.new)
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let open = await bed.makeStore(catalog.container, fileStore: CatalogHeroFileStore(directoryURL: directory))
            .slides(sourceID: catalog.sourceID, kind: .vod, hiddenGroupKeys: [])
        #expect(open.map(\.title).contains("Film Nachts"))

        let locked = await bed.makeStore(catalog.container, fileStore: CatalogHeroFileStore(directoryURL: directory))
            .slides(sourceID: catalog.sourceID, kind: .vod, hiddenGroupKeys: [], locks: snapshot)
        #expect(locked.map(\.title) == ["Film Kino"])

        // Und umgekehrt: Eine unter Sperre gebaute Datei zeigt offen den vollen Kopf (anderer Abdruck).
        let reopened = await bed.makeStore(catalog.container, fileStore: CatalogHeroFileStore(directoryURL: directory))
            .slides(sourceID: catalog.sourceID, kind: .vod, hiddenGroupKeys: [])
        #expect(reopened.map(\.title).contains("Film Nachts"))
    }

    /// **B-902 PR 4b (Plan 11, Jugendschutz):** Ein gesperrter Katalogeintrag mit passender, **bereits
    /// gespeicherter** TMDB-Zeile (Plakat, Text, Wertung) erscheint nicht im Kopf. Die TMDB-Zeile ist eine
    /// Anzeige und nie ein Sperrkriterium — entschieden wird nach Kategorie und Eintrag.
    @Test func aLockedEntryWithAStoredTMDBRowNeverAppearsInTheHeader() async throws {
        let catalog = try makeCatalog()
        switchMarker(catalog, to: catalog.new)
        let nachts = try #require(EnrichmentIdentity(title: "Film Nachts", mediaType: .movie)).searchKey
        try await TMDBTitleStore.make(modelContainer: catalog.container).store(
            TMDBTitleDetails(
                tmdbID: 77, mediaType: .movie, posterURL: "https://image.tmdb.org/t/p/w500/adult.jpg",
                plotDeu: "Harmloser TMDB-Text", plotEng: "Harmloser TMDB-Text", genre: "Familie", year: 2001,
                rating: "8.1", voteCount: 900, matchedTitle: "Film Nachts", hasFullDetails: true
            ),
            searchKey: nachts
        )

        let locked = await bed.makeStore(catalog.container).slides(
            sourceID: catalog.sourceID, kind: .vod, hiddenGroupKeys: [], locks: snapshot
        )

        #expect(locked.map(\.title) == ["Film Kino"])
        #expect(!locked.contains { $0.posterURL?.contains("adult") == true }, "kein TMDB-Plakat des gesperrten Titels")
        #expect(!locked.contains { $0.overview == "Harmloser TMDB-Text" }, "kein TMDB-Text des gesperrten Titels")

        // Gegenprobe: ohne Sperre erscheint der Titel samt TMDB-Plakat — der Test unterscheidet etwas.
        let open = await bed.makeStore(catalog.container).slides(
            sourceID: catalog.sourceID, kind: .vod, hiddenGroupKeys: []
        )
        let nachtsFolie = try #require(open.first { $0.title == "Film Nachts" })
        #expect(nachtsFolie.overview == "Harmloser TMDB-Text")
    }
}

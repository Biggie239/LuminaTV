import Foundation
import SwiftData
import Testing
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

// Inhalts-Suite des Katalog-Kopfes — aus `CatalogHeroStoreHostedTests.swift` ausgelagert
// (Dateilänge); der gemeinsame Aufbau `HeroStoreBed` liegt weiterhin dort.

/// B-782 PR 2 — Was der Kopf zeigt: Plakat-Rangfolge, Leerfälle, Policy-Schalter und der Deckel.
@Suite("CatalogHeroStore · Inhalt")
@MainActor
struct CatalogHeroStoreContentHostedTests {
    private let bed = HeroStoreBed()
    // MARK: - Der Kopf steht auch ohne TMDB

    /// Der wichtigste Fall des ganzen Vorhabens: **Ohne TMDB-Schlüssel ist der Kopf trotzdem voll**
    /// — aus Anbieter-Plakaten, ohne einen einzigen Netzabruf. Genau das war der Befund, der die
    /// Plakat-Variante gegenüber der Szenenbild-Variante billig gemacht hat.
    @Test func ohneSchluesselStehtDerKopfAusAnbieterPlakaten() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(
            container, streamID: "a", name: "Film A", sourceID: sourceID,
            logoURL: "https://anbieter.test/a.jpg", firstSeenDaysAgo: 1
        )
        try bed.insertMovie(
            container, streamID: "b", name: "Film B", sourceID: sourceID,
            logoURL: "https://anbieter.test/b.jpg", firstSeenDaysAgo: 5
        )

        let slides = await bed.makeStore(container).slides(
            sourceID: sourceID, kind: .vod, hiddenGroupKeys: []
        )

        #expect(slides.map(\.title) == ["Film A", "Film B"])
        #expect(slides.map(\.posterURL) == ["https://anbieter.test/a.jpg", "https://anbieter.test/b.jpg"])
        #expect(slides.allSatisfy { $0.pot == .recent })
    }

    /// Das Anbieter-Plakat gewinnt gegen jeden Nachschlag. Ohne diese Reihenfolge holte der Kopf
    /// für Titel, die längst ein Bild haben, ein zweites aus dem Netz.
    @Test func anbieterPlakatGewinnt() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(
            container, streamID: "a", name: "Film A", sourceID: sourceID,
            logoURL: "https://anbieter.test/a.jpg"
        )

        let slides = await bed.makeStore(container).slides(
            sourceID: sourceID, kind: .vod, hiddenGroupKeys: []
        )

        #expect(slides.first?.posterURL == "https://anbieter.test/a.jpg")
    }

    /// Ein Titel ganz ohne Bild und ohne erreichbaren Nachschlag verhindert den Kopf nicht: Ist
    /// KEIN Kandidat bebildert, bleibt genau ein typografischer Platz stehen (Plan 4.4 Nr. 5).
    @Test func ohneJedesPlakatBleibtGenauEinPlatz() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(container, streamID: "a", name: "Film A", sourceID: sourceID, firstSeenDaysAgo: 1)
        try bed.insertMovie(container, streamID: "b", name: "Film B", sourceID: sourceID, firstSeenDaysAgo: 5)

        let slides = await bed.makeStore(container).slides(
            sourceID: sourceID, kind: .vod, hiddenGroupKeys: []
        )

        #expect(slides.count == 1)
        #expect(slides.first?.posterURL == nil)
        #expect(slides.first?.title == "Film A")
    }

    /// Ein leerer Katalog ergibt einen leeren Kopf — und keinen Platzhalter-Platz.
    @Test func leererKatalogErgibtKeinenKopf() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)

        let slides = await bed.makeStore(container).slides(
            sourceID: sourceID, kind: .vod, hiddenGroupKeys: []
        )

        #expect(slides.isEmpty)
    }

    /// Live hat keinen Kopf — ausdrücklich, statt zufällig die Filmliste zu treffen.
    @Test func liveHatKeinenKopf() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(container, streamID: "a", name: "Film A", sourceID: sourceID)

        let slides = await bed.makeStore(container).slides(
            sourceID: sourceID, kind: .live, hiddenGroupKeys: []
        )

        #expect(slides.isEmpty)
    }

    // MARK: - Policy-Tor

    /// Sind die Bilder abgeschaltet, bleibt der Kopf ohne Plakat — aber er verschwindet nicht.
    /// Der Titel steht weiter, und die Kategorie trägt den Untertitel.
    @Test func ohneBilderStehtDerKopfOhnePlakat() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(
            container, streamID: "a", name: "Film A", sourceID: sourceID, group: "Action",
            logoURL: "https://anbieter.test/a.jpg"
        )

        let store = bed.makeStore(container, policy: EnrichmentPolicy(
            enrichmentEnabled: true, artworkEnabled: false, informationEnabled: true,
            creditsEnabled: false
        ))
        let slides = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        // Das ANBIETER-Bild bleibt: Der Schalter regelt TMDB, nicht die Daten der Quelle.
        #expect(slides.first?.posterURL == "https://anbieter.test/a.jpg")
        #expect(slides.first?.categoryTitle == "Action")
    }

    /// Sind die Informationen abgeschaltet, bleiben Beschreibung, Jahr und Genre leer — dieselbe
    /// Regel wie auf den beiden Home-Bühnen (B-596/B-597). Die Anbieter-Wertung der Katalogzeile
    /// bleibt (B-822 PR 5a-2): Sie ist keine TMDB-Auskunft und verlässt das Gerät nie.
    @Test func ohneInformationenBleibenDieTexteLeer() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        let film = try bed.insertMovie(
            container, streamID: "a", name: "Film A", sourceID: sourceID,
            logoURL: "https://anbieter.test/a.jpg"
        )
        film.providerRating = "6.5"
        try container.mainContext.save()

        let store = bed.makeStore(container, policy: EnrichmentPolicy(
            enrichmentEnabled: true, artworkEnabled: true, informationEnabled: false,
            creditsEnabled: false
        ))
        let slides = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        let erste = try #require(slides.first)
        #expect(erste.overview == nil)
        #expect(erste.ratingText == "6.5")
        #expect(erste.yearText == nil)
        #expect(erste.genreText == nil)
    }

    // MARK: - Gleichnamige Titel

    /// Der Kopf liest die Zeile SEINER Kennung. Unter dem Namen liegt auch die
    /// (neuere) Zeile eines gleichnamigen anderen Films; früher entschied die Datenbank ohne
    /// Ordnung, welche der beiden im Kopf erschien. Das Jahr belegt die richtige Zeile; die Wertung
    /// kommt seit B-822 PR 5a-2 aus der Katalogzeile und ist von den Zwillingen unabhängig.
    @Test func theHeadShowsTheYearOfTheRightTwinAndTheRowsRating() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        let channel = try bed.insertMovie(
            container, streamID: "z2", name: "Der Zwilling", sourceID: sourceID, firstSeenDaysAgo: 1
        )
        channel.providerTMDBID = 2
        channel.providerRating = "6.1"
        try container.mainContext.save()
        let name = try #require(EnrichmentIdentity(title: "Der Zwilling", mediaType: .movie)).searchKey
        let anreicherung = TMDBTitleStore.make(modelContainer: container)
        let jetzt = Date()
        // Der Zwilling (Kennung 1) ist NEUER als die eigene Zeile (Kennung 2).
        for (id, alter) in [(2, 3_600.0), (1, 0.0)] {
            try await anreicherung.store(
                TMDBTitleDetails(
                    tmdbID: id, mediaType: .movie, year: 2000 + id, matchedTitle: "Der Zwilling",
                    artworkLanguage: MetadataContentLanguage.current.rawValue
                ),
                searchKey: name, fetchedAt: jetzt.addingTimeInterval(-alter)
            )
        }

        let slides = await bed.makeStore(container).slides(
            sourceID: sourceID, kind: .vod, hiddenGroupKeys: []
        )

        let erste = try #require(slides.first)
        #expect(erste.ratingText == "6.1")
        #expect(erste.yearText == "2002")
    }

    // MARK: - Deckel

    /// Der Kopf hat zehn Plätze, auch wenn der Katalog mehr hergibt.
    @Test func hoechstensZehnPlaetze() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        for index in 0..<12 {
            try bed.insertMovie(
                container, streamID: "m\(index)", name: "Film \(index)", sourceID: sourceID,
                logoURL: "https://anbieter.test/\(index).jpg",
                firstSeenDaysAgo: Double(index + 1)
            )
        }

        let slides = await bed.makeStore(container).slides(
            sourceID: sourceID, kind: .vod, hiddenGroupKeys: []
        )

        #expect(slides.count == CatalogHeroSelection.slideLimit)
        #expect(slides.count == 10)
    }

    /// **Altwert `hasAPIKey == true` im v5-Dateischlüssel (B-824; seit B-902 PR 8 ohne TheTVDB-Schlüsselzustand).**
    /// Eine Datei, die ein früherer Stand mit `hasAPIKey == true` abgelegt hat, wird vom Kopf nicht ausgeliehen:
    /// Er schreibt `hasAPIKey` immer als `false`, der Schlüssel weicht ab, der Kopf baut neu — und die neue
    /// Datei trägt `false`.
    @Test func aFileWithTheOldHasAPIKeyValueIsNotLentAndIsRebuilt() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(
            container, streamID: "a", name: "Film A", sourceID: sourceID,
            logoURL: "https://anbieter.test/a.jpg"
        )
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileStore = CatalogHeroFileStore(directoryURL: directory)

        // Eine gültige Datei bauen lassen und ihren Schlüssel dann direkt mit dem Altwert überschreiben.
        _ = await bed.makeStore(container, fileStore: fileStore)
            .slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        let built = try #require(await fileStore.stored(sourceID: sourceID, kind: .vod))
        let old = built.key
        let oldKey = CatalogHeroCacheKey(
            sourceID: old.sourceID, kind: old.kind, catalogGeneration: old.catalogGeneration,
            derivationVersion: old.derivationVersion, trendFetchedAt: old.trendFetchedAt,
            contentLanguage: old.contentLanguage, hiddenGroups: old.hiddenGroups, startGroups: old.startGroups,
            allowsArtwork: old.allowsArtwork, allowsInformation: old.allowsInformation, hasAPIKey: true,
            hasTMDBKey: old.hasTMDBKey, lockFingerprint: old.lockFingerprint
        )
        let ticket = await fileStore.currentTicket()
        try await fileStore.write(slides: built.slides, key: oldKey, ticket: ticket)
        #expect(try #require(await fileStore.stored(sourceID: sourceID, kind: .vod)).key.hasAPIKey)

        try bed.insertMovie(
            container, streamID: "b", name: "Film B", sourceID: sourceID,
            logoURL: "https://anbieter.test/b.jpg", firstSeenDaysAgo: 1
        )
        let slides = await bed.makeStore(container, fileStore: fileStore)
            .slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        #expect(slides.map(\.title) == ["Film B", "Film A"], "neu gebaut, nicht aus der alten Datei")
        #expect(slides.map(\.posterURL) == ["https://anbieter.test/b.jpg", "https://anbieter.test/a.jpg"])
        let neu = try #require(await fileStore.stored(sourceID: sourceID, kind: .vod))
        #expect(!neu.key.hasAPIKey)
    }
}

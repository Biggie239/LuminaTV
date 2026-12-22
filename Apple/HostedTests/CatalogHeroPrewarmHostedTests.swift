import Foundation
import SwiftData
import Testing
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

// B-800 — Welche Plakate der Katalog-Kopf beim Erscheinen vorwärmt.
//
// **Was diese Suite prüft, und warum sie neben den Package-Tests steht.** Dass die Geometrie die
// richtigen fünf Plätze nennt, ist im Paket geprüft (`CoverflowStageGeometryTests`). Hier geht es um
// die Verdrahtung: dass der Speicher genau diese fünf tatsächlich anfragt — und die geparkte
// Adresse nicht.
//
// **Die Verwechslung, die das teuer macht.** Der Vorgänger-Kopf zeigte ein Plakat, die Bühne zeigt
// fünf. „Die ersten fünf der Liste nehmen" liegt nahe und ist falsch: Bei sechs Plätzen steht der
// vierte Slide unsichtbar geparkt, während der sechste links außen auf der Bühne steht. Genau so
// war es gebaut, und der Kaltstart hätte eine leere Karte gezeigt.
//
// Hosted, weil `CatalogHeroStore` im App-Ziel lebt. Der Bildspeicher ist durch einen Mitschnitt
// ersetzt; es geht kein Abruf ins Netz.
@MainActor
@Suite struct CatalogHeroPrewarmHostedTests {
    /// Ein einzelner Vorwärm-Aufruf, so wie er beim Bildspeicher ankäme.
    struct PrefetchCall: Equatable {
        let url: URL
        let size: CGSize
        let scale: CGFloat
    }

    /// Nimmt die Vorwärm-Aufrufe entgegen, statt sie an den Bildspeicher weiterzureichen.
    final class PrefetchRecorder {
        private(set) var calls: [PrefetchCall] = []
        var urls: [String] { calls.map(\.url.absoluteString) }

        func record(_ url: URL, _ size: CGSize, _ scale: CGFloat) {
            calls.append(PrefetchCall(url: url, size: size, scale: scale))
        }
    }

    /// **Ausdrücklich ohne CloudKit.** Ein nacktes `ModelConfiguration(isStoredInMemoryOnly:)` steht
    /// auf `.automatic` (siehe `ModelContainerFactory.makeInMemoryContainer`). Mit dieser Konfiguration
    /// stürzte die Suite sporadisch mit `No eligible connection available` ab; vermutet wird ein im
    /// App-Host angehängter CloudKit-Spiegel, der sich ohne Konto wieder abbaut, während der Kopf liest.
    private func makeContainer() throws -> ModelContainer {
        try ModelContainerFactory.makeInMemoryContainer()
    }

    private func poster(_ index: Int) -> String { "https://example.invalid/poster-\(index).jpg" }

    /// Legt `count` Filme an, den mit Index 0 als neuesten. Ohne TMDB-Schlüssel füllt der Kopf
    /// ausschließlich aus „zuletzt hinzugekommen", die Reihenfolge ist damit vorhersagbar.
    private func makeStore(
        movieCount: Int,
        recorder: PrefetchRecorder
    ) throws -> (store: CatalogHeroStore, sourceID: UUID) {
        let container = try makeContainer()
        let sourceID = UUID()
        let context = container.mainContext
        let source = Source(kind: .m3uURL, displayName: "Test")
        source.id = sourceID
        context.insert(source)

        for index in 0..<movieCount {
            let channel = CachedChannel(
                streamID: "s\(index)",
                name: "Film \(index)",
                logoURL: poster(index),
                groupTitle: "Filme",
                kind: .vod,
                sourceID: sourceID
            )
            // Index 0 ist der neueste; jeder folgende einen Tag älter.
            channel.firstSeenAt = Date().addingTimeInterval(-Double(index + 1) * 3600)
            context.insert(channel)
        }
        try context.save()

        let store = CatalogHeroStore(
            container: container,
            artwork: RailArtworkStore(
                loader: ArtworkLoaderProvider(container: container).loader,
                policy: { EnrichmentPolicy(enrichmentEnabled: true) }
            ),
            trending: TrendingRailHostedFixture.leererStore(container: container),
            fileStore: CatalogHeroFileStore(
                directoryURL: FileManager.default.temporaryDirectory
                    .appending(path: "catalog-hero-prewarm-\(UUID().uuidString)", directoryHint: .isDirectory)
            ),
            policy: {
                EnrichmentPolicy(
                    enrichmentEnabled: true, artworkEnabled: true,
                    informationEnabled: true, creditsEnabled: false
                )
            },
            prefetchPoster: { url, size, scale in recorder.record(url, size, scale) }
        )
        return (store, sourceID)
    }

    @Test func sixSlidesWarmTheFiveVisibleOnesAndNeverTheParkedOne() async throws {
        let recorder = PrefetchRecorder()
        let (store, sourceID) = try makeStore(movieCount: 6, recorder: recorder)

        let slides = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        #expect(slides.count == 6)

        // Die Erwartung kommt aus derselben Geometrie, die auch die Bühne zeichnet — nicht aus einer
        // zweiten, hier abgeschriebenen Reihenfolge.
        let visible = CoverflowStageGeometry.visibleSlideIndices(slideCount: slides.count)
        let expected = visible.compactMap { slides[$0].posterURL }
        #expect(expected.count == 5)
        #expect(recorder.urls == expected)

        let parked = Set(0..<slides.count).subtracting(visible)
        #expect(parked.count == 1)
        for index in parked {
            #expect(!recorder.urls.contains(slides[index].posterURL ?? ""))
        }
    }

    @Test func warmingUsesTheLargestMobileStageCardSize() async throws {
        // B-815: pad-Karte @ 3× — größer als phone@3×, damit compact→regular keinen Fehltreffer
        // erzeugt. Bliebe die Größe beim alten Kopf- oder phone-Maß, gälte der Treffer als zu
        // klein und das Bild würde ein zweites Mal geholt (B-673).
        let recorder = PrefetchRecorder()
        let (store, sourceID) = try makeStore(movieCount: 6, recorder: recorder)
        _ = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        #expect(!recorder.calls.isEmpty)
        for call in recorder.calls {
            #expect(call.size == CoverflowStageMetrics.mobilePrewarm.cardSize)
            #expect(call.scale == CoverflowStageMetrics.mobilePrewarmDisplayScale)
        }
    }

    @Test func fewerSlidesWarmAllOfThemAndProduceNoExtraRequests() async throws {
        for count in 1...5 {
            let recorder = PrefetchRecorder()
            let (store, sourceID) = try makeStore(movieCount: count, recorder: recorder)
            let slides = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
            #expect(slides.count == count)
            #expect(recorder.calls.count == count)
            #expect(Set(recorder.urls) == Set(slides.compactMap(\.posterURL)))
        }
    }

    @Test func anEmptyCatalogWarmsNothing() async throws {
        let recorder = PrefetchRecorder()
        let (store, sourceID) = try makeStore(movieCount: 0, recorder: recorder)
        let slides = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        #expect(slides.isEmpty)
        #expect(recorder.calls.isEmpty)
    }
}

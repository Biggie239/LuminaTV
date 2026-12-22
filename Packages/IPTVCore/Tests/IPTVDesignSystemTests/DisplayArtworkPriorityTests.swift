import Testing
@testable import IPTVDesignSystem

@Suite("DisplayArtworkPriority")
struct DisplayArtworkPriorityTests {
    @Test("usable verwirft nil, leer und Whitespace")
    func usableRejectsBlank() {
        #expect(DisplayArtworkPriority.usable(nil) == nil)
        #expect(DisplayArtworkPriority.usable("") == nil)
        #expect(DisplayArtworkPriority.usable("   ") == nil)
        #expect(DisplayArtworkPriority.usable("https://img/a.jpg") == "https://img/a.jpg")
    }

    @Test("Serienkarte: TMDB vor Anbieterlogo")
    func seriesCardPrefersTMDB() {
        #expect(
            DisplayArtworkPriority.seriesCardPoster(
                tmdbPoster: "https://tmdb/cover.jpg",
                providerLogo: "https://provider/still.jpg"
            ) == "https://tmdb/cover.jpg"
        )
        #expect(
            DisplayArtworkPriority.seriesCardPoster(
                tmdbPoster: nil,
                providerLogo: "https://provider/still.jpg"
            ) == "https://provider/still.jpg"
        )
        #expect(
            DisplayArtworkPriority.seriesCardPoster(tmdbPoster: "", providerLogo: nil) == nil
        )
    }

    @Test("Serienkarte: Whitespace-TMDB gibt dem Provider den Vortritt")
    func seriesCardWhitespaceTMDBFallsToProvider() {
        #expect(
            DisplayArtworkPriority.seriesCardPoster(
                tmdbPoster: "  ",
                providerLogo: "https://provider/still.jpg"
            ) == "https://provider/still.jpg"
        )
    }

    @Test("Breitbild: Backdrop vor Poster, sonst nil")
    func wideStagePrefersBackdrop() {
        #expect(
            DisplayArtworkPriority.wideStageImage(
                backdrop: "https://tmdb/backdrop.jpg",
                providerOrPoster: "https://provider/poster.jpg"
            ) == "https://tmdb/backdrop.jpg"
        )
        #expect(
            DisplayArtworkPriority.wideStageImage(
                backdrop: nil,
                providerOrPoster: "https://provider/poster.jpg"
            ) == "https://provider/poster.jpg"
        )
        #expect(
            DisplayArtworkPriority.wideStageImage(backdrop: "  ", providerOrPoster: nil) == nil
        )
    }

    @Test("Breitbild: unavailable Provider fällt aus, Backdrop bleibt")
    func wideStageDropsUnavailableProvider() {
        let dead = "https://provider/dead.jpg"
        #expect(
            DisplayArtworkPriority.wideStageImage(
                backdrop: nil,
                providerOrPoster: dead,
                isUnavailable: { $0 == dead }
            ) == nil
        )
        #expect(
            DisplayArtworkPriority.wideStageImage(
                backdrop: "https://tmdb/backdrop.jpg",
                providerOrPoster: dead,
                isUnavailable: { $0 == dead }
            ) == "https://tmdb/backdrop.jpg"
        )
        #expect(
            DisplayArtworkPriority.wideStageImage(
                backdrop: nil,
                providerOrPoster: "https://provider/ok.jpg",
                isUnavailable: { $0 == dead }
            ) == "https://provider/ok.jpg"
        )
    }

    @Test("B-889-Rückfall: totes Szenenbild fällt aus, Plakat rückt nach")
    func wideStageDropsUnavailableBackdrop() {
        let deadScene = "https://scene/dead.jpg"
        let poster = "https://provider/poster.jpg"
        #expect(DisplayArtworkPriority.wideStageImage(
            backdrop: deadScene, providerOrPoster: poster, isUnavailable: { $0 == deadScene }) == poster)
        #expect(DisplayArtworkPriority.wideStageImage(
            backdrop: deadScene, providerOrPoster: poster, isUnavailable: { _ in true }) == nil)
        #expect(DisplayArtworkPriority.wideStageImage(
            backdrop: deadScene, providerOrPoster: poster, isUnavailable: { _ in false }) == deadScene)
    }

    @Test("B-889: sceneBackdrop - an gewinnt TMDB, Anbieter füllt die Lücke")
    func sceneBackdropWithEnrichment() {
        let enriched = "https://tmdb/b.jpg"
        let panel = "https://panel/b.jpg"
        #expect(DisplayArtworkPriority.sceneBackdrop(
            enrichmentEnabled: true, enrichmentBackdrop: enriched, providerBackdrop: panel) == enriched)
        #expect(DisplayArtworkPriority.sceneBackdrop(
            enrichmentEnabled: true, enrichmentBackdrop: nil, providerBackdrop: panel) == panel)
        #expect(DisplayArtworkPriority.sceneBackdrop(
            enrichmentEnabled: true, enrichmentBackdrop: "  ", providerBackdrop: " \(panel) ") == panel)
        #expect(DisplayArtworkPriority.sceneBackdrop(
            enrichmentEnabled: true, enrichmentBackdrop: nil, providerBackdrop: "  ") == nil)
    }

    @Test("B-889: sceneBackdrop - aus zählt nur der Anbieter, nie TMDB")
    func sceneBackdropWithoutEnrichment() {
        let enriched = "https://tmdb/b.jpg"
        let panel = "https://panel/b.jpg"
        #expect(DisplayArtworkPriority.sceneBackdrop(
            enrichmentEnabled: false, enrichmentBackdrop: enriched, providerBackdrop: panel) == panel)
        #expect(DisplayArtworkPriority.sceneBackdrop(
            enrichmentEnabled: false, enrichmentBackdrop: enriched, providerBackdrop: nil) == nil)
        #expect(DisplayArtworkPriority.sceneBackdrop(
            enrichmentEnabled: false, enrichmentBackdrop: nil, providerBackdrop: "\t") == nil)
    }
}

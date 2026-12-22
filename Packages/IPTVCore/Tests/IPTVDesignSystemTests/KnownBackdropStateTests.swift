import Testing
@testable import IPTVDesignSystem

/// Der erste sichtbare Hero-Zustand darf kein Anbieterbild zeigen, solange
/// die lokale Lesung des gespeicherten TMDB-Bildes noch läuft.
@Suite("KnownBackdropState")
struct KnownBackdropStateTests {
    private let owner = "src/movie/1"
    private let provider = "https://provider/poster.jpg"
    private let stored = "https://image.tmdb.org/t/p/w1280/b.jpg"

    private func hero(
        _ state: KnownBackdropState, metadata: String? = nil, for id: String? = nil, enabled: Bool = true
    ) -> String? {
        state.heroImage(
            for: id ?? owner, enrichmentEnabled: enabled, metadataBackdrop: metadata, providerOrPoster: provider, isUnavailable: { _ in false }
        )
    }

    @Test("Noch nicht gelesen: kein Anbieterbild, neutrale Fläche")
    func unreadReleasesNoProviderImage() {
        #expect(hero(.unread) == nil)
        #expect(hero(KnownBackdropState.unread.beginningLoad(for: owner)) == nil)
    }

    @Test("Treffer: das gespeicherte Bild steht, nie das Anbieterbild")
    func hitShowsTheStoredImage() {
        let state = KnownBackdropState.unread.beginningLoad(for: owner).finishingRead(url: stored, for: owner)
        #expect(hero(state) == stored)
    }

    @Test("Bestätigter Fehltreffer: Anbieterbild als Erstbild, tote Adresse fällt aus")
    func confirmedMissReleasesTheProviderImage() {
        let state = KnownBackdropState.unread.finishingRead(url: nil, for: owner)
        #expect(hero(state) == provider)
        #expect(state.heroImage(
            for: owner, enrichmentEnabled: true, metadataBackdrop: nil, providerOrPoster: provider,
            isUnavailable: { $0 == provider }
        ) == nil)
        #expect(KnownBackdropState.unread.finishingRead(url: "  ", for: owner).reading == .miss)
    }

    @Test("Das Bild der Anreicherung gewinnt danach in jedem Zustand")
    func metadataBackdropWins() {
        let fresh = "https://image.tmdb.org/t/p/w1280/new.jpg"
        let miss = KnownBackdropState.unread.finishingRead(url: nil, for: owner)
        let hit = KnownBackdropState.unread.finishingRead(url: stored, for: owner)
        #expect(hero(miss, metadata: fresh) == fresh)
        #expect(hero(hit, metadata: fresh) == fresh)
        #expect(hero(.unread, metadata: fresh) == fresh)
    }

    @Test("Erneutes Laden desselben Titels verwirft den Treffer nicht vor der neuen Lesung")
    func reloadKeepsAHitOfTheSameTitle() {
        let hit = KnownBackdropState.unread.finishingRead(url: stored, for: owner)
        let reloading = hit.beginningLoad(for: owner)
        #expect(reloading == hit)
        #expect(hero(reloading) == stored)
    }

    @Test("Ein anderer Titel erbt weder Treffer noch Fehltreffer")
    func anotherTitleStartsUnread() {
        let hit = KnownBackdropState.unread.finishingRead(url: stored, for: owner)
        let miss = KnownBackdropState.unread.finishingRead(url: nil, for: owner)
        #expect(hero(hit, for: "src/movie/2") == nil, "schon vor dem Ladelauf kein fremdes Bild")
        #expect(hero(miss, for: "src/movie/2") == nil)
        #expect(hit.beginningLoad(for: "src/movie/2") == KnownBackdropState(owner: "src/movie/2", reading: .unread))
    }

    @Test("B-824: Bei ausgeschalteter Anreicherung steht das Anbieterbild sofort, ein alter Treffer nicht")
    func disabledEnrichmentReleasesTheProviderImageImmediately() {
        let hit = KnownBackdropState.unread.finishingRead(url: stored, for: owner)
        #expect(hero(.unread, enabled: false) == provider, "kein Wartezustand, auch ungelesen")
        #expect(hero(hit, enabled: false) == provider, "der gespeicherte TMDB-Treffer bleibt verborgen")
        #expect(hero(.unread, for: "src/movie/2", enabled: false) == provider)
    }
}

/// B-889: Anbieter-Querbild neben dem gespeicherten TMDB-Treffer.
extension KnownBackdropStateTests {
    private var panel: String { "https://image.tmdb.org/t/p/w1280/panel.jpg" }
    private var cached: String { "https://image.tmdb.org/t/p/w1280/cached.jpg" }

    private func scene(
        _ state: KnownBackdropState, metadata: String? = nil, providerBackdrop: String? = nil,
        for id: String? = nil, enabled: Bool = true, awaits: Bool = false,
        dead: Set<String> = []
    ) -> String? {
        state.heroImage(
            for: id ?? owner, enrichmentEnabled: enabled, metadataBackdrop: metadata,
            providerOrPoster: provider, providerBackdrop: providerBackdrop,
            awaitsProviderRead: awaits, isUnavailable: { dead.contains($0) }
        )
    }

    @Test("B-889: Ein Treffer schlägt das Anbieterbild")
    func aHitBeatsTheProviderBackdrop() {
        let state = KnownBackdropState.unread.finishingRead(url: stored, providerBackdrop: cached, for: owner)
        #expect(scene(state, providerBackdrop: panel) == stored)
    }

    @Test("B-889: Fehltreffer zeigt das Anbieterbild, ohne zeigt er das Plakat")
    func aMissShowsTheProviderBackdropOrThePoster() {
        let withCached = KnownBackdropState.unread.finishingRead(url: nil, providerBackdrop: cached, for: owner)
        let without = KnownBackdropState.unread.finishingRead(url: nil, for: owner)
        #expect(scene(withCached) == cached)
        #expect(scene(withCached, providerBackdrop: panel) == panel, "der Parameter kommt zuerst")
        #expect(scene(without, providerBackdrop: panel) == panel)
        #expect(scene(without) == provider)
    }

    @Test("B-889: Ein später eintreffendes Anbieterbild aus den Metadaten greift")
    func aLateProviderBackdropFromMetadataApplies() {
        let miss = KnownBackdropState.unread.finishingRead(url: nil, for: owner)
        #expect(scene(miss) == provider)
        #expect(scene(miss, providerBackdrop: panel) == panel)
    }

    @Test("B-889: Aus und wartend - ungelesen bleibt neutral, danach Bild oder Plakat")
    func disabledAndWaitingStaysNeutralUntilRead() {
        #expect(scene(.unread, enabled: false, awaits: true) == nil)
        #expect(scene(.unread, for: "src/movie/2", enabled: false, awaits: true) == nil)
        #expect(scene(.unread, providerBackdrop: panel, enabled: false, awaits: true) == panel)
        let readWith = KnownBackdropState.unread.finishingRead(url: nil, providerBackdrop: cached, for: owner)
        let readWithout = KnownBackdropState.unread.finishingRead(url: nil, for: owner)
        #expect(scene(readWith, enabled: false, awaits: true) == cached)
        #expect(scene(readWithout, enabled: false, awaits: true) == provider)
        #expect(scene(.unread, enabled: false, awaits: false) == provider, "ohne Warten wie bisher")
    }

    @Test("B-889: Aus mit altem TMDB-Treffer zeigt nie den Treffer")
    func disabledNeverShowsAStoredTMDBHit() {
        let hit = KnownBackdropState.unread.finishingRead(url: stored, providerBackdrop: cached, for: owner)
        #expect(scene(hit, enabled: false, awaits: true) == cached)
        let hitOnly = KnownBackdropState.unread.finishingRead(url: stored, for: owner)
        #expect(scene(hitOnly, enabled: false, awaits: true) == provider)
    }

    @Test("B-889-Rückfall: Totes Metadaten-Szenenbild fällt auf Anbieter-Szene, sonst Plakat")
    func deadMetadataBackdropFallsBack() {
        let dead = "https://scene/dead.jpg"
        let state = KnownBackdropState.unread.finishingRead(url: nil, providerBackdrop: cached, for: owner)
        #expect(scene(state, metadata: dead, dead: [dead]) == cached)
        let without = KnownBackdropState.unread.finishingRead(url: nil, for: owner)
        #expect(scene(without, metadata: dead, dead: [dead]) == provider)
        #expect(scene(without, metadata: dead) == dead, "lebend unverändert")
    }

    @Test("B-889-Rückfall: Toter TMDB-Treffer lässt das Anbieter-Querbild nachrücken")
    func deadTMDBHitFallsBackToProviderScene() {
        let hit = KnownBackdropState.unread.finishingRead(url: stored, for: owner)
        #expect(scene(hit, providerBackdrop: panel, dead: [stored]) == panel)
        #expect(scene(hit, dead: [stored]) == provider, "ohne Anbieter-Szene das Plakat")
        #expect(scene(hit, providerBackdrop: panel) == stored)
    }

    @Test("B-889: Ein fremder Titel erbt kein gespeichertes Anbieterbild")
    func anotherTitleInheritsNoProviderBackdrop() {
        let state = KnownBackdropState.unread.finishingRead(url: nil, providerBackdrop: cached, for: owner)
        #expect(scene(state, for: "src/movie/2") == nil)
        #expect(scene(state, for: "src/movie/2", enabled: false, awaits: true) == nil)
        #expect(scene(state, providerBackdrop: panel, for: "src/movie/2", enabled: false, awaits: true) == panel)
    }

    @Test("B-889: Eine tote Anbieteradresse fällt aufs Plakat")
    func aDeadProviderBackdropFallsBackToThePoster() {
        let state = KnownBackdropState.unread.finishingRead(url: nil, providerBackdrop: cached, for: owner)
        #expect(scene(state, dead: [cached]) == provider)
        #expect(scene(state, providerBackdrop: panel, dead: [panel]) == cached, "nächste brauchbare Adresse")
        #expect(scene(state, providerBackdrop: panel, dead: [panel, cached]) == provider)
        #expect(scene(state, enabled: false, awaits: true, dead: [cached]) == provider)
    }

    @Test("B-889: beginningLoad desselben Titels behält den Stand samt Anbieterbild")
    func reloadingTheSameTitleKeepsTheProviderBackdrop() {
        let state = KnownBackdropState.unread.finishingRead(url: nil, providerBackdrop: cached, for: owner)
        #expect(state.beginningLoad(for: owner) == state)
        #expect(state.beginningLoad(for: owner).providerBackdrop == cached)
        #expect(state.beginningLoad(for: "src/movie/2").providerBackdrop == nil)
    }
}

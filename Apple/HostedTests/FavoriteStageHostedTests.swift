import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-979 PR 1 und 2: Die Start-Bühne aus den Favoriten an der **echten** Startseite (`HomeContent`) — nach dem Muster von
/// `RealHomeBed` aus `StartStageRebuildHostedTests` (dort `private`, mit festem Katalog und ohne Sperre, deshalb hier ein
/// eigener Prüfstand mit denselben Bausteinen). Gemessen wird der **erste Durchgang** jedes Aufbaus (Cache-Pfad): Der
/// Aufbau wird danach am Haltepunkt `onMidRebuild` angehalten, damit Netz und Bilderkette ruhen. Beobachtet wird, was die
/// Slideshow meldet (`HomeRebuildProbe.slideshowSink`); die Kennungen verraten, ob eine Folie aus den Favoriten
/// (`fav-…`, `priv-…`) oder aus der Kategorie (`cat-…`) stammt.
@MainActor
@Suite(.serialized) struct FavoriteStageHostedTests {
    // MARK: - 1 Favoriten mit Bild

    @Test func chosenFavoritesWithImagesFillTheStageAndTheSeedDecidesTheSelection() async throws {
        let all = (1...8).map { "fav-\($0)" }
        var results: [[String]] = []
        for seed: UInt64 in [3, 11] {
            let bed = try await StageBed(seed: seed, stars: all, favoritesChosen: true)
            defer { bed.tearDown() }
            let stage = try #require(await bed.waitForStage { $0.count == HeroSlideSelection.slideLimit })
            #expect(stage.allSatisfy { $0.hasPrefix("fav-") }, "nur Favoriten, keine Kategorie-Folien: \(stage)")
            #expect(stage.count <= HeroSlideSelection.slideLimit)
            #expect(Set(stage).count == stage.count)
            results.append(stage)
            await bed.close()
        }
        #expect(results[0] != results[1], "zwei Seeds, dieselbe Auswahl und Reihenfolge: \(results)")
    }

    // MARK: - 2 Rückfall

    @Test func noFavoritesFallBackToTheCategoryAndKeepTheChoice() async throws {
        let bed = try await StageBed(seed: 5, stars: [], favoritesChosen: true)
        defer { bed.tearDown() }
        let stage = try #require(await bed.waitForStage { !$0.isEmpty })
        #expect(stage.allSatisfy { $0.hasPrefix("cat-") }, "Kategorie erwartet: \(stage)")
        #expect(HeroGroupSelectionStore.favoritesChosen(sourceID: bed.sourceID), "Die Wahl bleibt gespeichert (E10)")
        #expect(HeroGroupSelectionStore.stored(sourceID: bed.sourceID) == .selected(groupTitle: "Kategorie"))
        await bed.close()
    }

    @Test func favoritesWithoutAnImageFallBackToTheCategoryAndKeepTheChoice() async throws {
        let bed = try await StageBed(seed: 5, stars: ["fav-nologo"], favoritesChosen: true)
        defer { bed.tearDown() }
        let stage = try #require(await bed.waitForStage { !$0.isEmpty })
        #expect(stage.allSatisfy { $0.hasPrefix("cat-") }, "Favorit ohne Bild gehört nicht auf die Bühne: \(stage)")
        #expect(HeroGroupSelectionStore.favoritesChosen(sourceID: bed.sourceID))
        #expect(HeroGroupSelectionStore.stored(sourceID: bed.sourceID) == .selected(groupTitle: "Kategorie"))
        await bed.close()
    }

    // MARK: - 3 Neuer Stern bei gespeicherter Wahl (E10)

    @Test func aNewStarBringsTheFavoritesBackAndRemovingItReturnsToTheCategory() async throws {
        let bed = try await StageBed(seed: 5, stars: [], favoritesChosen: true)
        defer { bed.tearDown() }
        let first = try #require(await bed.waitForStage { !$0.isEmpty })
        #expect(first.allSatisfy { $0.hasPrefix("cat-") })
        let star = try bed.addStar("fav-1")
        #expect(await bed.waitForStage { $0 == ["fav-1"] } != nil, "Der neue Stern holte die Favoriten nicht zurück: \(bed.latest)")
        bed.removeStar(star)
        #expect(await bed.waitForStage { !$0.isEmpty && $0.allSatisfy { $0.hasPrefix("cat-") } } != nil,
                "Ohne Stern kam die Kategorie nicht zurück: \(bed.latest)")
        #expect(HeroGroupSelectionStore.favoritesChosen(sourceID: bed.sourceID))
        await bed.close()
    }

    // MARK: - 4 Jugendschutz

    @Test func aFavoriteInALockedGroupNeverAppearsOnTheStageUnderAnEnforcingLock() async throws {
        let locked = try await StageBed(seed: 5, stars: ["priv-1", "fav-1"], favoritesChosen: true, pin: true)
        defer { locked.tearDown() }
        let stage = try #require(await locked.waitForStage { !$0.isEmpty })
        #expect(stage == ["fav-1"], "gesperrter Favorit auf der Bühne: \(stage)")
        #expect(HeroGroupSelectionStore.favoritesChosen(sourceID: locked.sourceID), "Die Wahl bleibt erhalten")
        await locked.close()

        // Gegenprobe: Ohne Sperre steht der Favorit sehr wohl auf der Bühne — der Test oben beweist also etwas.
        let open = try await StageBed(seed: 5, stars: ["priv-1", "fav-1"], favoritesChosen: true)
        defer { open.tearDown() }
        let all = try #require(await open.waitForStage { $0.count == 2 })
        #expect(Set(all) == ["priv-1", "fav-1"])
        await open.close()
    }
}

// MARK: - Prüfstand

/// **Die Bildadressen des Prüfstands antworten** (B-979, Diagnose der „verschwindenden“ Folie): Die Bühne lädt das Bild der
/// gezeigten Folie wirklich (`URLSession.shared`). Ohne Antwort (kein DNS für `anbieter.test`) meldet die Ansicht die Adresse
/// als tot (B-889: Bühne und Auswahl verwerfen tote Bilder — gewollt), die Favoriten-Folie hat danach kein Bild (E5) und die Bühne
/// fällt auf die Kategorie zurück — **je nach Zeitpunkt des Fehlschlags**, also nicht deterministisch. Protokoll des roten Laufs:
/// `0.07 s ["xs-1"] tot=[]`, danach `0.13 s ["cat-3","cat-1","cat-2"] tot=["xs-1"]`. Dieses Protokoll liefert 200 mit einem
/// echten Bild.
class StageBedImageProtocol: URLProtocol {
    @MainActor private static var users = 0

    static let png: Data = UIGraphicsImageRenderer(size: CGSize(width: 800, height: 1_200), format: {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return format
    }()).pngData { context in
        UIColor.darkGray.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 800, height: 1_200))
    }

    @MainActor static func register() {
        if users == 0 { URLProtocol.registerClass(StageBedImageProtocol.self) }
        users += 1
    }

    @MainActor static func unregister() {
        users -= 1
        if users == 0 { URLProtocol.unregisterClass(StageBedImageProtocol.self) }
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "anbieter.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/png"])
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.png)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Die Serien-Favoriten des Prüfstands: Xtream (Kanalzeile je Serie) und M3U-Verzeichnis.
struct StageSeriesStars {
    var xtream: [String] = []
    var directory: [String] = []
}

@MainActor final class StageBed: HostedWindowOwner {
    let sceneID = UUID()
    let sourceID = UUID()
    let container: ModelContainer
    var retainedUntilTeardown: [AnyObject] { [container] }
    let window: UIWindow
    private let previousStyle: Any?
    /// Das Jugendschutz-Modell der Startseite (für Tests, die den Sperrstand wechseln).
    private(set) var model: ParentalControlModel?
    /// Protokoll der Bühnenfolgen mit Zeit und dem Stand „Bild unerreichbar“ je Logo-Adresse (Diagnose, B-979).
    private(set) var trace: [String] = []
    private let started = ContinuousClock.now
    private var artworkProvider: ArtworkLoaderProvider?
    /// Die zuletzt gemeldete Folienfolge als Kurz-Kennungen (`fav-1`, `cat-2` …).
    private(set) var latest: [String] = []
    /// Jede gemeldete Folienfolge in Reihenfolge — für Aussagen über **alle** Zwischenstände, nicht nur den letzten.
    private(set) var seen: [[String]] = []
    /// Die letzte ungefilterte Meldung der Slideshow (nur für Fehlermeldungen).
    private(set) var raw: [String] = []
    private static let known = (1...8).map { "fav-\($0)" } + (1...3).map { "cat-\($0)" } + [
        "fav-nologo", "priv-1", "xs-1", "xs-2", "priv-xs", "ds-1", "priv-ds"
    ]
    /// Welche Arten der Test ausgeblendet hat — `tearDown` blendet sie wieder ein.
    private let hidden: [ContentSection]

    init(
        seed: UInt64, stars: [String], favoritesChosen: Bool, pin: Bool = false,
        series: StageSeriesStars = StageSeriesStars(), hidden: [ContentSection] = [], sourceKind: SourceKind? = nil,
        titleHooks: HomeTitleListProbe.Hooks? = nil
    ) async throws {
        self.hidden = hidden
        container = try ModelContainerFactory.makeInMemoryContainer()
        // Serien-Favoriten brauchen eine Xtream-Quelle (nur dort ist eine Serien-Kanalzeile eine Serie, nicht eine Episode).
        let hasSeries = !series.xtream.isEmpty || !series.directory.isEmpty
        let source = Source(kind: sourceKind ?? (hasSeries ? .xtream : .m3uURL), displayName: "Test", credentialRef: UUID())
        source.id = sourceID
        container.mainContext.insert(source)
        Self.seedCatalog(in: container, sourceID: sourceID, stars: stars)
        Self.seedSeries(in: container, sourceID: sourceID, series: series)
        try container.mainContext.save()
        for section in hidden { ContentSectionVisibility.setVisible(false, for: section) }
        // Die Wahl liegt in den Standard-Defaults (der Aufbau liest sie dort); `tearDown` räumt sie wieder.
        HeroGroupSelectionStore.chooseCategory("Kategorie", sourceID: sourceID)
        if favoritesChosen { HeroGroupSelectionStore.chooseFavorites(sourceID: sourceID) }
        previousStyle = UserDefaults.standard.object(forKey: ArtworkPresentation.key)
        UserDefaults.standard.set("automatic", forKey: ArtworkPresentation.key)
        let model = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: pin
        )
        self.model = model
        await model.load()
        if pin {
            _ = await model.setUpPINForVersionTests("1234")
            model.relock()
        }
        // Nach dem ersten Durchgang anhalten: kein Netz, keine Bilderkette (wie `HomeBed`).
        HomeRebuildProbe.onMidRebuild[sceneID] = {
            let (stream, _) = AsyncStream.makeStream(of: Void.self)
            for await _ in stream { break }
        }
        StageBedImageProtocol.register()
        artworkProvider = ArtworkLoaderProvider(container: container)
        let host = UIHostingController(rootView: StageHarness(
            sourceID: sourceID, sceneID: sceneID, seed: seed, model: model,
            artwork: artworkProvider!, trending: TrendingRailStore(container: container)
        ).modelContainer(container))
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 820, height: 1_180))
        window.rootViewController = host
        let known = Self.known
        HomeRebuildProbe.slideshowSink = { [weak self] ids, _, _ in
            self?.raw = ids
            let shorts = ids.compactMap { id in known.first { id.hasSuffix("|\($0)") || id.hasSuffix("\u{1F}\($0)") } }
            guard let self, shorts.count == ids.count, ids.allSatisfy({ $0.contains(self.sourceID.uuidString) }) else { return }
            self.latest = shorts
            self.seen.append(shorts)
            let store = self.artworkProvider?.sharedArtworkStore
            let dead = Self.known.filter { store?.isPosterUnavailable("https://anbieter.test/\($0).jpg") == true }
            self.trace.append("\(ContinuousClock.now - self.started) \(shorts) tot=\(dead)")
        }
        if let titleHooks { HomeTitleListProbe.hooks[sceneID] = titleHooks }
        window.makeKeyAndVisible()
    }

    /// Wartet (höchstens zehn Sekunden), bis die gemeldete Folge die Bedingung erfüllt; `nil` bei Zeitüberschreitung.
    func waitForStage(_ condition: ([String]) -> Bool) async -> [String]? {
        for _ in 0..<400 {
            if condition(latest) { return latest }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return nil
    }

    func addStar(_ streamID: String) throws -> FavoriteChannel {
        let favorite = FavoriteChannel(channelStreamID: streamID, sourceID: sourceID, kind: .vod)
        container.mainContext.insert(favorite)
        try container.mainContext.save()
        return favorite
    }

    func removeStar(_ favorite: FavoriteChannel) {
        container.mainContext.delete(favorite)
        try? container.mainContext.save()
    }

    /// Der Speicher der Anzeige-Bilder (für Tests, die ein Bild als unerreichbar melden).
    var artworkStore: RailArtworkStore? { artworkProvider?.sharedArtworkStore }

    func tearDown() {
        StageBedImageProtocol.unregister()
        HomeRebuildProbe.onMidRebuild[sceneID] = nil
        HomeRebuildProbe.startedIdentities[sceneID] = nil
        HomeRebuildProbe.slideshowSink = nil
        HomeTitleListProbe.hooks[sceneID] = nil
        StageSeriesPlayProbe.dependencies[sceneID] = nil
        StageSeriesPlayProbe.started[sceneID] = nil
        UserDefaults.standard.removeObject(forKey: HeroStageFavoritesStorageKey(sourceID: sourceID).rawValue)
        UserDefaults.standard.removeObject(forKey: HeroGroupSelectionStorageKey(sourceID: sourceID).rawValue)
        if let previousStyle { UserDefaults.standard.set(previousStyle, forKey: ArtworkPresentation.key) } else {
            UserDefaults.standard.removeObject(forKey: ArtworkPresentation.key)
        }
        for section in hidden { ContentSectionVisibility.setVisible(true, for: section) }
        abandonIfOpen()
    }

    /// Serien-Katalog: zwei Xtream-Serien und eine M3U-Serie in „Serien", je eine gesperrte in „Privat"; dazu die Sterne.
    private static func seedSeries(in container: ModelContainer, sourceID: UUID, series: StageSeriesStars) {
        guard !series.xtream.isEmpty || !series.directory.isEmpty else { return }
        // Erst speichern: Die Meta-Zeile aus `seedCatalog` muss auffindbar sein. Alle Arten teilen sich die Generation.
        try? container.mainContext.save()
        guard let meta = try? container.mainContext.fetch(FetchDescriptor<CachedSourceMeta>()).first,
              let generation = meta.activeChannelGeneration(for: .vod) else {
            Issue.record("Meta-Zeile der Quelle fehlt")
            return
        }
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        // Mit Versionsstempel gilt das Verzeichnis als gesund: Der Hintergrund-Heal der Startseite baut es sonst aus den
        // (hier nicht vorhandenen) Folgen neu und räumt die Zeilen mitten im Test weg.
        container.mainContext.insert(CachedSeriesDerivation(sourceID: sourceID, version: SeriesGrouping.derivationVersion))
        for (group, count, adult) in [("Serien", 5, 0), ("Privat", 1, 1)] {
            container.mainContext.insert(CachedChannelGroup(
                sourceID: sourceID, kind: .series, groupTitle: group, channelCount: count,
                generation: generation, adultChannelCount: adult
            ))
        }
        for (index, (id, group)) in [("xs-1", "Serien"), ("xs-2", "Serien"), ("priv-xs", "Privat")].enumerated() {
            container.mainContext.insert(CachedChannel(
                streamID: id, name: "Serie \(id)", logoURL: "https://anbieter.test/\(id).jpg",
                groupTitle: group, kind: .series, sourceID: sourceID, importOrder: 100 + index, generation: generation
            ))
        }
        for (index, (key, group)) in [("ds-1", "Serien"), ("priv-ds", "Privat")].enumerated() {
            container.mainContext.insert(CachedSeries(
                sourceID: sourceID, groupTitle: group, seriesKey: key, displayTitle: "Verzeichnis \(key)",
                logoURL: "https://anbieter.test/\(key).jpg", episodeCount: 3, importOrder: 200 + index, generation: generation
            ))
        }
        for id in series.xtream {
            container.mainContext.insert(FavoriteChannel(channelStreamID: id, sourceID: sourceID, kind: .series))
        }
        for key in series.directory {
            let group = key.hasPrefix("priv") ? "Privat" : "Serien"
            container.mainContext.insert(FavoriteChannel(
                channelStreamID: "", sourceID: sourceID, kind: .series, seriesKey: key, seriesGroupTitle: group
            ))
        }
    }

    /// Katalog: drei Kategorie-Filme, acht Favoriten-Kandidaten, einer ohne Bild, einer in einer Erwachsenen-Gruppe.
    private static func seedCatalog(in container: ModelContainer, sourceID: UUID, stars: [String]) {
        let generation = UUID()
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date())
        meta.setActiveChannelGeneration(generation, for: .vod)
        container.mainContext.insert(meta)
        for (group, count, adult) in [("Kategorie", 3, 0), ("Mein", 9, 0), ("Privat", 1, 1)] {
            container.mainContext.insert(CachedChannelGroup(
                sourceID: sourceID, kind: .vod, groupTitle: group, channelCount: count,
                generation: generation, adultChannelCount: adult
            ))
        }
        var films = (1...3).map { ("cat-\($0)", "Kategorie", true) }
        films += (1...8).map { ("fav-\($0)", "Mein", true) } + [("fav-nologo", "Mein", false), ("priv-1", "Privat", true)]
        for (index, (id, group, hasLogo)) in films.enumerated() {
            container.mainContext.insert(CachedChannel(
                streamID: id, name: "Film \(id)", logoURL: hasLogo ? "https://anbieter.test/\(id).jpg" : nil,
                groupTitle: group, kind: .vod, sourceID: sourceID, importOrder: index, generation: generation
            ))
        }
        for id in stars {
            container.mainContext.insert(FavoriteChannel(channelStreamID: id, sourceID: sourceID, kind: .vod))
        }
    }
}

/// Die echte Startseite mit der Umgebung der App (Muster `RealHomeHarness`).
struct StageHarness: View {
    let sourceID: UUID
    let sceneID: UUID
    let seed: UInt64
    let model: ParentalControlModel
    let artwork: ArtworkLoaderProvider
    let trending: TrendingRailStore
    @State private var router = AppRouter()
    @State private var importer = ImportFlowController()

    var body: some View {
        HomeContent(activeSourceID: sourceID, sceneID: sceneID)
            .environment(\.artworkContext, ArtworkPresentation.Context(
                offersAutomatic: true, defaultsToAutomatic: true, windowShape: .tall
            ))
            .environment(router)
            .environment(importer)
            .environment(HeroSessionSeedStore(seed: seed))
            .environment(SourceSwitchCoordinator.shared)
            .environment(model)
            .environment(artwork)
            .environment(trending)
    }
}
#endif

import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-979 PR 2: Serien auf der Favoriten-Bühne — am echten Aufbau der Startseite (Prüfstand `StageBed` aus
/// `FavoriteStageHostedTests`) und das Ziel von Antippen und „Abspielen" (`HeroSlideRoute`).
@MainActor
@Suite(.serialized) struct FavoriteStageSeriesHostedTests {
    // MARK: - 5 Serien auf der Bühne (PR 2)

    @Test func seriesFavoritesFromBothFormsMixWithMoviesOnTheStage() async throws {
        let bed = try await StageBed(
            seed: 5, stars: ["fav-1", "fav-2"], favoritesChosen: true,
            series: StageSeriesStars(xtream: ["xs-1", "xs-2"], directory: ["ds-1"])
        )
        defer { bed.tearDown() }
        let stage = try #require(await bed.waitForStage { $0.count == 5 }, "roh: \(bed.raw)")
        #expect(Set(stage) == ["fav-1", "fav-2", "xs-1", "xs-2", "ds-1"], "Filme und beide Serienformen gemischt: \(stage)")
        await bed.close()
    }

    @Test func hiddenMoviesLeaveOnlySeries() async throws {
        let withoutMovies = try await StageBed(
            seed: 5, stars: ["fav-1"], favoritesChosen: true,
            series: StageSeriesStars(xtream: ["xs-1"], directory: ["ds-1"]), hidden: [.films]
        )
        defer { withoutMovies.tearDown() }
        let seriesOnly = try #require(await withoutMovies.waitForStage { !$0.isEmpty })
        #expect(Set(seriesOnly) == ["xs-1", "ds-1"], "Filme aus: nur Serien-Favoriten: \(seriesOnly)")
        await withoutMovies.close()
    }

    @Test func hiddenSeriesLeaveOnlyMovies() async throws {
        let withoutSeries = try await StageBed(
            seed: 5, stars: ["fav-1"], favoritesChosen: true,
            series: StageSeriesStars(xtream: ["xs-1"], directory: ["ds-1"]), hidden: [.series]
        )
        defer { withoutSeries.tearDown() }
        let moviesOnly = try #require(await withoutSeries.waitForStage { !$0.isEmpty })
        #expect(moviesOnly == ["fav-1"], "Serien aus: nur Film-Favoriten: \(moviesOnly)")
        await withoutSeries.close()
    }

    @Test func hiddenMoviesWithoutAnySeriesFavoriteShowNoStageInTheCategoryFallback() async throws {
        // E11: Der Kategorie-Modus bleibt „Filme aus = keine Bühne" — auch als Rückfall der Favoriten-Wahl.
        let bed = try await StageBed(seed: 5, stars: ["fav-1"], favoritesChosen: true, hidden: [.films])
        defer { bed.tearDown() }
        try? await Task.sleep(for: .milliseconds(600))
        #expect(bed.latest.isEmpty, "Ohne sichtbare Favoriten-Art keine Bühne: \(bed.latest)")
        await bed.close()
    }

    @Test func lockedSeriesFavoritesNeverAppearUnderAnEnforcingLock() async throws {
        let series = StageSeriesStars(xtream: ["xs-1", "priv-xs"], directory: ["ds-1", "priv-ds"])
        let locked = try await StageBed(seed: 5, stars: [], favoritesChosen: true, pin: true, series: series)
        defer { locked.tearDown() }
        let stage = try #require(await locked.waitForStage { !$0.isEmpty })
        #expect(Set(stage) == ["xs-1", "ds-1"], "gesperrte Serien-Favoriten auf der Bühne: \(stage)")
        await locked.close()

        let open = try await StageBed(seed: 5, stars: [], favoritesChosen: true, series: series)
        defer { open.tearDown() }
        let all = try #require(await open.waitForStage { $0.count == 4 })
        #expect(Set(all) == ["xs-1", "ds-1", "priv-xs", "priv-ds"])
        await open.close()
    }

    @Test func aSeriesStarredTwiceAppearsOnce() async throws {
        let bed = try await StageBed(
            seed: 5, stars: [], favoritesChosen: true,
            series: StageSeriesStars(xtream: ["xs-1", "xs-1"], directory: ["ds-1", "ds-1"])
        )
        defer { bed.tearDown() }
        // Zwei Sterne je Serie ergeben genau zwei Folien (nicht vier); gewartet wird auf diesen Stand, nicht auf den ersten.
        let stage = await bed.waitForStage { Set($0) == ["xs-1", "ds-1"] && $0.count == 2 }
        #expect(stage != nil, "doppelte Sterne: \(bed.latest)")
        // Auch kein Zwischenstand (Durchgang 1, Nachladen) zeigt denselben Titel zweimal.
        let duplicated = bed.seen.filter { Set($0).count != $0.count }
        #expect(duplicated.isEmpty, "Zwischenstand mit doppeltem Titel: \(duplicated)")
        await bed.close()
    }

    // MARK: - 6 Antippen und „Abspielen" bei Serien

    /// Bei einer M3U-Quelle ist eine `.series`-Kanalzeile eine Episode — sie wird keine Xtream-Serienfolie.
    @Test func anM3UEpisodeRowNeverBecomesAnXtreamSeriesSlide() async throws {
        let bed = try await StageBed(
            seed: 5, stars: [], favoritesChosen: true, series: StageSeriesStars(xtream: ["xs-1"]), sourceKind: .m3uURL
        )
        defer { bed.tearDown() }
        let stage = try #require(await bed.waitForStage { !$0.isEmpty })
        #expect(stage.allSatisfy { $0.hasPrefix("cat-") }, "Episodenzeile auf der Bühne: \(stage)")
        await bed.close()
    }

    @Test func candidateFormationBindsTheSeriesCaseToAnXtreamSource() {
        let source = UUID()
        let row = HomeContent.HomeFavoriteEntry.channel(CachedChannel(streamID: "x", name: "S", kind: .series, sourceID: source))
        #expect(HomeContent.HeroContent(row, sourceKind: .xtream) != nil)
        #expect(HomeContent.HeroContent(row, sourceKind: .m3uURL) == nil, "M3U: Episodenzeile")
        #expect(HomeContent.HeroContent(row, sourceKind: nil) == nil, "Quelle nicht auflösbar")
        let film = HomeContent.HomeFavoriteEntry.channel(CachedChannel(streamID: "f", name: "F", kind: .vod, sourceID: source))
        #expect(HomeContent.HeroContent(film, sourceKind: .m3uURL) != nil, "Filme bleiben unberührt")
    }

    // MARK: - 6 Navigation: Antippen und „Abspielen" bei Serien

    /// Die Zustände, die die Startseite für die Navigation hält — hier als Kästen, an die `HeroNavigation` bindet.
    @MainActor private final class Targets {
        var series: ChannelDetailTarget?
        var movie: ChannelDetailTarget?
        var m3u: M3USeriesDetailTarget?
        var player: CachedChannel?
    }

    @MainActor private func run(_ route: HeroSlideRoute, source: Source?, _ targets: Targets) {
        HeroNavigation.open(route, source: source, targets: HeroNavigation.Targets(
            series: Binding(get: { targets.series }, set: { targets.series = $0 }),
            movie: Binding(get: { targets.movie }, set: { targets.movie = $0 }),
            m3uSeries: Binding(get: { targets.m3u }, set: { targets.m3u = $0 }),
            player: Binding(get: { targets.player }, set: { targets.player = $0 })
        ))
    }

    private func routes(for content: HomeContent.HeroContent) -> [HeroSlideRoute] { [content.playRoute, content.detailsRoute] }

    @Test func aSeriesRouteNeverStartsThePlayerAndOpensTheDetailOnlyWithAResolvableSource() throws {
        let sourceID = UUID()
        let xtream = Source(kind: .xtream, displayName: "X", credentialRef: UUID())
        xtream.id = sourceID
        let m3u = Source(kind: .m3uURL, displayName: "M", credentialRef: UUID())
        m3u.id = sourceID
        let container = CachedChannel(streamID: "x", name: "Serie", kind: .series, sourceID: sourceID)
        let directory = CachedSeriesSnapshot(
            sourceID: sourceID, groupTitle: "G", seriesKey: "k", displayTitle: "Serie M", logoURL: nil, episodeCount: 3
        )
        // Xtream-Serie: „Abspielen" und Details setzen das Seriendetail, nie den Player.
        for route in routes(for: .xtreamSeries(container)) {
            let targets = Targets()
            run(route, source: xtream, targets)
            #expect(targets.series?.channel.streamID == "x" && targets.player == nil && targets.movie == nil)
        }
        // Fehlende Quelle und M3U-Quelle: Abbruch, `selectedChannel` bleibt leer, kein Ziel.
        for source in [nil, m3u] as [Source?] {
            for route in routes(for: .xtreamSeries(container)) {
                let targets = Targets()
                run(route, source: source, targets)
                #expect(targets.player == nil && targets.series == nil && targets.movie == nil && targets.m3u == nil)
            }
        }
        // M3U-Serie: Seriendetail mit Quelle, ohne Quelle Abbruch.
        for route in routes(for: .m3uSeries(directory)) {
            let withSource = Targets()
            run(route, source: m3u, withSource)
            #expect(withSource.m3u?.series.seriesKey == "k" && withSource.player == nil)
            let without = Targets()
            run(route, source: nil, without)
            #expect(without.m3u == nil && without.player == nil && without.series == nil)
        }
    }

    @Test func theMovieRoutesStayTheSame() {
        let sourceID = UUID()
        let film = CachedChannel(streamID: "f", name: "Film", kind: .vod, sourceID: sourceID)
        let source = Source(kind: .xtream, displayName: "X", credentialRef: UUID())
        source.id = sourceID
        let play = Targets()
        run(HomeContent.HeroContent.movie(film).playRoute, source: source, play)
        #expect(play.player?.streamID == "f", "Der Film spielt weiter direkt")
        let details = Targets()
        run(HomeContent.HeroContent.movie(film).detailsRoute, source: source, details)
        #expect(details.movie?.channel.streamID == "f" && details.player == nil)
    }
}
#endif

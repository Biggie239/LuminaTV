import SwiftData
import SwiftUI
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
// MARK: - Übernahme an der echten Startseite

@MainActor
@Suite(.serialized) struct StageSeriesPlayHomeHostedTests {
    typealias Fixtures = StageSeriesPlayFixtures

    /// Die Hände der Startseite, sobald ein Aufbau veröffentlicht hat.
    @MainActor final class Hands {
        var rebuild: HomeTitleListProbe.Rebuild?
        var holds: [Bool] = []
        /// Direkt gestartete Folgen (Kennung, Startart) — der Player selbst wird im Test nicht gezeigt.
        var started: [String] = []
    }

    func bed(
        _ stars: StageSeriesStars, favorites: [String] = [], hands: Hands, dependencies: StageSeriesPlayCoordinator.Dependencies,
        pin: Bool = false
    ) async throws -> StageBed {
        let bed = try await StageBed(
            seed: 5, stars: favorites, favoritesChosen: true, pin: pin, series: stars,
            titleHooks: HomeTitleListProbe.Hooks(rebuilt: { rebuild in if rebuild.published { hands.rebuild = rebuild } })
        )
        StageSeriesPlayProbe.dependencies[bed.sceneID] = dependencies
        StageSeriesPlayProbe.started[bed.sceneID] = { id, policy in hands.started.append("\(id)/\(policy == .fromStart ? "fromStart" : "automatic")") }
        return bed
    }

    func tap(_ short: String, hands: Hands) -> Bool {
        guard let rebuild = hands.rebuild else { return false }
        return rebuild.stage.play(short) { _, on in hands.holds.append(on) }
    }

    /// Tippt, sobald die Folie auf der Bühne steht (nach einem Dialog kann die Bühne kurz neu aufbauen).
    func tapWhenReady(_ short: String, hands: Hands) async -> Bool {
        for _ in 0..<150 {
            if tap(short, hands: hands) { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    func waitForTargets(
        _ hands: Hands, _ condition: (HomeTitleListProbe.Targets) -> Bool
    ) async -> HomeTitleListProbe.Targets? {
        for _ in 0..<300 {
            if let targets = hands.rebuild?.targets(), condition(targets) { return targets }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }

    func ready(_ bed: StageBed, _ hands: Hands, _ count: Int = 1) async -> Bool {
        guard await bed.waitForStage({ $0.count >= count }) != nil else { return false }
        for _ in 0..<200 where hands.rebuild == nil { try? await Task.sleep(for: .milliseconds(20)) }
        return hands.rebuild != nil
    }

    /// Belegt den Mechanismus hinter der früher „verschwindenden“ Folie: Meldet die Ansicht das Bild einer Favoriten-Folie als
    /// unerreichbar (B-889), verwirft **der nächste Aufbau** der Bühne sie (E5: kein Bild, keine Folie) — gewolltes Verhalten.
    /// Der Prüfstand antwortet für seine Bildadressen (`StageBedImageProtocol`), damit das nur geschieht, wenn der Test es auslöst.
    @Test func anUnreachableFavoriteImageDropsTheSlideAtTheNextBuild() async throws {
        let hands = Hands()
        let bed = try await bed(
            StageSeriesStars(xtream: ["xs-1"]), favorites: ["fav-1"], hands: hands, dependencies: Fixtures.dependencies()
        )
        defer { bed.tearDown() }
        #expect(await ready(bed, hands, 2))
        try await Task.sleep(for: .milliseconds(600))
        #expect(Set(bed.latest) == ["xs-1", "fav-1"], "ohne Eingriff bleibt die Bühne stehen: \(bed.trace)")
        bed.artworkStore?.markPosterUnavailable("https://anbieter.test/xs-1.jpg", kind: .definitive)
        _ = try bed.addStar("fav-2") // löst den nächsten Aufbau aus
        let dropped = await bed.waitForStage { Set($0) == ["fav-1", "fav-2"] }
        #expect(dropped != nil, "Bühne: \(bed.trace)")
        await bed.close()
    }

    @Test func tappingPlayOnAnXtreamSeriesSlideStartsSeasonOneEpisodeOne() async throws {
        let hands = Hands()
        let bed = try await bed(StageSeriesStars(xtream: ["xs-1"]), hands: hands, dependencies: Fixtures.dependencies())
        defer { bed.tearDown() }
        #expect(await ready(bed, hands))
        #expect(tap("xs-1", hands: hands))
        _ = await waitForTargets(hands) { _ in !hands.started.isEmpty }
        #expect(hands.started == ["101/fromStart"], "gestartet: \(hands.started)")
        let targets = hands.rebuild?.targets()
        #expect(targets?.series == nil && targets?.channel == nil && targets?.episode == nil, "Ziele: \(String(describing: targets))")
        #expect(hands.holds == [true, false], "Rotation gehalten und wieder frei: \(hands.holds)")
        await bed.close()
    }

    @Test func anOpenEpisodeIsOfferedAsResumeAtTheTap() async throws {
        let hands = Hands()
        let dependencies = Fixtures.dependencies(progress: ["102": Fixtures.snapshot("102", position: 400)])
        let bed = try await bed(StageSeriesStars(xtream: ["xs-1"]), hands: hands, dependencies: dependencies)
        defer { bed.tearDown() }
        #expect(await ready(bed, hands))
        #expect(tap("xs-1", hands: hands))
        let targets = await waitForTargets(hands) { $0.episode != nil }
        #expect(targets?.episode == "102", "Fortsetzen der offenen Folge (Startwahl): \(String(describing: targets))")
        await bed.close()
    }

    @Test func aDirectorySeriesStartsItsFirstCatalogEpisode() async throws {
        let hands = Hands()
        let rows = [Fixtures.row("m2", season: 1, episode: 2), Fixtures.row("m1", season: 1, episode: 1)]
        let bed = try await bed(StageSeriesStars(directory: ["ds-1"]), hands: hands, dependencies: Fixtures.dependencies(rows: rows))
        defer { bed.tearDown() }
        #expect(await ready(bed, hands))
        #expect(tap("ds-1", hands: hands))
        _ = await waitForTargets(hands) { _ in !hands.started.isEmpty }
        #expect(hands.started == ["m1/fromStart"], "gestartet: \(hands.started)")
        #expect(hands.rebuild?.targets().directory == nil)
        await bed.close()
    }

    @Test func withoutAListOrOfflineTheSeriesDetailOpens() async throws {
        let hands = Hands()
        let bed = try await bed(StageSeriesStars(xtream: ["xs-1"]), hands: hands, dependencies: Fixtures.dependencies(list: nil))
        defer { bed.tearDown() }
        #expect(await ready(bed, hands))
        #expect(tap("xs-1", hands: hands))
        let targets = await waitForTargets(hands) { $0.episode != nil || $0.series != nil }
        #expect(targets?.series == "xs-1" && targets?.episode == nil, "Rückfall ins Seriendetail: \(String(describing: targets))")
        await bed.close()
    }

    @Test func aTapOvertakenByAChangedStageAdoptsNothing() async throws {
        let hands = Hands()
        let box = StageSeriesPlayProbeBox()
        box.close()
        let bed = try await bed(StageSeriesStars(xtream: ["xs-1"]), hands: hands, dependencies: Fixtures.dependencies(box: box))
        defer { bed.tearDown() }
        #expect(await ready(bed, hands))
        #expect(tap("xs-1", hands: hands))
        // Während der Auflösung verschwindet der Favorit: Die Folie ist nicht mehr auf der Bühne.
        let stars = try bed.container.mainContext.fetch(FetchDescriptor<FavoriteChannel>())
        for star in stars { bed.removeStar(star) }
        _ = await bed.waitForStage { !$0.contains("xs-1") }
        box.open()
        try await Task.sleep(for: .milliseconds(500))
        let targets = hands.rebuild?.targets()
        #expect(targets == HomeTitleListProbe.Targets() && hands.started.isEmpty,
                "Überholter Tipp: nichts übernommen, auch kein Detail: \(String(describing: targets)) \(hands.started)")
        #expect(hands.holds == [true, false])
        await bed.close()
    }

    @Test func aSecondTapDuringResolutionStartsNothingTwice() async throws {
        let hands = Hands()
        let box = StageSeriesPlayProbeBox()
        box.close()
        let bed = try await bed(StageSeriesStars(xtream: ["xs-1"]), hands: hands, dependencies: Fixtures.dependencies(box: box))
        defer { bed.tearDown() }
        #expect(await ready(bed, hands))
        #expect(tap("xs-1", hands: hands))
        #expect(tap("xs-1", hands: hands))
        box.open()
        _ = await waitForTargets(hands) { _ in !hands.started.isEmpty }
        try await Task.sleep(for: .milliseconds(200))
        #expect(hands.holds == [true, false], "genau eine Sperre je Auftrag: \(hands.holds)")
        #expect(hands.started == ["101/fromStart"], "genau ein Start: \(hands.started)")
        await bed.close()
    }

    func openChoice(_ hands: Hands, _ bed: StageBed, slide: String = "xs-1") async -> Bool {
        guard await ready(bed, hands), tap(slide, hands: hands) else { return false }
        return await waitForTargets(hands) { $0.episode != nil } != nil
    }

    var openEpisode: StageSeriesPlayCoordinator.Dependencies {
        Fixtures.dependencies(progress: ["102": Fixtures.snapshot("102", position: 400)])
    }

    @Test func cancellingTheStartChoiceClearsItAndAnotherTapStartsAgain() async throws {
        let hands = Hands()
        let bed = try await bed(StageSeriesStars(xtream: ["xs-1"]), hands: hands, dependencies: openEpisode)
        defer { bed.tearDown() }
        #expect(await openChoice(hands, bed))
        hands.rebuild?.stage.closeChoice()
        let cleared = await waitForTargets(hands) { $0.episode == nil }
        #expect(cleared != nil && hands.rebuild?.stage.lastEnd() == .dialogClosed, "Dialog abgebrochen: Ziel verworfen, Auftrag beendet")
        #expect(hands.holds == [true, false], "Rotation frei: \(hands.holds)")
        // Gleiche und andere Serie: der Tipp wird nicht mehr durch ein altes Ziel verworfen.
        #expect(await tapWhenReady("xs-1", hands: hands), "Bühne: \(bed.trace) Auslöser: \(HomeRebuildProbe.startedIdentities[bed.sceneID] ?? [])")
        #expect(await waitForTargets(hands) { $0.episode != nil } != nil, "erneuter Tipp, gleiche Serie")
        try await Task.sleep(for: .milliseconds(150)) // der Dialog ist sichtbar, bevor er geschlossen wird
        hands.rebuild?.stage.closeChoice()
        _ = await waitForTargets(hands) { $0.episode == nil }
        // Auch ein dritter Tipp (nach zweitem Abbruch) startet wieder; „andere Serie“ deckt der Koordinator-Test ab.
        #expect(await tapWhenReady("xs-1", hands: hands), "Bühne: \(bed.trace) Auslöser: \(HomeRebuildProbe.startedIdentities[bed.sceneID] ?? [])")
        #expect(await waitForTargets(hands) { $0.episode != nil } != nil, "dritter Tipp")
        await bed.close()
    }

    @Test func answeringTheStartChoiceStartsTheEpisodeAndFreesTheRotation() async throws {
        let hands = Hands()
        let bed = try await bed(StageSeriesStars(xtream: ["xs-1"]), hands: hands, dependencies: openEpisode)
        defer { bed.tearDown() }
        #expect(await openChoice(hands, bed))
        hands.rebuild?.stage.answerChoice(.fromStart)
        #expect(hands.started == ["102/fromStart"], "gestartet: \(hands.started)")
        #expect(hands.rebuild?.targets().episode == nil && hands.holds == [true, false])
        await bed.close()
    }

    @Test func aContextChangeBeforeTheStartChoiceIsAnsweredStartsNothing() async throws {
        let hands = Hands()
        let bed = try await bed(StageSeriesStars(xtream: ["xs-1"]), hands: hands, dependencies: openEpisode)
        defer { bed.tearDown() }
        #expect(await openChoice(hands, bed))
        // Die Folie verschwindet von der Bühne (Favorit entfernt) — dasselbe Urteil träfe Quelle oder Sperr-Epoche.
        for star in try bed.container.mainContext.fetch(FetchDescriptor<FavoriteChannel>()) { bed.removeStar(star) }
        _ = await bed.waitForStage { !$0.contains("xs-1") }
        hands.rebuild?.stage.answerChoice(.automatic)
        #expect(hands.started.isEmpty, "zweite Schreibstelle prüft den Kontext erneut: \(hands.started)")
        #expect(hands.rebuild?.targets() == HomeTitleListProbe.Targets() && hands.holds == [true, false])
        await bed.close()
    }

    @Test func aBlockedLoaderCancelledByAnotherSlideOrLeavingHomeShowsNothingAndFreesTheRotation() async throws {
        for leave in [false, true] {
            let hands = Hands()
            let box = StageSeriesPlayProbeBox()
            box.close()
            let bed = try await bed(StageSeriesStars(xtream: ["xs-1", "xs-2"]), hands: hands, dependencies: Fixtures.dependencies(box: box))
            defer { bed.tearDown() }
            #expect(await ready(bed, hands, 2))
            #expect(tap("xs-1", hands: hands))
            if leave { hands.rebuild?.stage.leaveHome() } else { hands.rebuild?.stage.showSlide("xs-2") }
            #expect(hands.holds == [true, false], "Rotation sofort frei (leave: \(leave)): \(hands.holds)")
            box.open()
            try await Task.sleep(for: .milliseconds(300))
            #expect(hands.started.isEmpty && hands.rebuild?.targets() == HomeTitleListProbe.Targets(),
                    "weder Player noch Detail (leave: \(leave)): \(String(describing: hands.rebuild?.targets()))")
            await bed.close()
        }
    }

    @Test func theMovieRouteStaysDirectPlay() async throws {
        let hands = Hands()
        let bed = try await bed(StageSeriesStars(), favorites: ["fav-1"], hands: hands, dependencies: Fixtures.dependencies())
        defer { bed.tearDown() }
        #expect(await ready(bed, hands))
        #expect(tap("fav-1", hands: hands))
        let targets = await waitForTargets(hands) { $0.channel != nil }
        #expect(targets?.channel == "fav-1" && targets?.episode == nil, "Film spielt weiter direkt: \(String(describing: targets))")
        #expect(hands.holds.isEmpty, "Der Film hält die Rotation nicht über die Serien-Auflösung")
        await bed.close()
    }
}
#endif

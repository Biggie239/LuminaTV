import Foundation
import IPTVModels
import Testing
@testable import IPTVSync

/// B-877: Welche Inhaltsbereiche (Start, Filme, Serien, LiveTV) sichtbar sind.
@Suite struct ContentSectionVisibilityTests {
    private enum TestError: Error { case userDefaultsUnavailable }

    private func makeDefaults() throws -> UserDefaults {
        let suiteName = "ContentSectionVisibilityTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw TestError.userDefaultsUnavailable
        }
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    @Test func everythingIsVisibleWithoutStoredState() throws {
        let defaults = try makeDefaults()

        #expect(ContentSectionVisibility.visible(defaults: defaults) == ContentSection.allCases)
        #expect(ContentSectionVisibility.hidden(defaults: defaults).isEmpty)
        #expect(ContentSectionVisibility.visibleKinds(defaults: defaults) == [.vod, .series, .live])
    }

    @Test func hidingAndShowingRoundTripsAndBumpsTheRevision() throws {
        let defaults = try makeDefaults()

        #expect(ContentSectionVisibility.setVisible(false, for: .films, defaults: defaults))
        #expect(!ContentSectionVisibility.isVisible(.films, defaults: defaults))
        #expect(ContentSectionVisibility.visible(defaults: defaults) == [.home, .series, .liveTV])
        #expect(defaults.integer(forKey: ContentSectionVisibility.revisionKey) == 1)

        #expect(ContentSectionVisibility.setVisible(true, for: .films, defaults: defaults))
        #expect(ContentSectionVisibility.hidden(defaults: defaults).isEmpty)
        #expect(defaults.integer(forKey: ContentSectionVisibility.revisionKey) == 2)
    }

    @Test func unchangedStateWritesNothing() throws {
        let defaults = try makeDefaults()

        #expect(!ContentSectionVisibility.setVisible(true, for: .home, defaults: defaults))
        #expect(defaults.object(forKey: ContentSectionVisibility.revisionKey) == nil)
    }

    @Test func unknownStoredValuesAreIgnored() throws {
        let defaults = try makeDefaults()
        defaults.set(["zukunft", "series"], forKey: ContentSectionVisibility.storageKey)

        #expect(ContentSectionVisibility.hidden(defaults: defaults) == [.series])
    }

    @Test func storedStateWithEverythingHiddenHealsToFactoryDefaults() throws {
        let defaults = try makeDefaults()
        defaults.set(ContentSection.allCases.map(\.rawValue), forKey: ContentSectionVisibility.storageKey)

        #expect(ContentSectionVisibility.hidden(defaults: defaults).isEmpty)
        #expect(ContentSectionVisibility.visible(defaults: defaults) == ContentSection.allCases)
    }

    @Test func theLastVisibleSectionCannotBeHidden() throws {
        let defaults = try makeDefaults()
        #expect(ContentSectionVisibility.setVisible(false, for: .home, defaults: defaults))
        #expect(ContentSectionVisibility.setVisible(false, for: .films, defaults: defaults))
        #expect(ContentSectionVisibility.setVisible(false, for: .series, defaults: defaults))

        #expect(!ContentSectionVisibility.canHide(.liveTV, defaults: defaults))
        #expect(!ContentSectionVisibility.setVisible(false, for: .liveTV, defaults: defaults))
        #expect(ContentSectionVisibility.visible(defaults: defaults) == [.liveTV])
        // Ein anderer Bereich bleibt ausblendbar, sobald er wieder da ist.
        #expect(ContentSectionVisibility.setVisible(true, for: .films, defaults: defaults))
        #expect(ContentSectionVisibility.canHide(.liveTV, defaults: defaults))
    }

    /// Nutzerentscheid 2026-11-14: Start allein genügt nicht — die letzte sichtbare Art bleibt,
    /// auch wenn Start noch sichtbar ist; Start selbst lässt sich immer ausblenden.
    @Test func startAloneIsNotEnough() throws {
        let defaults = try makeDefaults()
        #expect(ContentSectionVisibility.setVisible(false, for: .films, defaults: defaults))
        #expect(ContentSectionVisibility.setVisible(false, for: .series, defaults: defaults))

        #expect(!ContentSectionVisibility.canHide(.liveTV, defaults: defaults))
        #expect(!ContentSectionVisibility.setVisible(false, for: .liveTV, defaults: defaults))
        #expect(ContentSectionVisibility.canHide(.home, defaults: defaults))
        #expect(ContentSectionVisibility.visible(defaults: defaults) == [.home, .liveTV])
        #expect(ContentSectionVisibility.visibleKinds(defaults: defaults) == [.live])
    }

    @Test func storedStateWithoutAnyKindHealsToFactoryDefaults() throws {
        let defaults = try makeDefaults()
        defaults.set(["films", "series", "liveTV"], forKey: ContentSectionVisibility.storageKey)

        #expect(ContentSectionVisibility.hidden(defaults: defaults).isEmpty)
        #expect(ContentSectionVisibility.visible(defaults: defaults) == ContentSection.allCases)
    }

    @Test func theResetGateRefusesWrites() throws {
        let defaults = try makeDefaults()
        let gate = ActivityQuiesce()
        gate.engage()

        ActivityQuiesce.$current.withValue(gate) {
            #expect(!ContentSectionVisibility.setVisible(false, for: .films, defaults: defaults))
        }
        #expect(ContentSectionVisibility.hidden(defaults: defaults).isEmpty)
    }

    /// Alle 15 nichtleeren Kombinationen: Der Landebereich ist der erste sichtbare in Tab-Reihenfolge,
    /// und `resolve` lässt Sichtbares stehen, klemmt Ausgeblendetes auf den Landebereich.
    @Test func landingAndResolveCoverAllFifteenCombinations() {
        let alle = ContentSection.allCases
        for maske in 1..<(1 << alle.count) {
            let sichtbar = alle.enumerated().filter { maske & (1 << $0.offset) != 0 }.map(\.element)
            let erwartet = sichtbar[0]
            #expect(ContentSectionVisibility.landingSection(visible: sichtbar) == erwartet)
            for angefragt in alle {
                let ergebnis = ContentSectionVisibility.resolve(requested: angefragt, visible: sichtbar)
                #expect(ergebnis == (sichtbar.contains(angefragt) ? angefragt : erwartet))
            }
        }
    }

    @Test func kindMappingRoundTrips() {
        for kind in ChannelKind.allCases {
            #expect(ContentSection.section(for: kind).channelKind == kind)
        }
        #expect(ContentSection.home.channelKind == nil)
    }

    @Test func effectiveHomeSectionsFollowTheHiddenKinds() {
        let ohneFilme = ContentSectionVisibility.effectiveHomeSections(
            homeHidden: [.favorites], visible: [.home, .series, .liveTV]
        )
        #expect(ohneFilme == [.favorites, .heroStage, .trendingMovies, .discoverMovies])

        let ohneSerien = ContentSectionVisibility.effectiveHomeSections(
            homeHidden: [], visible: [.home, .films, .liveTV]
        )
        #expect(ohneSerien == [.trendingSeries, .discoverSeries])

        let alles = ContentSectionVisibility.effectiveHomeSections(
            homeHidden: [.continueWatching], visible: ContentSection.allCases
        )
        #expect(alles == [.continueWatching])
    }

    /// B-979 PR 2 (E11): Im Favoriten-Modus genügt eine sichtbare Art aus Filme/Serien; die bestehende Funktion bleibt.
    @Test func favoritesStageShowsWithMoviesOrSeriesVisible() {
        #expect(ContentSectionVisibility.showsFavoritesStage(homeHidden: [], visible: [.home, .films, .series, .liveTV]))
        // Filme aus: nur Serien-Favoriten — die Bühne bleibt (anders als im Kategorie-Modus).
        #expect(ContentSectionVisibility.showsFavoritesStage(homeHidden: [], visible: [.home, .series, .liveTV]))
        #expect(ContentSectionVisibility.effectiveHomeSections(homeHidden: [], visible: [.home, .series, .liveTV])
            .contains(.heroStage))
        // Serien aus: nur Film-Favoriten.
        #expect(ContentSectionVisibility.showsFavoritesStage(homeHidden: [], visible: [.home, .films, .liveTV]))
        // Beide aus: keine Bühne.
        #expect(!ContentSectionVisibility.showsFavoritesStage(homeHidden: [], visible: [.home, .liveTV]))
        // Vom Nutzer ausgeblendet: nie.
        #expect(!ContentSectionVisibility.showsFavoritesStage(homeHidden: [.heroStage], visible: ContentSection.allCases))
    }

    /// B-979 PR 2: Das Blatt „Startseite anpassen" blendet die Bühne im Favoriten-Modus nur ab, wenn Filme **und**
    /// Serien aus sind; im Kategorie-Modus bleibt „Filme aus = Bühne abgeblendet". Andere Bereiche unverändert.
    @Test func theStageRowFollowsTheFavoritesChoiceInTheCustomizeSheet() {
        let ohneFilme: [ContentSection] = [.home, .series, .liveTV]
        #expect(!ContentSectionVisibility.isHiddenByContentSection(.heroStage, visible: ohneFilme, favoritesStageChosen: true))
        #expect(ContentSectionVisibility.isHiddenByContentSection(.heroStage, visible: ohneFilme, favoritesStageChosen: false))
        #expect(ContentSectionVisibility.isHiddenByContentSection(
            .heroStage, visible: [.home, .liveTV], favoritesStageChosen: true
        ))
        #expect(!ContentSectionVisibility.isHiddenByContentSection(
            .heroStage, visible: ContentSection.allCases, favoritesStageChosen: false
        ))
        // Andere Bereiche folgen unverändert der Art.
        #expect(ContentSectionVisibility.isHiddenByContentSection(
            .discoverMovies, visible: ohneFilme, favoritesStageChosen: true
        ))
    }

    @Test func filterByKindKeepsOnlyVisibleKinds() {
        let eintraege: [(String, ChannelKind)] = [("a", .vod), ("b", .series), ("c", .live), ("d", .vod)]

        let ohneFilme = ContentSectionVisibility.filterByKind(
            eintraege, visible: [.home, .series, .liveTV], kind: \.1
        )
        #expect(ohneFilme.map(\.0) == ["b", "c"])

        let nurStart = ContentSectionVisibility.filterByKind(eintraege, visible: [.home], kind: \.1)
        #expect(nurStart.isEmpty)
    }

    @Test func searchTextsExistForEveryKindCombination() {
        var prompts = Set<String>()
        var subtitles = Set<String>()
        let arten = ChannelKind.allCases
        for maske in 0..<(1 << arten.count) {
            let kinds = arten.enumerated().filter { maske & (1 << $0.offset) != 0 }.map(\.element)
            prompts.insert(ContentSectionVisibility.searchPrompt(kinds: kinds))
            subtitles.insert(ContentSectionVisibility.searchSubtitle(kinds: kinds))
        }
        #expect(prompts.count == 8)
        #expect(subtitles.count == 8)
        #expect(ContentSectionVisibility.searchPrompt(kinds: [.vod, .series, .live]) == "Filme, Serien, Sender …")
        #expect(ContentSectionVisibility.searchSubtitle(kinds: [.vod, .series, .live])
            == "Filme, Serien und Sender finden")
    }

    @Test func theKeysAreDevicePreferencesAndSurviveTheSourceReset() {
        for key in [ContentSectionVisibility.storageKey, ContentSectionVisibility.revisionKey] {
            #expect(SourceScopedDefaultsReset.preservedKeys.contains(key))
            #expect(!SourceScopedDefaultsReset.matches(key))
        }
    }
}

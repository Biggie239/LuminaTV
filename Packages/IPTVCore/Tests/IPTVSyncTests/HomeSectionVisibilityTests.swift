import Foundation
import IPTVModels
import Testing
@testable import IPTVSync

/// B-786 Teil 2: Welche festen Bereiche die Startseite zeigt.
@Suite struct HomeSectionVisibilityTests {
    private enum TestError: Error { case userDefaultsUnavailable }

    private func makeDefaults() throws -> UserDefaults {
        let suiteName = "HomeSectionVisibilityTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw TestError.userDefaultsUnavailable
        }
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    /// Ohne gespeicherten Stand ist alles an — deshalb speichert die Ablage nur die AUSgeschalteten
    /// Bereiche. Ein neuer Bereich ist damit automatisch an, ohne Migration.
    @Test func everythingIsVisibleWithoutStoredState() throws {
        let defaults = try makeDefaults()

        for section in HomeSection.allCases {
            #expect(HomeSectionVisibility.isVisible(section, defaults: defaults))
        }
        #expect(HomeSectionVisibility.hidden(defaults: defaults).isEmpty)
        #expect(!HomeSectionVisibility.allHidden(
            discoverProducedNothing: true, defaults: defaults
        ))
    }

    @Test func hidingAndShowingRoundTrips() throws {
        let defaults = try makeDefaults()

        HomeSectionVisibility.setVisible(false, for: .favorites, defaults: defaults)
        #expect(!HomeSectionVisibility.isVisible(.favorites, defaults: defaults))
        #expect(HomeSectionVisibility.isVisible(.continueWatching, defaults: defaults))

        HomeSectionVisibility.setVisible(true, for: .favorites, defaults: defaults)
        #expect(HomeSectionVisibility.isVisible(.favorites, defaults: defaults))
        #expect(HomeSectionVisibility.hidden(defaults: defaults).isEmpty)
    }

    /// Alles aus ist ein gültiger Zustand (Nutzerentscheid 2026-09-05) — die Startseite zeigt dann
    /// einen eigenen Hinweis statt „Aktualisiere eine Quelle".
    @Test func allSectionsCanBeHidden() throws {
        let defaults = try makeDefaults()

        for section in HomeSection.allCases {
            HomeSectionVisibility.setVisible(false, for: section, defaults: defaults)
        }

        #expect(HomeSectionVisibility.allHidden(
            discoverProducedNothing: true, defaults: defaults
        ))
    }

    /// Ein einziger sichtbarer Bereich ist noch nicht „alles aus" — die Grenze muss genau sitzen,
    /// sonst erschiene der Leerhinweis über einer Startseite, die etwas zeigt.
    @Test func oneVisibleSectionIsNotAllHidden() throws {
        let defaults = try makeDefaults()
        for section in HomeSection.allCases where section != .favorites {
            HomeSectionVisibility.setVisible(false, for: section, defaults: defaults)
        }

        #expect(!HomeSectionVisibility.allHidden(
            discoverProducedNothing: true, defaults: defaults
        ))
    }

    /// **Der Bestandsfall, den B-797 fast gekostet hätte**.
    ///
    /// Ein Gerät mit den fünf älteren Bereichen aus und nie gewählter Entdecken-Kategorie: Die
    /// beiden neuen Schalter stehen auf AN, die Startseite ist trotzdem leer geräumt. Vor B-797
    /// bekam dieser Nutzer den richtigen Hinweis samt Weg zurück; ein reines Zählen der
    /// ausgeschalteten Bereiche hätte ihn ihm genommen.
    @Test func hidingEveryOlderSectionCountsAsAllHiddenWhenDiscoverShowsNothing() throws {
        let defaults = try makeDefaults()
        for section in HomeSection.allCases where !HomeSectionVisibility.discoverSections.contains(section) {
            HomeSectionVisibility.setVisible(false, for: section, defaults: defaults)
        }

        #expect(HomeSectionVisibility.isVisible(.discoverMovies, defaults: defaults))
        #expect(HomeSectionVisibility.isVisible(.discoverSeries, defaults: defaults))
        #expect(HomeSectionVisibility.allHidden(
            discoverProducedNothing: true, defaults: defaults
        ))
    }

    /// Die Gegenprobe zum Test darüber, und der Grund für den Parameter: Zeigt Entdecken etwas,
    /// ist die Startseite nicht leer — dann wäre der Hinweis eine Lüge über einem Bildschirm mit
    /// Inhalt.
    @Test func discoverWithContentIsNotAllHidden() throws {
        let defaults = try makeDefaults()
        for section in HomeSection.allCases where !HomeSectionVisibility.discoverSections.contains(section) {
            HomeSectionVisibility.setVisible(false, for: section, defaults: defaults)
        }

        #expect(!HomeSectionVisibility.allHidden(
            discoverProducedNothing: false, defaults: defaults
        ))
    }

    /// Sind die Entdecken-Schalter selbst aus, gilt der Hinweis unabhängig davon, was die
    /// Kategorien hergäben — sonst hinge er an einer Frage, die niemand mehr stellt.
    @Test func hiddenDiscoverMakesTheContentQuestionIrrelevant() throws {
        let defaults = try makeDefaults()
        for section in HomeSection.allCases {
            HomeSectionVisibility.setVisible(false, for: section, defaults: defaults)
        }

        #expect(HomeSectionVisibility.allHidden(
            discoverProducedNothing: false, defaults: defaults
        ))
    }

    /// Ein einziger sichtbarer Bestand-Bereich schlägt alles andere: Auch wenn Entdecken nichts
    /// zeigt, ist die Startseite dann nicht leer geräumt.
    @Test func oneVisibleOlderSectionIsNeverAllHidden() throws {
        let defaults = try makeDefaults()
        for section in HomeSection.allCases where section != .favorites {
            HomeSectionVisibility.setVisible(false, for: section, defaults: defaults)
        }

        #expect(!HomeSectionVisibility.allHidden(
            discoverProducedNothing: true, defaults: defaults
        ))
    }

    /// B-797-Gerätebefund: Die Trend-Reihen haben eigene Schalter. Ausgeschaltetes Entdecken
    /// darf sie deshalb weder ausblenden noch ihren Bau verhindern.
    @Test func hiddenDiscoverSectionsDoNotSuppressTrending() throws {
        let defaults = try makeDefaults()
        HomeSectionVisibility.setVisible(false, for: .discoverMovies, defaults: defaults)
        HomeSectionVisibility.setVisible(false, for: .discoverSeries, defaults: defaults)

        #expect(HomeSectionVisibility.allowsTrending(defaults: defaults))
    }

    /// Eine einzelne ausgeblendete Trend-Reihe darf die andere nicht mitnehmen: `allowsTrending`
    /// sperrt nur, wenn **beide** aus sind; die einzelne Wahl filtert danach der Reihenbau.
    @Test func hidingOneTrendingSectionStillAllowsTheOther() throws {
        let defaults = try makeDefaults()
        HomeSectionVisibility.setVisible(false, for: .trendingMovies, defaults: defaults)

        #expect(HomeSectionVisibility.allowsTrending(defaults: defaults))

        HomeSectionVisibility.setVisible(true, for: .trendingMovies, defaults: defaults)
        HomeSectionVisibility.setVisible(false, for: .trendingSeries, defaults: defaults)

        #expect(HomeSectionVisibility.allowsTrending(defaults: defaults))
    }

    /// Beide Trend-Schalter aus: der ganze Weg unterbleibt — kein Dateilesen, kein Netzabruf.
    @Test func hidingBothTrendingSectionsSuppressesTrending() throws {
        let defaults = try makeDefaults()
        HomeSectionVisibility.setVisible(false, for: .trendingMovies, defaults: defaults)
        HomeSectionVisibility.setVisible(false, for: .trendingSeries, defaults: defaults)

        #expect(!HomeSectionVisibility.allowsTrending(defaults: defaults))
    }

    // MARK: - Trend-Schalter wieder sichtbar (B-822, PR 7)

    /// Das Blatt „Startseite anpassen" zeigt alle Bereiche in der Reihenfolge der Startseite — die
    /// beiden Beliebtheits-Schalter stehen wieder zwischen Favoriten und Entdecken.
    @Test func theCustomizeSheetOffersTheTrendingSwitchesAgain() {
        #expect(HomeSection.allCases == [
            .heroStage, .continueWatching, .favorites, .trendingMovies, .trendingSeries,
            .discoverMovies, .discoverSeries
        ])
    }

    /// Was jemand vor der Abschaltung (oder während ihr) gewählt hat, gilt unverändert weiter.
    @Test func aStoredTrendingChoiceTakesEffectAgain() throws {
        let defaults = try makeDefaults()
        defaults.set(["trendingSeries"], forKey: "homeSectionsHidden")

        #expect(!HomeSectionVisibility.isVisible(.trendingSeries, defaults: defaults))
        #expect(HomeSectionVisibility.isVisible(.trendingMovies, defaults: defaults))
        #expect(HomeSectionVisibility.allowsTrending(defaults: defaults))
    }

    /// Mit Schalter kann jeder die Reihen ausblenden: Sichtbare Reihen verhindern den Hinweis
    /// „alles ausgeblendet" wieder, und erst nach dem Ausschalten beider erscheint er.
    @Test func visibleTrendingPreventsTheAllHiddenNoticeUntilBothAreOff() throws {
        let defaults = try makeDefaults()
        for section in HomeSection.allCases where !HomeSectionVisibility.discoverSections.contains(section)
            && section != .trendingMovies && section != .trendingSeries {
            HomeSectionVisibility.setVisible(false, for: section, defaults: defaults)
        }
        #expect(!HomeSectionVisibility.allHidden(discoverProducedNothing: true, defaults: defaults))

        HomeSectionVisibility.setVisible(false, for: .trendingMovies, defaults: defaults)
        #expect(!HomeSectionVisibility.allHidden(discoverProducedNothing: true, defaults: defaults))

        HomeSectionVisibility.setVisible(false, for: .trendingSeries, defaults: defaults)
        #expect(HomeSectionVisibility.allHidden(discoverProducedNothing: true, defaults: defaults))
    }

    @Test func bumpsRevisionOnlyOnRealChange() throws {
        let defaults = try makeDefaults()
        let key = HomeSectionVisibility.revisionKey

        #expect(HomeSectionVisibility.setVisible(false, for: .heroStage, defaults: defaults))
        let nachErster = defaults.integer(forKey: key)
        #expect(nachErster > 0)

        // Schon aus — kein Schreiben, kein Bump. Sonst baute die Startseite grundlos neu auf.
        #expect(!HomeSectionVisibility.setVisible(false, for: .heroStage, defaults: defaults))
        #expect(defaults.integer(forKey: key) == nachErster)
    }

    /// Ein Downgrade darf nicht an einer Kennung scheitern, die ein neuerer App-Stand geschrieben
    /// hat: Unbekanntes wird ignoriert, nicht als Fehler behandelt.
    @Test func unknownStoredSectionsAreIgnored() throws {
        let defaults = try makeDefaults()
        defaults.set(["favorites", "gibtEsNicht"], forKey: HomeSectionVisibility.storageKey)

        #expect(HomeSectionVisibility.hidden(defaults: defaults) == [.favorites])
        #expect(!HomeSectionVisibility.isVisible(.favorites, defaults: defaults))
    }

    /// **Sieben Bereiche, und die Liste ist vollständig aufgezählt.** Der Test ist bewusst eine
    /// Aufzählung und keine Zählung: Beide Blätter zeichnen `allCases`, ein hier unbemerkt
    /// hinzukommender Fall erschiene also ungeprüft als Schalter auf dem Bildschirm.
    ///
    /// Die beiden Entdecken-Fälle kamen mit B-797 dazu (Nutzerentscheid 2026-09-06); bis dahin
    /// war die Kategorienliste ihre einzige Sichtbarkeit.
    @Test func allSectionsAreEnumerated() {
        let namen = Set(HomeSection.allCases.map(\.rawValue))

        #expect(namen == ["heroStage", "continueWatching", "favorites",
                          "trendingMovies", "trendingSeries",
                          "discoverMovies", "discoverSeries"])
    }

    /// Die Entdecken-Reihen liegen in der Aufzählung **hinter** den Trend-Reihen: `allCases` ist
    /// zugleich die Zeilenfolge beider Blätter, und die soll der Startseite entsprechen.
    @Test func discoverSectionsComeLast() {
        #expect(HomeSection.allCases.suffix(2) == [.discoverMovies, .discoverSeries])
    }

    /// Die gespeicherten Kennungen sind Teil des Datenformats — ein Umbenennen würde die
    /// Einstellung stillschweigend zurücksetzen.
    @Test func rawValuesAreStable() {
        #expect(HomeSection.favorites.rawValue == "favorites")
        #expect(HomeSection.trendingMovies.rawValue == "trendingMovies")
        #expect(HomeSection.discoverMovies.rawValue == "discoverMovies")
        #expect(HomeSection.discoverSeries.rawValue == "discoverSeries")
    }

    /// **Die Kernzusage von B-797: Der Schalter fasst die Kategorienauswahl nicht an.**
    ///
    /// Geprüft wird der ganze Weg, nicht nur der Endzustand — ausschalten, gespeicherten Stand
    /// nachsehen, wieder einschalten. Ein Schalter, der beim Ausschalten leert, wäre am reinen
    /// Endzustand nach dem Wiedereinschalten nicht von einem verlustfreien zu unterscheiden,
    /// falls dabei ein Fallback einspränge.
    @Test func hidingDiscoverLeavesTheCategorySelectionUntouched() throws {
        let defaults = try makeDefaults()
        let quelle = UUID()
        DiscoverGroupSelectionListPersistence.setList(
            groupTitles: ["Action", "Komödie"], sourceID: quelle, kind: .vod, defaults: defaults
        )

        HomeSectionVisibility.setVisible(false, for: .discoverMovies, defaults: defaults)

        #expect(!HomeSectionVisibility.isVisible(.discoverMovies, defaults: defaults))
        #expect(
            DiscoverGroupSelectionListPersistence.storedList(
                sourceID: quelle, kind: .vod, defaults: defaults
            ) == .selected(groupTitles: ["Action", "Komödie"])
        )

        HomeSectionVisibility.setVisible(true, for: .discoverMovies, defaults: defaults)

        #expect(HomeSectionVisibility.isVisible(.discoverMovies, defaults: defaults))
        #expect(
            DiscoverGroupSelectionListPersistence.storedList(
                sourceID: quelle, kind: .vod, defaults: defaults
            ) == .selected(groupTitles: ["Action", "Komödie"])
        )
    }

    /// Umgekehrte Richtung: Die Kategorienauswahl darf den Schalter nicht verstellen. Sonst
    /// entstünde über einen zweiten Weg genau die „zweite Wahrheit", gegen die B-786 entschieden
    /// hatte — nur unsichtbar.
    @Test func changingTheCategorySelectionLeavesTheSwitchUntouched() throws {
        let defaults = try makeDefaults()
        let quelle = UUID()
        HomeSectionVisibility.setVisible(false, for: .discoverSeries, defaults: defaults)

        DiscoverGroupSelectionListPersistence.setList(
            groupTitles: [], sourceID: quelle, kind: .series, defaults: defaults
        )

        #expect(!HomeSectionVisibility.isVisible(.discoverSeries, defaults: defaults))
        #expect(HomeSectionVisibility.hidden(defaults: defaults) == [.discoverSeries])
    }

    /// Die Filme-Reihe abschalten darf die Serien-Reihe nicht mitnehmen — sie sind zwei Schalter,
    /// nicht einer mit zwei Beschriftungen.
    @Test func hidingDiscoverMoviesLeavesDiscoverSeriesVisible() throws {
        let defaults = try makeDefaults()

        HomeSectionVisibility.setVisible(false, for: .discoverMovies, defaults: defaults)

        #expect(!HomeSectionVisibility.isVisible(.discoverMovies, defaults: defaults))
        #expect(HomeSectionVisibility.isVisible(.discoverSeries, defaults: defaults))
    }

    /// Ein Bestandsgerät hat den Schlüssel längst — dort dürfen die beiden neuen Bereiche **an**
    /// sein, ohne dass jemand sie einschaltet. Genau dafür speichert die Ablage nur das
    /// Ausgeschaltete; dieser Test hält die Zusage für den konkreten Fall fest.
    @Test func discoverIsVisibleForAStoredStateThatPredatesIt() throws {
        let defaults = try makeDefaults()
        defaults.set(["favorites"], forKey: HomeSectionVisibility.storageKey)

        #expect(HomeSectionVisibility.isVisible(.discoverMovies, defaults: defaults))
        #expect(HomeSectionVisibility.isVisible(.discoverSeries, defaults: defaults))
        #expect(!HomeSectionVisibility.isVisible(.favorites, defaults: defaults))
    }
}

/// B-786 Teil 2: **Ein Schnappschuss speist Reihenbau UND Hintergrundarbeit.**
///
/// Beim ersten Anlauf waren die Reihen gefiltert, das Plakat-Laden bekam aber weiterhin die vollen
/// Listen — die Startseite sah richtig aus, holte aber Bilder für Karten, die niemand sieht. Der
/// benannte Filter macht dieses Auseinanderdriften sichtbar statt möglich; diese Tests halten
/// seine Zusage fest.
@Suite struct HomeSectionVisibleEntriesTests {
    private enum TestError: Error { case userDefaultsUnavailable }

    private func makeDefaults() throws -> UserDefaults {
        let suiteName = "HomeSectionVisibleEntriesTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw TestError.userDefaultsUnavailable
        }
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    private let eintraege = ["a", "b", "c"]

    @Test func aVisibleSectionKeepsAllItsEntries() throws {
        let defaults = try makeDefaults()

        #expect(HomeSectionVisibility.visibleEntries(
            eintraege, for: .continueWatching, defaults: defaults
        ) == eintraege)
    }

    /// Der Kern: Ausgeblendet heißt **leer**, nicht „wird später weggefiltert". Nur so entsteht
    /// für die Hintergrundarbeit gar nichts erst.
    @Test func ahiddenSectionYieldsNoEntries() throws {
        let defaults = try makeDefaults()
        HomeSectionVisibility.setVisible(false, for: .continueWatching, defaults: defaults)

        #expect(HomeSectionVisibility.visibleEntries(
            eintraege, for: .continueWatching, defaults: defaults
        ).isEmpty)
    }

    /// Ein ausgeblendeter Bereich darf einen anderen nicht mitnehmen — sonst verschwänden
    /// Favoriten, weil jemand Weiterschauen abgeschaltet hat.
    @Test func hidingOneSectionLeavesTheOtherUntouched() throws {
        let defaults = try makeDefaults()
        HomeSectionVisibility.setVisible(false, for: .continueWatching, defaults: defaults)

        #expect(HomeSectionVisibility.visibleEntries(
            eintraege, for: .continueWatching, defaults: defaults
        ).isEmpty)
        #expect(HomeSectionVisibility.visibleEntries(
            eintraege, for: .favorites, defaults: defaults
        ) == eintraege)
    }

    @Test func hidingFavoritesLeavesContinueWatchingUntouched() throws {
        let defaults = try makeDefaults()
        HomeSectionVisibility.setVisible(false, for: .favorites, defaults: defaults)

        #expect(HomeSectionVisibility.visibleEntries(
            eintraege, for: .favorites, defaults: defaults
        ).isEmpty)
        #expect(HomeSectionVisibility.visibleEntries(
            eintraege, for: .continueWatching, defaults: defaults
        ) == eintraege)
    }

    /// Gegenprobe: Sind beide sichtbar, bleibt alles unverändert — ein Filter, der immer leert,
    /// wäre sonst ebenfalls „grün", und die Startseite bliebe für immer leer.
    @Test func nothingIsFilteredWhenBothAreVisible() throws {
        let defaults = try makeDefaults()

        for section in [HomeSection.continueWatching, .favorites] {
            #expect(HomeSectionVisibility.visibleEntries(
                eintraege, for: section, defaults: defaults
            ) == eintraege)
        }
    }

    /// Wieder eingeschaltet kommen die Einträge zurück — die Sichtbarkeit filtert, sie löscht nicht.
    @Test func showingASectionAgainRestoresItsEntries() throws {
        let defaults = try makeDefaults()
        HomeSectionVisibility.setVisible(false, for: .favorites, defaults: defaults)
        HomeSectionVisibility.setVisible(true, for: .favorites, defaults: defaults)

        #expect(HomeSectionVisibility.visibleEntries(
            eintraege, for: .favorites, defaults: defaults
        ) == eintraege)
    }
}

/// B-877: Die Leerzustands-Frage zählt die effektive Menge — auch ausgeblendete Inhaltsbereiche
/// räumen die Startseite.
@Suite struct HomeSectionVisibilityContentSectionTests {
    @Test func hiddenKindsCountTowardsAnEmptyHome() throws {
        let suiteName = "HomeSectionVisibilityContentSectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        // Bestand-Bereiche aus; übrig bleiben nur noch die beiden Arten-Trends.
        for section in [HomeSection.continueWatching, .favorites] {
            HomeSectionVisibility.setVisible(false, for: section, defaults: defaults)
        }
        #expect(!HomeSectionVisibility.allHidden(discoverProducedNothing: true, defaults: defaults))

        ContentSectionVisibility.setVisible(false, for: .films, defaults: defaults)
        #expect(!HomeSectionVisibility.allHidden(discoverProducedNothing: true, defaults: defaults))

        ContentSectionVisibility.setVisible(false, for: .series, defaults: defaults)
        #expect(HomeSectionVisibility.allHidden(discoverProducedNothing: true, defaults: defaults))
    }

    @Test func trendingIsOffOnlyWhenBothKindsAreHidden() throws {
        let suiteName = "HomeSectionVisibilityContentSectionTests.trending.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        ContentSectionVisibility.setVisible(false, for: .films, defaults: defaults)
        #expect(HomeSectionVisibility.allowsTrending(defaults: defaults))

        ContentSectionVisibility.setVisible(false, for: .series, defaults: defaults)
        #expect(!HomeSectionVisibility.allowsTrending(defaults: defaults))
    }
}

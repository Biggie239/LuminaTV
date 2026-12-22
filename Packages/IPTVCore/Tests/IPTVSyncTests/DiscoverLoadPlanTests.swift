import Foundation
import IPTVModels
import Testing
@testable import IPTVSync

/// **Die Kernzusage von B-797: „ausgeblendet heißt gar nicht erst laden"**.
///
/// Der Ladelauf selbst (`HomeContent.loadDiscover`) ist nicht aufbaubar — er hängt an einer
/// SwiftUI-View mit Umgebung, `@Query` und Datenbank-Kontext. Prüfbar ist die Entscheidung, die
/// er trifft, und genau die steht deshalb in `DiscoverLoadPlan`. Fällt eine Art aus dieser Liste,
/// unterbleiben ihr Gruppen-Verzeichnis, ihre Fenster-Reads und ihre Plakat-Ziele — die Schleife
/// im Lader hat keinen anderen Weg hinein.
@Suite struct DiscoverLoadPlanTests {
    private enum TestError: Error { case userDefaultsUnavailable }

    private func makeDefaults() throws -> UserDefaults {
        let suiteName = "DiscoverLoadPlanTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw TestError.userDefaultsUnavailable
        }
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    /// Werkseinstellung: beide Arten werden geladen — sonst wäre ein Filter, der immer leert,
    /// ebenfalls „grün", und die Startseite bliebe für alle leer.
    @Test func bothKindsLoadWithoutStoredState() throws {
        let defaults = try makeDefaults()

        #expect(DiscoverLoadPlan.kindsToLoad(defaults: defaults) == [.vod, .series])
    }

    @Test func hidingMoviesDropsOnlyMovies() throws {
        let defaults = try makeDefaults()
        HomeSectionVisibility.setVisible(false, for: .discoverMovies, defaults: defaults)

        #expect(DiscoverLoadPlan.kindsToLoad(defaults: defaults) == [.series])
    }

    @Test func hidingSeriesDropsOnlySeries() throws {
        let defaults = try makeDefaults()
        HomeSectionVisibility.setVisible(false, for: .discoverSeries, defaults: defaults)

        #expect(DiscoverLoadPlan.kindsToLoad(defaults: defaults) == [.vod])
    }

    /// Beide aus heißt: kein einziger Read. Das ist die Stelle, an der der Schalter Arbeit spart
    /// und nicht nur Anzeige.
    @Test func hidingBothLoadsNothing() throws {
        let defaults = try makeDefaults()
        HomeSectionVisibility.setVisible(false, for: .discoverMovies, defaults: defaults)
        HomeSectionVisibility.setVisible(false, for: .discoverSeries, defaults: defaults)

        #expect(DiscoverLoadPlan.kindsToLoad(defaults: defaults).isEmpty)
    }

    /// Wieder eingeschaltet lädt wieder — der Plan filtert, er merkt sich nichts.
    @Test func showingAgainLoadsAgain() throws {
        let defaults = try makeDefaults()
        HomeSectionVisibility.setVisible(false, for: .discoverMovies, defaults: defaults)
        HomeSectionVisibility.setVisible(true, for: .discoverMovies, defaults: defaults)

        #expect(DiscoverLoadPlan.kindsToLoad(defaults: defaults) == [.vod, .series])
    }

    /// Die Reihenfolge ist die Anzeigefolge der Startseite (Filme vor Serien) und darf sich durch
    /// das Filtern nicht drehen — deshalb filtert der Plan die Eingabe, statt eine Menge zu
    /// sortieren.
    @Test func theOrderComesFromTheCandidatesNotFromSorting() throws {
        let defaults = try makeDefaults()

        #expect(DiscoverLoadPlan.kindsToLoad(candidates: [.series, .vod], defaults: defaults)
            == [.series, .vod])
    }

    /// Ein Bestand-Schalter darf Entdecken nicht mitnehmen: Wer Favoriten abschaltet, will
    /// deswegen keine leeren Entdecken-Reihen.
    @Test func hidingAnOlderSectionDoesNotAffectTheLoadPlan() throws {
        let defaults = try makeDefaults()
        HomeSectionVisibility.setVisible(false, for: .favorites, defaults: defaults)
        HomeSectionVisibility.setVisible(false, for: .trendingMovies, defaults: defaults)

        #expect(DiscoverLoadPlan.kindsToLoad(defaults: defaults) == [.vod, .series])
    }

    /// `.live` hat keinen Entdecken-Schalter. Es steht nie in den Kandidaten, aber der Plan darf
    /// eine Art ohne Schalter auch nicht stillschweigend verschlucken — sonst verschwände sie
    /// später bei einer Erweiterung, ohne dass jemand es entschieden hätte.
    @Test func aKindWithoutASwitchIsKept() throws {
        let defaults = try makeDefaults()

        #expect(DiscoverLoadPlan.kindsToLoad(candidates: [.live], defaults: defaults) == [.live])
    }
}

/// **Der Anzeige-Riegel**.
///
/// Der Lade-Riegel wirkt erst, wenn der asynchrone Lauf zurückschreibt. Bis dahin hält die
/// Oberfläche den alten Schnappschuss — ohne diese Regel bliebe die gerade abgeschaltete Reihe
/// stehen, ihre Karten wären antippbar, und der Top-Shelf-Stand veröffentlichte sie weiter.
///
/// **Was diese Suite prüft und was nicht:** Sie prüft die Regel. Dass
/// `visibleDiscoverSections` sie anwendet, hängt an einer SwiftUI-View und ist nicht aufbaubar;
/// dort sichert es der Aufruf selbst, den derselbe Riegel wie im Lader benutzt.
@Suite struct DiscoverDisplayGateTests {
    private enum TestError: Error { case userDefaultsUnavailable }

    private func makeDefaults() throws -> UserDefaults {
        let suiteName = "DiscoverDisplayGateTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw TestError.userDefaultsUnavailable
        }
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    @Test func bothKindsShowWithoutStoredState() throws {
        let defaults = try makeDefaults()

        #expect(DiscoverLoadPlan.shows(kind: .vod, defaults: defaults))
        #expect(DiscoverLoadPlan.shows(kind: .series, defaults: defaults))
    }

    /// Der Kern: **sofort** nach dem Umschalten, ohne dass irgendein Ladelauf gelaufen wäre.
    /// Genau dieses Fenster war der Befund.
    @Test func switchingOffHidesTheKindImmediately() throws {
        let defaults = try makeDefaults()
        HomeSectionVisibility.setVisible(false, for: .discoverMovies, defaults: defaults)

        #expect(!DiscoverLoadPlan.shows(kind: .vod, defaults: defaults))
        #expect(DiscoverLoadPlan.shows(kind: .series, defaults: defaults))
    }

    @Test func switchingOffSeriesHidesOnlySeries() throws {
        let defaults = try makeDefaults()
        HomeSectionVisibility.setVisible(false, for: .discoverSeries, defaults: defaults)

        #expect(!DiscoverLoadPlan.shows(kind: .series, defaults: defaults))
        #expect(DiscoverLoadPlan.shows(kind: .vod, defaults: defaults))
    }

    @Test func switchingBackOnShowsAgainImmediately() throws {
        let defaults = try makeDefaults()
        HomeSectionVisibility.setVisible(false, for: .discoverMovies, defaults: defaults)
        HomeSectionVisibility.setVisible(true, for: .discoverMovies, defaults: defaults)

        #expect(DiscoverLoadPlan.shows(kind: .vod, defaults: defaults))
    }

    /// Anzeige- und Lade-Riegel müssen **dieselbe** Antwort geben. Zwei Regeln, die auseinander
    /// laufen können, wären schlimmer als eine zu spät wirkende.
    @Test func theDisplayGateAndTheLoadPlanAgree() throws {
        let defaults = try makeDefaults()
        HomeSectionVisibility.setVisible(false, for: .discoverSeries, defaults: defaults)

        let geladen = DiscoverLoadPlan.kindsToLoad(defaults: defaults)
        for kind in [ChannelKind.vod, .series] {
            #expect(DiscoverLoadPlan.shows(kind: kind, defaults: defaults) == geladen.contains(kind))
        }
    }

    /// Ein Bestand-Schalter darf die Anzeige von Entdecken nicht mitnehmen.
    @Test func hidingAnOlderSectionDoesNotHideDiscover() throws {
        let defaults = try makeDefaults()
        HomeSectionVisibility.setVisible(false, for: .heroStage, defaults: defaults)

        #expect(DiscoverLoadPlan.shows(kind: .vod, defaults: defaults))
        #expect(DiscoverLoadPlan.shows(kind: .series, defaults: defaults))
    }
}

/// B-877: Eine ausgeblendete Art lädt keine Entdecken-Reihe.
@Suite struct DiscoverLoadPlanContentSectionTests {
    @Test func hiddenKindsAreNotLoaded() throws {
        let suiteName = "DiscoverLoadPlanContentSectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        ContentSectionVisibility.setVisible(false, for: .films, defaults: defaults)
        #expect(DiscoverLoadPlan.kindsToLoad(defaults: defaults) == [.series])
        #expect(!DiscoverLoadPlan.shows(kind: .vod, defaults: defaults))

        ContentSectionVisibility.setVisible(false, for: .series, defaults: defaults)
        #expect(DiscoverLoadPlan.kindsToLoad(defaults: defaults).isEmpty)
    }
}

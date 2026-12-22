import Foundation
import SwiftUI
import Testing
import IPTVDesignSystem
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-876 PR 7b (Schicht B): Die veröffentlichten Reihen der Startseite leben nur unter der Lese-Epoche,
/// für die sie gebaut wurden.
@Suite struct HomeLockEpochHostedTests {
    private let source = UUID()
    private let list = ContentLockList()!

    private func epoch(_ snapshot: ContentLockSnapshot, _ catalog: Int) -> ContentLockEpoch {
        ContentLockEpoch(scope: ContentLockScope(snapshot: snapshot), catalog: catalog)
    }

    private func card(_ id: String) -> HomeCard {
        HomeCard(
            id: id,
            target: .channel(CachedChannel(streamID: id, name: id, kind: .vod, sourceID: source)),
            item: CatalogItem(
                title: id, year: "", genre: "", kind: .film, gradientTop: .black, gradientBottom: .black
            )
        )
    }

    private func data(builtUnder built: ContentLockEpoch?) -> HomeRailData {
        HomeRailData(
            heroSlides: [],
            homeRails: [HomeRail(id: HomeRail.continueRailID, label: "W", cards: [card("a")], header: nil)],
            trendingRails: [], discoverRails: [], epoch: built
        )
    }

    /// Wieder-Sperren und ein Import unter greifender Sperre machen die Reihen synchron neutral.
    @Test func reLockAndImportMakeNoPublishedCardVisible() {
        let locked = epoch(.enforced(list), 3)
        let built = data(builtUnder: locked)
        #expect(built.shown(under: locked).allRails.count == 1)
        // Import: gleicher Sperrstand, Zähler gestiegen.
        #expect(built.shown(under: epoch(.enforced(list), 4)).allRails.isEmpty)
        // Wieder-Sperren nach offener Sitzung: unter anderem Stand gebaut.
        #expect(data(builtUnder: epoch(.unlocked, 0)).shown(under: locked).allRails.isEmpty)
        // „Alles gesperrt" ist ein anderer Stand als „Liste".
        #expect(built.shown(under: epoch(.lockEverything, 3)).allRails.isEmpty)
        // Nie gebaut: unter greifender Sperre nichts.
        #expect(data(builtUnder: nil).shown(under: locked).allRails.isEmpty)
    }

    /// Ohne greifende Sperre ändert sich nichts: dieselben Reihen, auch nach einem Import.
    @Test func withoutAnEnforcingLockTheRailsAreAlwaysShown() {
        for current in [epoch(.off, 0), epoch(.unlocked, 0)] {
            #expect(data(builtUnder: nil).shown(under: current).allRails.count == 1)
            #expect(data(builtUnder: epoch(.enforced(list), 1)).shown(under: current).allRails.count == 1)
        }
    }

    /// B-918: Leer heißt erst dann „Katalog leer", wenn der Aufbau Entdecken schon kannte. Ein früherer
    /// Aufbau, die neutrale Fläche und Reihen mit Inhalt zeigen den Hinweis nie.
    @Test func catalogEmptyStateNeedsABuildThatSawCompletedDiscover() {
        let open = epoch(.off, 0)
        let beforeDiscover = HomeRailData(epoch: open, reflectsCompletedDiscover: false)
        let afterDiscover = HomeRailData(epoch: open, reflectsCompletedDiscover: true)
        #expect(!beforeDiscover.showsCatalogEmptyState)
        #expect(afterDiscover.showsCatalogEmptyState)
        #expect(!HomeRailData().showsCatalogEmptyState)

        var withRails = data(builtUnder: open)
        withRails.reflectsCompletedDiscover = true
        #expect(!withRails.showsCatalogEmptyState)

        // Wieder-Sperren: die neutrale Fläche ist „noch nicht gebaut", kein leerer Katalog.
        let locked = epoch(.enforced(list), 3)
        let builtUnlocked = HomeRailData(epoch: epoch(.unlocked, 0), reflectsCompletedDiscover: true)
        #expect(!builtUnlocked.shown(under: locked).showsCatalogEmptyState)
    }

    /// B-918: Nach dem Wieder-Sperren bleibt der Abschluss-Zähler positiv, die
    /// Entdecken-Sektionen der alten Epoche sind aber verworfen. Ein frischer, leerer Aufbau unter der
    /// neuen Epoche darf den Hinweis erst zeigen, wenn Entdecken unter ihr abgeschlossen ist.
    @Test func reLockKeepsTheHintAwayUntilDiscoverCompletesUnderTheNewEpoch() {
        let unlocked = epoch(.unlocked, 0)
        let locked = epoch(.enforced(list), 3)
        // Entdecken lief unter der offenen Sitzung; jetzt greift die Sperre, der neue Lauf lädt noch.
        let staleSectionsPermitted = locked.permitsData(builtFor: unlocked)
        #expect(!staleSectionsPermitted)
        let duringReload = HomeRailData(
            epoch: locked,
            reflectsCompletedDiscover: HomeRailData.reflectsCompletedDiscover(
                hasCompletedRun: true, isDiscoverDataPermitted: staleSectionsPermitted
            )
        )
        #expect(!duringReload.shown(under: locked).showsCatalogEmptyState)

        // Entdecken ist unter der neuen Epoche fertig und bleibt leer: jetzt erst der Hinweis.
        let afterReload = HomeRailData(
            epoch: locked,
            reflectsCompletedDiscover: HomeRailData.reflectsCompletedDiscover(
                hasCompletedRun: true, isDiscoverDataPermitted: locked.permitsData(builtFor: locked)
            )
        )
        #expect(afterReload.shown(under: locked).showsCatalogEmptyState)
        // Vor dem allerersten Abschluss nie.
        #expect(!HomeRailData.reflectsCompletedDiscover(hasCompletedRun: false, isDiscoverDataPermitted: true))
    }

    /// Das Urteil über eine Folge ohne Katalogzeile gilt nur für seine Epoche und nur für erlaubte Schlüssel.
    @Test func episodeVerdictsAreBoundToTheirEpoch() {
        let key = ProgressKey(streamID: "e1", sourceID: source, kindRawValue: "series")
        let other = ProgressKey(streamID: "e2", sourceID: source, kindRawValue: "series")
        let locked = epoch(.enforced(list), 3)
        let verdicts = ContinueEpisodeVerdicts(epoch: locked, allowed: [key])
        #expect(verdicts.allows(key, under: locked))
        #expect(!verdicts.allows(other, under: locked))
        // Nach einem Import (Zähler) oder Wieder-Sperren gilt das alte Urteil nicht mehr.
        #expect(!verdicts.allows(key, under: epoch(.enforced(list), 4)))
        #expect(!ContinueEpisodeVerdicts().allows(key, under: locked))
    }
}

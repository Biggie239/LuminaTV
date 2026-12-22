import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-876 PR 7b: Auswahlzustände leben nur unter ihrer Lese-Epoche; das Umschalten
/// erhält gespeicherte, unsichtbare Kategorien.
struct LockBoundTests {
    private let list = ContentLockList()!
    private let source = UUID()

    private func epoch(_ snapshot: ContentLockSnapshot, _ catalog: Int) -> ContentLockEpoch {
        ContentLockEpoch(scope: ContentLockScope(snapshot: snapshot), catalog: catalog)
    }

    private func group(_ title: String) -> ChannelGroupSummary {
        ChannelGroupSummary(sourceID: source, groupTitle: title, channelCount: 3)
    }

    private typealias Bound = LockBound<DiscoverGroupSelectionListLoadState>

    private func open(_ groups: [ChannelGroupSummary], at epoch: ContentLockEpoch) -> Bound {
        var bound = Bound(.idle)
        bound.start(under: epoch, neutral: .loading, keepingContent: DiscoverGroupSelectionListRefresh.stateWhenStarting)
        bound.finish(
            loaded: .content(groups: groups), captured: epoch, under: epoch, neutral: .loading,
            merge: { DiscoverGroupSelectionListRefresh.stateWhenFinishing(loaded: $0, current: $1) }
        )
        return bound
    }

    private func finish(_ bound: inout Bound, _ loaded: DiscoverGroupSelectionListLoadState, captured: ContentLockEpoch, now: ContentLockEpoch) {
        bound.finish(
            loaded: loaded, captured: captured, under: now, neutral: .loading,
            merge: { DiscoverGroupSelectionListRefresh.stateWhenFinishing(loaded: $0, current: $1) }
        )
    }

    /// Wieder-Sperren und Import machen den Inhalt synchron neutral — nie ein alter Name.
    @Test func contentIsNeutralTheMomentTheEpochChanges() {
        let locked = epoch(.enforced(list), 1)
        let bound = open([group("Privat"), group("Kino")], at: locked)
        #expect(bound.shown(under: locked, neutral: .loading) == .content(groups: [group("Privat"), group("Kino")]))
        #expect(bound.shown(under: epoch(.enforced(list), 2), neutral: .loading) == .loading)
        #expect(bound.shown(under: epoch(.lockEverything, 1), neutral: .loading) == .loading)
        // Aus offener Sitzung neu gesperrt: unter anderem Stand gelesen.
        let fromOpen = open([group("Privat")], at: epoch(.unlocked, 0))
        #expect(fromOpen.shown(under: locked, neutral: .loading) == .loading)
    }

    /// Ein fehlgeschlagener Lauf behält alten Inhalt nur in derselben Epoche, nie über eine Sperre hinweg.
    @Test func aFailedReadNeverKeepsContentFromAnotherEpoch() {
        let before = epoch(.enforced(list), 1)
        let after = epoch(.enforced(list), 2)
        var bound = open([group("Privat")], at: before)
        // Gleiche Epoche: Komfort bleibt (Inhalt steht weiter).
        var same = bound
        finish(&same, .failed, captured: before, now: before)
        #expect(same.shown(under: before, neutral: .loading) == .content(groups: [group("Privat")]))
        // Nach Import: Start macht neutral, der Fehlschlag zeigt Fehler, nie den alten Inhalt.
        bound.start(under: after, neutral: .loading, keepingContent: DiscoverGroupSelectionListRefresh.stateWhenStarting)
        #expect(bound.shown(under: after, neutral: .loading) == .loading)
        finish(&bound, .failed, captured: after, now: after)
        #expect(bound.shown(under: after, neutral: .loading) == .failed)
    }

    /// Ein später Tick-Lauf, der vor dem Sperr- oder Katalogwechsel gelesen hat, schreibt nichts zurück.
    @Test func aLateRunFromAnOlderEpochIsDiscarded() {
        let old = epoch(.enforced(list), 1)
        let now = epoch(.enforced(list), 2)
        var bound = Bound(.idle)
        bound.start(under: now, neutral: .loading, keepingContent: DiscoverGroupSelectionListRefresh.stateWhenStarting)
        finish(&bound, .content(groups: [group("Privat")]), captured: old, now: now)
        #expect(bound.shown(under: now, neutral: .loading) != .content(groups: [group("Privat")]))
        finish(&bound, .content(groups: [group("Kino")]), captured: now, now: now)
        #expect(bound.shown(under: now, neutral: .loading) == .content(groups: [group("Kino")]))
        // Auch der späte Lauf nach dem frischen darf nichts mehr überschreiben.
        finish(&bound, .content(groups: [group("Privat")]), captured: old, now: now)
        #expect(bound.shown(under: now, neutral: .loading) == .content(groups: [group("Kino")]))
    }

    /// Ohne greifende Sperre bleibt der Komfort wie bisher, auch über Epochen hinweg.
    @Test func withoutAnEnforcingLockNothingChanges() {
        let off = epoch(.off, 0)
        var bound = open([group("A")], at: off)
        bound.start(under: off, neutral: .loading, keepingContent: DiscoverGroupSelectionListRefresh.stateWhenStarting)
        #expect(bound.shown(under: off, neutral: .loading) == .content(groups: [group("A")]))
        finish(&bound, .failed, captured: off, now: off)
        #expect(bound.shown(under: off, neutral: .loading) == .content(groups: [group("A")]))
    }

    // MARK: - Kanonische Liste

    @Test func theCanonicalListKeepsHiddenStoredEntriesWhileEnforcing() {
        let stored = DiscoverGroupSelectionListState.selected(groupTitles: ["Privat", "Kino"])
        let visible = [group("Kino"), group("Sport")]
        let canonical = DiscoverGroupSelectionCanonical.titles(groups: visible, stored: stored, preservesHidden: true)
        #expect(canonical == ["Privat", "Kino"])
        // Einen erlaubten Eintrag umschalten: der unsichtbare bleibt gespeichert.
        #expect(DiscoverGroupSelectionToggle.toggled("Sport", in: canonical) == ["Privat", "Kino", "Sport"])
        #expect(DiscoverGroupSelectionToggle.toggled("Kino", in: canonical) == ["Privat"])
        // Entsperrt (alle sichtbar): die unberührte Auswahl steht unverändert im Speicher.
        let unlocked = DiscoverGroupSelectionCanonical.titles(
            groups: [group("Privat"), group("Kino"), group("Sport")], stored: stored, preservesHidden: false
        )
        #expect(unlocked == ["Privat", "Kino"])
    }

    @Test func theCanonicalListRespectsTheLimitWithoutNamingHiddenEntries() {
        let stored = DiscoverGroupSelectionListState.selected(groupTitles: ["H1", "H2", "Kino"])
        let canonical = DiscoverGroupSelectionCanonical.titles(
            groups: [group("Kino"), group("Sport")], stored: stored, preservesHidden: true, limit: 3
        )
        #expect(canonical.count == 3)
        // Nur wegen unsichtbarer Einträge voll: Hinzufügen ist verwehrt, ohne Namen zu nennen.
        #expect(!DiscoverGroupSelectionToggle.canToggle("Sport", in: canonical, limit: 3))
        #expect(DiscoverGroupSelectionToggle.canToggle("Kino", in: canonical, limit: 3))
        // Eine explizit leere Auswahl bleibt leer, ein nie gesetzter Stand folgt der Projektion.
        #expect(DiscoverGroupSelectionCanonical.titles(
            groups: [group("Kino")], stored: .selected(groupTitles: []), preservesHidden: true
        ).isEmpty)
        #expect(DiscoverGroupSelectionCanonical.titles(
            groups: [group("Kino")], stored: .unset, preservesHidden: true
        ) == DiscoverGroupSelectionPresentation.selected(groups: [group("Kino")], stored: .unset).map(\.groupTitle))
    }

    /// Gruppen unter greifender Sperre gelesen, dann entsperrt: Die Herkunft bleibt „gesperrt gelesen",
    /// solange keine frische offene Lesung den Zustand ersetzt hat — auch bei verzögertem oder
    /// fehlgeschlagenem Neuladen. Der Tipp auf „Sport" lässt „Privat" gespeichert.
    @Test func theWriteBasisFollowsTheReadOriginNotTheCurrentState() {
        let locked = epoch(.enforced(list), 1)
        let open = epoch(.unlocked, 0)
        let stored = DiscoverGroupSelectionListState.selected(groupTitles: ["Privat", "Kino"])
        let visible = [group("Kino"), group("Sport")]
        var bound = self.open(visible, at: locked)
        func toggledSport() -> [String?]? {
            let canonical = DiscoverGroupSelectionCanonical.titles(
                groups: visible, stored: stored, preservesHidden: bound.wasReadUnderEnforcingLock
            )
            return DiscoverGroupSelectionToggle.toggled("Sport", in: canonical)
        }
        // Entsperrt, Neuladen noch nicht angekommen: Der Inhalt steht weiter, die Herkunft bleibt.
        bound.start(under: open, neutral: .loading, keepingContent: DiscoverGroupSelectionListRefresh.stateWhenStarting)
        #expect(bound.wasReadUnderEnforcingLock)
        #expect(toggledSport() == ["Privat", "Kino", "Sport"])
        // Neuladen schlägt fehl: Der alte Inhalt bleibt — und mit ihm seine Herkunft.
        finish(&bound, .failed, captured: open, now: open)
        #expect(bound.shown(under: open, neutral: .loading) == .content(groups: visible))
        #expect(bound.wasReadUnderEnforcingLock)
        #expect(toggledSport() == ["Privat", "Kino", "Sport"])
        // Erst eine frische vollständige Lesung unter offenem Stand ersetzt die Herkunft.
        finish(&bound, .content(groups: [group("Privat"), group("Kino"), group("Sport")]), captured: open, now: open)
        #expect(!bound.wasReadUnderEnforcingLock)
    }
}

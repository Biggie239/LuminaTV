import Testing
import Foundation
@testable import IPTVEPG

/// Fokuskoordination des tvOS-Rasters (B-878 D): Datenwechsel, Systemfokus und
/// Nutzerbewegung werden über Ereignisse getrennt, nicht über Kennungen oder Wartezeiten.
@Suite struct EPGFocusCoordinationTests {
    private typealias Coordination = EPGFocusCoordination
    private let loading = EPGFocusCoordination.LaneVersion(epoch: 1, isLoaded: false)
    private let loaded = EPGFocusCoordination.LaneVersion(epoch: 1, isLoaded: true)
    private let reloaded = EPGFocusCoordination.LaneVersion(epoch: 2, isLoaded: true)
    private let all: (String) -> Bool = { _ in true }

    // MARK: - Einordnung eines Fokuswechsels

    @Test func aFocusFromOutsideIsAnEntry() {
        #expect(Coordination.classify(previous: nil as (lane: String, version: Coordination.LaneVersion)?,
                                      newLane: "a", current: loaded) == .entered)
    }

    @Test func anotherLaneIsAVerticalMove() {
        #expect(Coordination.classify(previous: (lane: "a", version: loaded), newLane: "b", current: loaded) == .vertical)
    }

    @Test func theSameLaneWithUnchangedContentIsAHorizontalMove() {
        #expect(Coordination.classify(previous: (lane: "a", version: loaded), newLane: "a", current: loaded) == .horizontal)
    }

    /// Verzögerte Spur, das System wählt beim Fertigladen den direkten Nachbarn des Jetzt-Ziels:
    /// Das ist keine Bedienung — der Cursor darf nicht wandern.
    @Test func aSystemPickAfterTheLaneLoadedIsAContentChangeNotAUserMove() {
        #expect(Coordination.classify(previous: (lane: "a", version: loading), newLane: "a", current: loaded) == .contentChanged)
    }

    /// Nach `invalidateAll()` (neue Epoche) gilt dasselbe.
    @Test func aNewEpochMakesTheSameLaneAContentChange() {
        #expect(Coordination.classify(previous: (lane: "a", version: loaded), newLane: "a", current: reloaded) == .contentChanged)
    }

    // MARK: - Ausrichten nach dem Laden

    /// Das System behält die stabile Jetzt-Kennung: Kein Fokuswechsel wird gemeldet, ausgerichtet
    /// werden muss trotzdem.
    @Test func theFocusedLaneIsAlignedOnceItHasLoaded() {
        #expect(Coordination.shouldAlignAfterContentChange(focused: (lane: "a", version: loading), changedLane: "a", current: loaded))
        #expect(Coordination.shouldAlignAfterContentChange(focused: (lane: "a", version: loaded), changedLane: "a", current: reloaded))
    }

    /// `invalidateAll()` leert die fokussierte Spur: Der Fokus bleibt in ihr (Jetzt-Ziel), statt
    /// dass das System eine andere Spur wählt (Fokusprotokoll).
    @Test func aFocusedLaneThatWasEmptiedIsAlignedToo() {
        #expect(Coordination.shouldAlignAfterContentChange(
            focused: (lane: "a", version: loaded), changedLane: "a",
            current: EPGFocusCoordination.LaneVersion(epoch: 2, isLoaded: false)
        ))
    }

    @Test func otherOrUnchangedLanesAreNotAligned() {
        #expect(!Coordination.shouldAlignAfterContentChange(focused: (lane: "a", version: loading), changedLane: "b", current: loaded))
        #expect(!Coordination.shouldAlignAfterContentChange(focused: (lane: "a", version: loaded), changedLane: "a", current: loaded))
        #expect(!Coordination.shouldAlignAfterContentChange(
            focused: nil as (lane: String, version: Coordination.LaneVersion)?, changedLane: "a", current: loaded
        ))
    }

    // MARK: - Rückfokus nach dem Player

    @Test func theSystemsFirstFocusAfterThePlayerIsRedirectedToTheStartingCell() {
        var restore = EPGFocusRestore<String>()
        restore.presentationStarted(focused: "zelle", epoch: 1)
        #expect(restore.focusChanged(from: "zelle", to: nil, epoch: 1, isAvailable: all) == nil)
        #expect(restore.presentationEnded(currentFocus: nil, epoch: 1, isAvailable: all) == nil)
        #expect(restore.focusChanged(from: nil, to: "irgendwo", epoch: 1, isAvailable: all) == "zelle")
        #expect(restore.state == .idle)
    }

    @Test func aSystemFocusOnTheRightCellNeedsNoRedirect() {
        var restore = EPGFocusRestore<String>()
        restore.presentationStarted(focused: "zelle", epoch: 1)
        _ = restore.presentationEnded(currentFocus: nil, epoch: 1, isAvailable: all)
        #expect(restore.focusChanged(from: nil, to: "zelle", epoch: 1, isAvailable: all) == nil)
        #expect(restore.state == .idle)
    }

    /// Kommt der Fokus vor der Meldung „Player zu" zurück, wird sofort entschieden — der Auftrag
    /// bleibt nicht für eine spätere Bedienung scharf.
    @Test func aFocusThatReturnedBeforeTheEndIsDecidedImmediately() {
        var restore = EPGFocusRestore<String>()
        restore.presentationStarted(focused: "zelle", epoch: 1)
        #expect(restore.presentationEnded(currentFocus: "irgendwo", epoch: 1, isAvailable: all) == "zelle")
        #expect(restore.state == .idle)
        #expect(restore.focusChanged(from: "irgendwo", to: "nachbar", epoch: 1, isAvailable: all) == nil)
    }

    /// Nutzer navigiert oder drückt Menü, bevor der Systemfokus kam: Der Auftrag verfällt.
    @Test func aNewerUserActionCancelsThePendingRestore() {
        var down = EPGFocusRestore<String>()
        down.presentationStarted(focused: "zelle", epoch: 1)
        _ = down.presentationEnded(currentFocus: nil, epoch: 1, isAvailable: all)
        _ = down.focusChanged(from: nil, to: "zelle", epoch: 1, isAvailable: all)
        #expect(down.focusChanged(from: "zelle", to: "spur darunter", epoch: 1, isAvailable: all) == nil)

        var menu = EPGFocusRestore<String>()
        menu.presentationStarted(focused: "zelle", epoch: 1)
        _ = menu.presentationEnded(currentFocus: nil, epoch: 1, isAvailable: all)
        #expect(menu.focusChanged(from: "zelle", to: nil, epoch: 1, isAvailable: all) == nil)
        #expect(menu.state == .idle)
    }

    @Test func reopeningThePlayerReplacesAndInvalidationDropsThePendingRestore() {
        var restore = EPGFocusRestore<String>()
        restore.presentationStarted(focused: "erste", epoch: 1)
        _ = restore.presentationEnded(currentFocus: nil, epoch: 1, isAvailable: all)
        restore.presentationStarted(focused: "zweite", epoch: 1)
        _ = restore.presentationEnded(currentFocus: nil, epoch: 1, isAvailable: all)
        #expect(restore.focusChanged(from: nil, to: "irgendwo", epoch: 1, isAvailable: all) == "zweite")

        var dropped = EPGFocusRestore<String>()
        dropped.presentationStarted(focused: "zelle", epoch: 1)
        _ = dropped.presentationEnded(currentFocus: nil, epoch: 1, isAvailable: all)
        dropped.invalidate()
        #expect(dropped.focusChanged(from: nil, to: "irgendwo", epoch: 1, isAvailable: all) == nil)
    }

    // MARK: - Rückfokus und Epoche

    /// `invalidateAll()` während des Players (kein Rasterfokus): Der Auftrag verfällt beim
    /// Epochenwechsel; danach gilt das normale Ausrichten.
    @Test func anEpochChangeDuringThePresentationDropsTheRestore() {
        var restore = EPGFocusRestore<String>()
        restore.presentationStarted(focused: "zelle", epoch: 1)
        _ = restore.focusChanged(from: "zelle", to: nil, epoch: 1, isAvailable: all)
        restore.epochChanged(to: 2)
        #expect(restore.state == .idle)
        #expect(restore.presentationEnded(currentFocus: nil, epoch: 2, isAvailable: all) == nil)
        #expect(restore.focusChanged(from: nil, to: "neues ziel", epoch: 2, isAvailable: all) == nil)
    }

    /// Neuer Anker beim Schließen (`refreshAnchorIfNeeded()` nach ≥ 60 min): Die Epoche ist beim Ende
    /// eine andere — weder ein späterer noch der schon zurückgekehrte Fokus bekommt die alte Zelle.
    @Test func aNewAnchorOnCloseDropsTheRestoreWithAndWithoutReturnedFocus() {
        var pending = EPGFocusRestore<String>()
        pending.presentationStarted(focused: "zelle", epoch: 1)
        #expect(pending.presentationEnded(currentFocus: nil, epoch: 2, isAvailable: all) == nil)
        #expect(pending.state == .idle)
        #expect(pending.focusChanged(from: nil, to: "ziel zur cursor-zeit", epoch: 2, isAvailable: all) == nil)

        var returned = EPGFocusRestore<String>()
        returned.presentationStarted(focused: "zelle", epoch: 1)
        #expect(returned.presentationEnded(currentFocus: "systemwahl", epoch: 2, isAvailable: all) == nil)
        #expect(returned.state == .idle)
    }

    /// Ein scharfer Auftrag verfällt, wenn sich die Epoche vor dem ersten Fokus ändert.
    @Test func anArmedRestoreIsDroppedByALaterEpochChange() {
        var restore = EPGFocusRestore<String>()
        restore.presentationStarted(focused: "zelle", epoch: 1)
        _ = restore.presentationEnded(currentFocus: nil, epoch: 1, isAvailable: all)
        restore.epochChanged(to: 2)
        #expect(restore.focusChanged(from: nil, to: "irgendwo", epoch: 2, isAvailable: all) == nil)
        // Eine unveränderte Epoche lässt den Auftrag stehen.
        var unchanged = EPGFocusRestore<String>()
        unchanged.presentationStarted(focused: "zelle", epoch: 1)
        _ = unchanged.presentationEnded(currentFocus: nil, epoch: 1, isAvailable: all)
        unchanged.epochChanged(to: 1)
        #expect(unchanged.focusChanged(from: nil, to: "irgendwo", epoch: 1, isAvailable: all) == "zelle")
    }

    /// Jeder Anwendungsweg prüft, ob es die Zelle noch gibt — auch die sofortige Entscheidung.
    @Test func everyApplyPathChecksThatTheCellStillExists() {
        let gone: (String) -> Bool = { $0 != "zelle" }
        var immediate = EPGFocusRestore<String>()
        immediate.presentationStarted(focused: "zelle", epoch: 1)
        #expect(immediate.presentationEnded(currentFocus: "systemwahl", epoch: 1, isAvailable: gone) == nil)
        #expect(immediate.state == .idle)

        var armed = EPGFocusRestore<String>()
        armed.presentationStarted(focused: "zelle", epoch: 1)
        _ = armed.presentationEnded(currentFocus: nil, epoch: 1, isAvailable: all)
        #expect(armed.focusChanged(from: nil, to: "systemwahl", epoch: 1, isAvailable: gone) == nil)
    }
}

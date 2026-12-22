import Foundation
import Testing
@testable import IPTVPlayback

// Abbruch-Barriere der Navigations-Session (B-562).

/// Ein während des Seiten-Ladens abgebrochener Befehl darf auch dann kein Ergebnis
/// melden, wenn danach eine neue Eingabe kommt.
@Test func cancelledInFlightAbsoluteYieldsNoOutcome() async {
    let catalog = LiveZapControllableCatalog(["A", "B", "C", "D"])
    await catalog.hold(1)
    let session = makeLiveZapSession(
        catalog: catalog,
        start: liveZapWindow(["A", "B"], offset: 0, total: 4, current: 0, cap: 5),
        pageSize: 1
    )
    await session.enqueueAbsolute(rawIndex: 3)
    await catalog.waitUntilLoadStarts(1)
    #expect(await session.cancelPending() == 1)
    #expect(await session.pendingWindow.currentIndex == 0)

    await session.enqueueNeighbor(.next)
    await catalog.release(1)

    // Erstes und einziges Ergebnis ist der Wisch — vom bestätigten Sender aus gerechnet.
    guard case .newSelection(let selection) = await nextLiveZapOutcome(session) else {
        Issue.record("Wisch-Auswahl erwartet")
        return
    }
    #expect(selection.element == "B")
    #expect(selection.rawIndex == 1)
}

/// Eine vor dem Abbruch eingefangene Auswahl bleibt dauerhaft abgebrochen — auch nachdem eine
/// neue Eingabe die Session weiterlaufen lässt.
@Test func staleSelectionStaysCancelledAfterNextInput() async {
    let catalog = LiveZapControllableCatalog(["A", "B", "C"])
    let session = makeLiveZapSession(
        catalog: catalog,
        start: liveZapWindow(["A", "B", "C"], current: 0)
    )
    await session.enqueueNeighbor(.next)
    guard case .newSelection(let stale) = await nextLiveZapOutcome(session) else {
        Issue.record("B erwartet")
        return
    }
    await session.cancelPending()

    await session.enqueueNeighbor(.next)
    guard case .newSelection = await nextLiveZapOutcome(session) else {
        Issue.record("Neue Auswahl erwartet")
        return
    }
    #expect(await session.commit(stale) == .cancelled)
    #expect(await session.committedWindow.currentIndex == 0)
}

@Test func cancelPendingReportsDiscardedCommandCount() async {
    let catalog = LiveZapControllableCatalog(["A", "B", "C", "D"])
    await catalog.hold(1)
    let session = makeLiveZapSession(
        catalog: catalog,
        start: liveZapWindow(["A"], offset: 0, total: 4, current: 0, cap: 5),
        pageSize: 1
    )
    await session.enqueueNeighbor(.next)
    await catalog.waitUntilLoadStarts(1)
    await session.enqueueNeighbor(.next)
    await session.enqueueNeighbor(.next)

    #expect(await session.cancelPending() == 3)
    await catalog.release(1)
}

/// Die Grenze wirkt nur nach hinten: Ein NACH dem Abbruch angenommenes Kommando lebt normal
/// weiter. Die Aufrufseite verlässt sich darauf — sie friert die Reihenfolge auf ihrer Seite ein
/// und erwartet, dass ein danach zugestellter Wisch nicht mit verworfen wird.
@Test func enqueueAfterCancelBarrierSurvives() async {
    let catalog = LiveZapControllableCatalog(["A", "B", "C"])
    let session = makeLiveZapSession(
        catalog: catalog,
        start: liveZapWindow(["A", "B", "C"], current: 0)
    )
    #expect(await session.cancelPending() == 0)

    await session.enqueueNeighbor(.next)
    guard case .newSelection(let selection) = await nextLiveZapOutcome(session) else {
        Issue.record("Auswahl nach dem Abbruch erwartet")
        return
    }
    #expect(selection.element == "B")
    #expect((await session.commit(selection)).committedWindow != nil)
}

import Foundation
import Testing
@testable import IPTVPlayback

// MARK: - Promo-Sprung und Grenzen

/// Der angenommene Commit liefert das bestätigte Fenster in derselben Aktor-Antwort. Die
/// App-Schicht braucht dadurch zwischen Session-Commit und Engine-Load keinen zweiten `await`.
@Test func acceptedCommitReturnsCommittedWindowAtomically() async {
    let catalog = LiveZapControllableCatalog(["A", "B"])
    let session = makeLiveZapSession(catalog: catalog, start: liveZapWindow(["A", "B"]))
    await session.enqueueNeighbor(.next)
    guard case .newSelection(let selection) = await nextLiveZapOutcome(session) else {
        Issue.record("Erwartete Auswahl B")
        return
    }

    guard case .accepted(let committedWindow) = await session.commit(selection) else {
        Issue.record("Commit muss B annehmen")
        return
    }
    #expect(committedWindow.currentIndex == 1)
    #expect(committedWindow.elements[1] == "B")
}

/// Auch ergebnislose Ausgänge tragen die Seriennummer ihres Befehls,
/// damit die App nur die zugehörige Listenauswahl fortsetzt.
@Test func noMovementKeepsAcceptedCommandSerial() async {
    let catalog = LiveZapControllableCatalog(["A"])
    let session = makeLiveZapSession(catalog: catalog, start: liveZapWindow(["A"]))
    let requestID = UUID()

    let commandSerial = await session.enqueueAbsolute(rawIndex: 0, requestID: requestID)

    let outcome = await nextLiveZapOutcome(session)
    #expect(outcome.commandSerial == commandSerial)
    #expect(outcome.requestID == requestID)
    #expect(isNoMovement(outcome))
}

/// Nachbar- und Listeneingabe erhalten verschiedene Identitäten; ein altes Nachbarergebnis darf
/// dadurch keine jüngere Listen-Continuation abschließen.
@Test func acceptedCommandsReturnDistinctSerials() async {
    let catalog = LiveZapControllableCatalog(["A", "B"])
    let session = makeLiveZapSession(catalog: catalog, start: liveZapWindow(["A", "B"]))

    let neighborSerial = await session.enqueueNeighbor(.next)
    let absoluteSerial = await session.enqueueAbsolute(rawIndex: 0)

    #expect(neighborSerial != absoluteSerial)
}

@Test func absoluteRequestIDReachesSelectionAndReturnOutcome() async {
    let catalog = LiveZapControllableCatalog(["A", "B"])
    let session = makeLiveZapSession(catalog: catalog, start: liveZapWindow(["A", "B"]))
    let selectionRequestID = UUID()
    let returnRequestID = UUID()

    await session.enqueueAbsolute(rawIndex: 1, requestID: selectionRequestID)
    guard case .newSelection(let selection) = await nextLiveZapOutcome(session) else {
        Issue.record("Absolute Auswahl B erwartet")
        return
    }
    #expect(selection.requestID == selectionRequestID)

    await session.enqueueAbsolute(rawIndex: 0, requestID: returnRequestID)
    let outcome = await nextLiveZapOutcome(session)
    #expect(isReturnToCommitted(outcome))
    #expect(outcome.requestID == returnRequestID)
}

@Test func navigationSkipsSinglePromoBetweenRealChannels() async {
    let catalog = LiveZapControllableCatalog(["A", liveZapPromo, "B"])
    let session = makeLiveZapSession(catalog: catalog, start: liveZapWindow(["A", liveZapPromo, "B"]))
    await session.enqueueNeighbor(.next)
    guard case .newSelection(let selection) = await nextLiveZapOutcome(session) else {
        Issue.record("Erwartete Auswahl B")
        return
    }
    #expect(selection.element == "B")
    #expect(selection.rawIndex == 2)
}

@Test func navigationSkipsSeveralPromosInsideLoadedWindow() async {
    let catalog = LiveZapControllableCatalog(["A", liveZapPromo, liveZapPromo, liveZapPromo, "B"])
    let session = makeLiveZapSession(catalog: catalog, start: liveZapWindow(["A", liveZapPromo, liveZapPromo, liveZapPromo, "B"]))
    await session.enqueueNeighbor(.next)
    guard case .newSelection(let selection) = await nextLiveZapOutcome(session) else {
        Issue.record("Erwartete Auswahl B")
        return
    }
    #expect(selection.element == "B")
    #expect(selection.rawIndex == 4)
}

@Test func navigationLoadsAcrossPageBoundaryToSkipPromoBlock() async {
    let items = ["A", liveZapPromo, liveZapPromo, liveZapPromo, "B"]
    let catalog = LiveZapControllableCatalog(items)
    let session = makeLiveZapSession(
        catalog: catalog,
        start: liveZapWindow(["A", liveZapPromo], offset: 0, total: items.count, current: 0, cap: 5),
        pageSize: 2
    )
    await session.enqueueNeighbor(.next)
    guard case .newSelection(let selection) = await nextLiveZapOutcome(session) else {
        Issue.record("Erwartete Auswahl B hinter dem Seitenrand")
        return
    }
    #expect(selection.element == "B")
    #expect(selection.rawIndex == 4)
}

@Test func navigationStopsAtGroupStartAndEnd() async {
    let catalog = LiveZapControllableCatalog(["A", "B"])
    let session = makeLiveZapSession(catalog: catalog, start: liveZapWindow(["A", "B"], current: 0))
    await session.enqueueNeighbor(.previous)
    #expect(isNoMovement(await nextLiveZapOutcome(session)))

    let endSession = makeLiveZapSession(catalog: catalog, start: liveZapWindow(["A", "B"], current: 1))
    await endSession.enqueueNeighbor(.next)
    #expect(isNoMovement(await nextLiveZapOutcome(endSession)))
}

@Test func navigationDoesNothingInEmptyOrSingleChannelGroup() async {
    let empty = LiveZapControllableCatalog([])
    let emptySession = makeLiveZapSession(
        catalog: empty,
        start: liveZapWindow([], offset: 0, total: 0, current: 0)
    )
    await emptySession.enqueueNeighbor(.next)
    #expect(isNoMovement(await nextLiveZapOutcome(emptySession)))

    let single = LiveZapControllableCatalog(["A"])
    let singleSession = makeLiveZapSession(catalog: single, start: liveZapWindow(["A"]))
    await singleSession.enqueueNeighbor(.next)
    #expect(isNoMovement(await nextLiveZapOutcome(singleSession)))
}

@Test func visibleNeighborHelperSkipsPromoInLoadedWindowOnly() {
    let loaded = liveZapWindow(["A", liveZapPromo, "B"], current: 0)
    #expect(LiveZapVisibleNeighbor.element(in: loaded, direction: .next, isVisible: isVisibleLiveZapTitle) == "B")
    let atEdge = liveZapWindow(["A", liveZapPromo], current: 0)
    #expect(LiveZapVisibleNeighbor.element(in: atEdge, direction: .next, isVisible: isVisibleLiveZapTitle) == nil)
}

// MARK: - Vorläufiger Zeiger und FIFO

@Test func secondNextDuringHeldPageLandsOnC() async {
    let items = ["A", "B", "C"]
    let catalog = LiveZapControllableCatalog(items)
    await catalog.hold(1)
    let session = makeLiveZapSession(
        catalog: catalog,
        start: liveZapWindow(["A"], offset: 0, total: 3, current: 0, cap: 5),
        pageSize: 1
    )
    await session.enqueueNeighbor(.next)
    await catalog.waitUntilLoadStarts(1)
    await session.enqueueNeighbor(.next)
    await catalog.release(1)

    guard case .newSelection(let first) = await nextLiveZapOutcome(session) else {
        Issue.record("Erstes Ziel muss B sein")
        return
    }
    #expect(first.element == "B")
    #expect(first.rawIndex == 1)

    guard case .newSelection(let second) = await nextLiveZapOutcome(session) else {
        Issue.record("Zweites Ziel muss C sein")
        return
    }
    #expect(second.element == "C")
    #expect(second.rawIndex == 2)

    #expect(await session.commit(first) == .rejected)
    #expect((await session.commit(second)).committedWindow != nil)
    #expect(await session.committedWindow.currentIndex == 2)
}

@Test func commitBWaitsForQueuedCThenRejects() async {
    let items = ["A", "B", "C", "D"]
    let catalog = LiveZapControllableCatalog(items)
    await catalog.hold(2)
    let session = makeLiveZapSession(
        catalog: catalog,
        start: liveZapWindow(["A", "B"], offset: 0, total: 4, current: 0, cap: 5),
        pageSize: 1
    )
    await session.enqueueNeighbor(.next)
    guard case .newSelection(let b) = await nextLiveZapOutcome(session) else {
        Issue.record("B muss im Fenster liegen")
        return
    }
    #expect(b.element == "B")

    await session.enqueueNeighbor(.next)
    await catalog.waitUntilLoadStarts(2)

    let commitTask = Task { await session.commit(b) }
    await catalog.release(2)
    guard case .newSelection(let c) = await nextLiveZapOutcome(session) else {
        Issue.record("C muss nach der Freigabe kommen")
        return
    }
    #expect(c.element == "C")
    #expect(await commitTask.value == .rejected)
    #expect((await session.commit(c)).committedWindow != nil)
}

/// Reject muss dieselbe Warte-Grenze einhalten wie Commit: Solange C schon angenommen, aber noch
/// ungeklärt ist, darf Reject B das Fenster nicht auf A zurückrollen. Sonst rechnet der nächste
/// „Weiter"-Befehl von A aus erneut B.
@Test func rejectBWaitsForQueuedCThenRejects() async {
    let items = ["A", "B", "C", "D"]
    let catalog = LiveZapControllableCatalog(items)
    await catalog.hold(2)
    let session = makeLiveZapSession(
        catalog: catalog,
        start: liveZapWindow(["A", "B"], offset: 0, total: 4, current: 0, cap: 5),
        pageSize: 1
    )
    await session.enqueueNeighbor(.next)
    guard case .newSelection(let b) = await nextLiveZapOutcome(session) else {
        Issue.record("B muss im Fenster liegen")
        return
    }
    #expect(b.element == "B")

    await session.enqueueNeighbor(.next)
    await catalog.waitUntilLoadStarts(2)

    let rejectTask = Task { await session.reject(b) }
    await catalog.release(2)
    guard case .newSelection(let c) = await nextLiveZapOutcome(session) else {
        Issue.record("C muss nach der Freigabe kommen")
        return
    }
    #expect(c.element == "C")
    #expect(c.rawIndex == 2)
    #expect(await rejectTask.value == .rejected)
    #expect(await session.pendingWindow.currentIndex == 2)
    #expect((await session.commit(c)).committedWindow != nil)
}

@Test func backToCommittedDoesNotReload() async {
    let catalog = LiveZapControllableCatalog(["A", "B"])
    let session = makeLiveZapSession(catalog: catalog, start: liveZapWindow(["A", "B"], current: 0))
    await session.enqueueNeighbor(.next)
    guard case .newSelection(let b) = await nextLiveZapOutcome(session) else {
        Issue.record("B erwartet")
        return
    }
    await session.enqueueNeighbor(.previous)
    #expect(isReturnToCommitted(await nextLiveZapOutcome(session)))
    #expect(await session.commit(b) == .rejected)
    #expect(await session.pendingWindow.currentIndex == 0)
}

@Test func edgeCommandKeepsCommitBValid() async {
    let catalog = LiveZapControllableCatalog(["A", "B"])
    let session = makeLiveZapSession(catalog: catalog, start: liveZapWindow(["A", "B"], current: 0))
    await session.enqueueNeighbor(.next)
    guard case .newSelection(let b) = await nextLiveZapOutcome(session) else {
        Issue.record("B erwartet")
        return
    }
    await session.enqueueNeighbor(.next)
    #expect(isNoMovement(await nextLiveZapOutcome(session)))
    #expect((await session.commit(b)).committedWindow != nil)
    #expect(await session.committedWindow.currentIndex == 1)
}

@Test func pageReadErrorIsNoMovementAndKeepsCommitB() async {
    let items = ["A", "B", "C"]
    let catalog = LiveZapControllableCatalog(items)
    await catalog.fail(2)
    let session = makeLiveZapSession(
        catalog: catalog,
        start: liveZapWindow(["A", "B"], offset: 0, total: 3, current: 0, cap: 5),
        pageSize: 1
    )
    await session.enqueueNeighbor(.next)
    guard case .newSelection(let b) = await nextLiveZapOutcome(session) else {
        Issue.record("B erwartet")
        return
    }
    await session.enqueueNeighbor(.next)
    #expect(isNoMovement(await nextLiveZapOutcome(session)))
    #expect((await session.commit(b)).committedWindow != nil)
}

@Test func absoluteSelectionOvertakesNeighborResolve() async {
    let catalog = LiveZapControllableCatalog(["A", "B", "C", "D"])
    let session = makeLiveZapSession(catalog: catalog, start: liveZapWindow(["A", "B", "C", "D"], current: 0))
    await session.enqueueNeighbor(.next)
    guard case .newSelection(let b) = await nextLiveZapOutcome(session) else {
        Issue.record("B erwartet")
        return
    }
    await session.enqueueAbsolute(rawIndex: 3)
    guard case .newSelection(let d) = await nextLiveZapOutcome(session) else {
        Issue.record("Absolutes D erwartet")
        return
    }
    #expect(d.element == "D")
    #expect(d.rawIndex == 3)
    #expect(await session.commit(b) == .rejected)
    #expect((await session.commit(d)).committedWindow != nil)
}

@Test func cancelPendingFinishesCommitSilently() async {
    let items = ["A", "B", "C"]
    let catalog = LiveZapControllableCatalog(items)
    await catalog.hold(2)
    let session = makeLiveZapSession(
        catalog: catalog,
        start: liveZapWindow(["A", "B"], offset: 0, total: 3, current: 0, cap: 5),
        pageSize: 1
    )
    await session.enqueueNeighbor(.next)
    guard case .newSelection(let b) = await nextLiveZapOutcome(session) else {
        Issue.record("B erwartet")
        return
    }
    await session.enqueueNeighbor(.next)
    await catalog.waitUntilLoadStarts(2)
    let commitTask = Task { await session.commit(b) }
    await session.cancelPending()
    #expect(await commitTask.value == .cancelled)
    #expect(await session.committedWindow.currentIndex == 0)
    await catalog.release(2)
}

@Test func rejectAcceptedRevertsProvisionalPointer() async {
    let catalog = LiveZapControllableCatalog(["A", "B"])
    let session = makeLiveZapSession(catalog: catalog, start: liveZapWindow(["A", "B"], current: 0))
    await session.enqueueNeighbor(.next)
    guard case .newSelection(let b) = await nextLiveZapOutcome(session) else {
        Issue.record("B erwartet")
        return
    }
    #expect((await session.reject(b)).committedWindow != nil)
    #expect(await session.pendingWindow.currentIndex == 0)
    #expect(await session.committedWindow.currentIndex == 0)
}

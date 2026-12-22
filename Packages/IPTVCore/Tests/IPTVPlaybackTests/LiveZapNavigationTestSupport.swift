import Foundation
import Testing
@testable import IPTVPlayback

// Gemeinsame Vorrichtungen der Live-Zap-Navigationstests. Eigene Datei, weil sonst schon der
// Testrumpf einer Datei die Längenschwelle reißt; modulintern statt fileprivate, damit beide
// Testdateien dieselbe Vorrichtung nutzen statt sie zu verdoppeln.

let liveZapPromo = "#### promo ####"

func isVisibleLiveZapTitle(_ title: String) -> Bool {
    !title.hasPrefix("####")
}

func liveZapWindow(
    _ items: [String],
    offset: Int = 0,
    total: Int? = nil,
    current: Int = 0,
    cap: Int = 5
) -> LiveZapWindow<String> {
    LiveZapWindow(
        elements: items,
        offset: offset,
        totalCount: total ?? items.count,
        currentIndex: current,
        cap: cap
    )
}

actor LiveZapControllableCatalog {
    let items: [String]
    var holdOffsets: Set<Int> = []
    var failOffsets: Set<Int> = []
    var gates: [Int: [CheckedContinuation<Void, Never>]] = [:]
    var started: [Int: [CheckedContinuation<Void, Never>]] = [:]
    var startedOffsets: Set<Int> = []

    init(_ items: [String]) {
        self.items = items
    }

    func hold(_ offset: Int) {
        holdOffsets.insert(offset)
    }

    func fail(_ offset: Int) {
        failOffsets.insert(offset)
    }

    func waitUntilLoadStarts(_ offset: Int) async {
        if startedOffsets.contains(offset) { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if startedOffsets.contains(offset) {
                continuation.resume()
            } else {
                started[offset, default: []].append(continuation)
            }
        }
    }

    func release(_ offset: Int) {
        holdOffsets.remove(offset)
        let waiting = gates.removeValue(forKey: offset) ?? []
        waiting.forEach { $0.resume() }
    }

    func load(offset: Int, limit: Int) async throws -> [String] {
        startedOffsets.insert(offset)
        let waiters = started.removeValue(forKey: offset) ?? []
        waiters.forEach { $0.resume() }
        if holdOffsets.contains(offset) {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                gates[offset, default: []].append(continuation)
            }
        }
        if failOffsets.contains(offset) {
            throw LiveZapCatalogLoadError.failed
        }
        let end = min(items.count, offset + limit)
        guard offset < items.count, offset < end else { return [] }
        return Array(items[offset..<end])
    }
}

enum LiveZapCatalogLoadError: Error {
    case failed
}

func makeLiveZapSession(
    catalog: LiveZapControllableCatalog,
    start: LiveZapWindow<String>,
    pageSize: Int = 2
) -> LiveZapNavigationSession<String> {
    LiveZapNavigationSession(
        window: start,
        pageSize: pageSize,
        isVisible: { isVisibleLiveZapTitle($0) },
        loadPage: { offset, limit in
            try await catalog.load(offset: offset, limit: limit)
        }
    )
}

func nextLiveZapOutcome(
    _ session: LiveZapNavigationSession<String>
) async -> LiveZapNavigationSession<String>.NavigationOutcome {
    for await outcome in session.outcomes {
        return outcome
    }
    Issue.record("Outcome-Strom endete unerwartet")
    return .noMovement(commandSerial: -1, requestID: nil)
}

func isNoMovement(_ outcome: LiveZapNavigationSession<String>.NavigationOutcome) -> Bool {
    if case .noMovement = outcome { return true }
    return false
}

func isReturnToCommitted(_ outcome: LiveZapNavigationSession<String>.NavigationOutcome) -> Bool {
    if case .returnToCommitted = outcome { return true }
    return false
}

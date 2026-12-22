import Foundation
import Synchronization
import Testing
import IPTVDownloads
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-897: Das Reset-Tor des Download-Dienstes — Lesart des Zettels und Abräumen eines verweigerten
/// Erstaufbaus. Kein Test am Singleton: beides sind reine Funktionen auf Werten.
@Suite struct DownloadServiceResetGateHostedTests {
    private final class Calls: Sendable {
        private let box = Mutex(0)
        func increment() { box.withLock { $0 += 1 } }
        var count: Int { box.withLock { $0 } }
    }

    private func location(fileURL: URL, installID: String) -> AppResetMarkerLocation {
        AppResetMarkerLocation(
            store: FileAppResetStateStore(fileURL: fileURL, installID: installID),
            cursorStore: FileResetSignalCursorStore(
                fileURL: fileURL.deletingLastPathComponent().appending(path: "cursor.json"),
                installID: installID
            ),
            protectedFileURL: fileURL,
            protectedCursorFileURL: nil
        )
    }

    private func temporaryMarkerURL() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "b897-hosted-\(UUID().uuidString)", directoryHint: .isDirectory)
            .appending(path: "reset-marker.json")
    }

    @Test func lookupFailuresMapFailClosed() {
        #expect(DownloadService.ownedResetMarker(from: .identityUnavailable) == .identityUnavailable)
        #expect(DownloadService.ownedResetMarker(from: .locationUnavailable) == .locationUnavailable)
    }

    @Test func readyLookupReadsTheOwnMarker() throws {
        let url = temporaryMarkerURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let running = AppResetPersistedState(isRunning: true, lastCompletedStep: nil, scope: .ownLocal)
        let marker = location(fileURL: url, installID: "install-a")
        try marker.store.save(running)

        guard case .state(let state) = DownloadService.ownedResetMarker(from: .ready(marker)) else {
            Issue.record("Eigener Zettel nicht gelesen")
            return
        }
        #expect(state.isRunning)
        // Fremde Installation liest wie im Start-Check als `.idle`.
        let foreign = DownloadService.ownedResetMarker(
            from: .ready(location(fileURL: url, installID: "install-b"))
        )
        #expect(foreign == .state(.idle))
    }

    @Test func corruptMarkerReadsAsUnreadable() throws {
        let url = temporaryMarkerURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("{kaputt".utf8).write(to: url)
        #expect(
            DownloadService.ownedResetMarker(from: .ready(location(fileURL: url, installID: "a")))
                == .unreadable
        )
    }

    @Test func failedStartTakesWaitersAndCompletionsOfItsOwnRun() async {
        let runID = UUID()
        let calls = Calls()
        let resumed: DownloadCoordinator? = await withCheckedContinuation { continuation in
            var state = DownloadService.State()
            state.pipeline = (runID, Task {})
            state.readyWaiters = [continuation]
            state.pendingCompletions[.wifiOnly] = { calls.increment() }
            state.pendingCompletions[.allowsCellular] = { calls.increment() }

            let taken = state.takeFailedStart(runID: runID)
            #expect(state.pipeline == nil)
            #expect(state.readyWaiters.isEmpty)
            #expect(state.pendingCompletions.isEmpty)
            #expect(taken.completions.count == 2)
            for completion in taken.completions { completion() }
            for waiter in taken.waiters { waiter.resume(returning: nil) }
        }
        #expect(resumed == nil)
        #expect(calls.count == 2)
    }

    @Test func foreignRunTakesNothing() {
        var state = DownloadService.State()
        let current = UUID()
        state.pipeline = (current, Task {})
        state.pendingCompletions[.wifiOnly] = {}
        let transportTakes = Calls()

        let taken = state.takeFailedStart(runID: UUID()) {
            transportTakes.increment()
            return [{}]
        }
        #expect(taken.completions.isEmpty)
        #expect(taken.waiters.isEmpty)
        #expect(state.pipeline?.runID == current)
        #expect(state.pendingCompletions.count == 1)
        // Ein überholter Lauf greift auch nicht auf die Handler des Transports zu.
        #expect(transportTakes.count == 0)
    }

    /// Die Transport-Handler werden im selben Schritt entnommen, in dem der Lauf
    /// fällt. Ein danach abgelegter Handler (neuer Weckruf) gehört dem nächsten Lauf.
    @Test func transportCompletionsAreTakenInTheSameStepAndLaterOnesStay() {
        let runID = UUID()
        let oldCalls = Calls()
        let newCalls = Calls()
        var state = DownloadService.State()
        state.pipeline = (runID, Task {})
        var transportHeld: [@Sendable () -> Void] = [{ oldCalls.increment() }]

        let taken = state.takeFailedStart(runID: runID) {
            defer { transportHeld = [] }
            return transportHeld
        }
        #expect(state.pipeline == nil)
        // Neuer Weckruf zwischen Entnahme und Ausführung der entnommenen Handler.
        transportHeld.append { newCalls.increment() }
        state.pendingCompletions[.allowsCellular] = { newCalls.increment() }

        for completion in taken.completions { completion() }
        #expect(oldCalls.count == 1)
        #expect(newCalls.count == 0)
        #expect(transportHeld.count == 1)
        #expect(state.pendingCompletions.count == 1)
    }
}

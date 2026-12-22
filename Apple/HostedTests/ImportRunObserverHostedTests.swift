import Foundation
import SwiftData
import Synchronization
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-894: Verdrahtung `ImportFlowController` → `ImportRunObserving` (Hintergrund-Import).
///
/// Der Beobachter muss je Quelle genau einmal „begonnen" und je Warteschlange genau einmal
/// „beendet" hören — ein fehlendes Ende ließe den Systemauftrag offen, ein Beginn nach einem
/// Abbruch meldete einen Auftrag an, den niemand mehr beendet. Die Quellen existieren nicht im
/// Container und enden deshalb ohne Netz über `sourceRemoved` (Muster
/// `ImportReservationHostedTests`).
/// Ein mitgeschriebener `importSourceDidBegin`-Aufruf.
private struct RecordedBegin: Equatable {
    let sourceID: UUID
    let index: Int
    let total: Int
    let startKind: BackgroundImportStartKind
}

@Suite @MainActor struct ImportRunObserverHostedTests {
    private final class RecordingObserver: ImportRunObserving {
        private let log = Mutex<(begins: [RecordedBegin], ends: [Bool])>(([], []))

        var begins: [RecordedBegin] { log.withLock { $0.begins } }
        var ends: [Bool] { log.withLock { $0.ends } }

        func importSourceDidBegin(
            source: SourceSnapshot,
            position: (index: Int, total: Int),
            startKind: BackgroundImportStartKind
        ) {
            let begin = RecordedBegin(sourceID: source.id, index: position.index, total: position.total, startKind: startKind)
            log.withLock { $0.begins.append(begin) }
        }

        func importDidReport(_ event: ImportProgressEvent) {}

        func importRunDidEnd(succeeded: Bool) {
            log.withLock { $0.ends.append(succeeded) }
        }
    }

    private func makeSnapshot() -> SourceSnapshot {
        SourceSnapshot(id: UUID(), kind: .xtream, displayName: "Testquelle", credentialRef: nil, createdAt: .now)
    }

    /// Wartet auf eine Bedingung, höchstens fünf Sekunden — die Läufe hängen nur an Aktor-Hops.
    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test func singleRunBeginsOnceAsFirstImportAndEndsOnce() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let source = makeSnapshot()
        let observer = RecordingObserver()
        let controller = ImportFlowController(runObserver: observer)

        controller.start(source: source, container: container)
        try await waitUntil { !observer.ends.isEmpty }

        #expect(observer.begins == [.init(sourceID: source.id, index: 1, total: 1, startKind: .firstImport)])
        #expect(observer.ends.count == 1)
    }

    /// Abbruch vor dem Beginn: Der Lauf darf danach keinen Auftrag mehr anmelden.
    @Test func cancelEndsOnceAndSuppressesALateBegin() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let observer = RecordingObserver()
        let controller = ImportFlowController(runObserver: observer)

        controller.start(source: makeSnapshot(), container: container)
        controller.cancel()
        await controller.cancelInFlightWork()

        #expect(observer.begins.isEmpty)
        #expect(observer.ends == [false])
    }

    /// Warteschlange: ein Beginn je Quelle mit Position, aber nur ein Ende für die ganze Reihe.
    /// Die erste Quelle fällt als gelöscht aus der Gesamtzahl (B-616) — die zweite meldet sich
    /// deshalb als „1 von 1", nicht als „2 von 2".
    @Test func queueBeginsPerSourceAndEndsOnce() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let first = makeSnapshot()
        let second = makeSnapshot()
        let observer = RecordingObserver()
        let controller = ImportFlowController(runObserver: observer)

        controller.start(sources: [first, second], container: container)
        try await waitUntil { !observer.ends.isEmpty }

        #expect(observer.begins == [
            .init(sourceID: first.id, index: 1, total: 2, startKind: .firstImport),
            .init(sourceID: second.id, index: 1, total: 1, startKind: .firstImport)
        ])
        #expect(observer.ends.count == 1)
    }
}

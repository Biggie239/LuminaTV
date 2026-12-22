import Foundation
import Synchronization
import Testing
import IPTVModels
@testable import IPTVSync

/// B-897: Nachstellung eines frischen Hintergrund-Prozesses bei liegendem Reset-Zettel.
///
/// Der System-Neustart für eine Download-Meldung erreicht `AppResetController.checkMarkerAtStart()`
/// nicht. Vor dem Fix öffnete er trotzdem die Datenbank: Ein Schreib-Trichter schrieb in den halb
/// geräumten Bestand, und danach verweigerte `withExclusiveStoreAccess` das Notlöschen mit
/// `containerAlreadyLive` (belegt am 2026-11-17, B-897).
@Suite struct BackgroundRelaunchResetGateTests {
    private final class Calls: Sendable {
        private let box = Mutex(0)
        func increment() { box.withLock { $0 += 1 } }
        var count: Int { box.withLock { $0 } }
    }

    private struct Marker {
        let directory: URL
        let url: URL

        init() {
            directory = FileManager.default.temporaryDirectory
                .appending(path: "b897-\(UUID().uuidString)", directoryHint: .isDirectory)
            url = directory.appending(path: "reset-marker.json")
        }

        func write(_ state: AppResetPersistedState, installID: String) throws {
            try FileAppResetStateStore(fileURL: url, installID: installID).save(state)
        }

        func owned(installID: String) -> AppResetLoadGate.OwnedMarker {
            do {
                return .state(try FileAppResetStateStore(fileURL: url, installID: installID).load())
            } catch {
                return .unreadable
            }
        }

        func remove() { try? FileManager.default.removeItem(at: directory) }
    }

    private static let running = AppResetPersistedState(
        isRunning: true, lastCompletedStep: .disableCloudSync, scope: .ownLocal
    )

    /// Kontrollprobe: Die Prozess-Sperre allein trägt im frischen Prozess nicht.
    @Test func freshProcessGateIsOpenDespiteRunningMarker() throws {
        let marker = Marker()
        defer { marker.remove() }
        try marker.write(Self.running, installID: "install-a")
        #expect(FileAppResetStateStore.peekFile(at: marker.url) == .running)
        #expect(ActivityQuiesce().mayStart())
    }

    /// Ein Lader, der dem Tor folgt, lässt keinen Container entstehen — das Notlöschen bleibt möglich.
    @Test func loaderFollowingTheGateKeepsEmergencyWipePossible() async throws {
        let marker = Marker()
        defer { marker.remove() }
        try marker.write(Self.running, installID: "install-a")
        let bootstrap = ModelContainerBootstrap()
        let factoryCalls = Calls()

        let decision = await AppResetLoadGate.decision(
            peek: FileAppResetStateStore.peekFile(at: marker.url)
        ) { marker.owned(installID: "install-a") }
        #expect(decision == .closed(.running))
        if decision == .open {
            _ = try await bootstrap.load {
                factoryCalls.increment()
                return try ModelContainerFactory.makeInMemoryContainer()
            }
        }

        #expect(factoryCalls.count == 0)
        #expect(!bootstrap.hasEverCreatedContainer)
        let claimed: Bool = try await bootstrap.withExclusiveStoreAccess { true }
        #expect(claimed)
    }

    /// Ein Zettel einer fremden Installation sperrt Downloads nicht dauerhaft.
    @Test func foreignMarkerKeepsTheGateOpen() async throws {
        let marker = Marker()
        defer { marker.remove() }
        try marker.write(Self.running, installID: "install-fremd")
        let decision = await AppResetLoadGate.decision(
            peek: FileAppResetStateStore.peekFile(at: marker.url)
        ) { marker.owned(installID: "install-a") }
        #expect(decision == .open)
    }

    /// Ein beschädigter Zettel sperrt fail-closed.
    @Test func corruptMarkerClosesTheGate() async throws {
        let marker = Marker()
        defer { marker.remove() }
        try FileManager.default.createDirectory(at: marker.directory, withIntermediateDirectories: true)
        try Data("{kaputt".utf8).write(to: marker.url)
        let decision = await AppResetLoadGate.decision(
            peek: FileAppResetStateStore.peekFile(at: marker.url)
        ) { marker.owned(installID: "install-a") }
        #expect(decision == .closed(.unreadable))
    }
}

import CoreData
import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-871: Probe, Löscher und Policy gegen echte Zwei-Configuration-Stores — alles im
/// Temp-Ordner, nie auf Produktionspfaden.
@Suite(.serialized)
struct LocalStoreRecoveryTests {

    // MARK: Hilfen

    private struct Sandbox {
        let root: URL
        var syncedURL: URL { root.appending(path: "synced.store") }
        var localURL: URL { root.appending(path: "local.store") }

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appending(path: "b871-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        func remove() { try? FileManager.default.removeItem(at: root) }

        func makeFullContainer() throws -> ModelContainer {
            let synced = ModelContainerFactory.makeSyncedConfiguration(syncEnabled: false, url: syncedURL)
            let local = ModelContainerFactory.makeLocalConfiguration(url: localURL)
            return try ModelContainer(
                for: ModelContainerFactory.fullSchema, configurations: synced, local
            )
        }

        func makeEraser() throws -> LocalStoreEraser {
            try LocalStoreEraser(storeURL: localURL, protectedURLs: [syncedURL])
        }

        /// Legt Source + CachedChannel an und schließt den Container wieder.
        func seed() throws {
            let container = try makeFullContainer()
            let context = ModelContext(container)
            context.insert(Source(kind: .m3uURL, displayName: "Quelle"))
            context.insert(CachedChannel(streamID: "1", name: "Kanal"))
            try context.save()
        }

        func corruptLocalStore() throws {
            try Data("das ist keine sqlite-datei".utf8).write(to: localURL)
            for suffix in ["-wal", "-shm"] {
                try? FileManager.default.removeItem(
                    at: URL(filePath: localURL.path(percentEncoded: false) + suffix)
                )
            }
        }

        /// Die Bytes erst, wenn der Store zur Ruhe gekommen ist: Der Container aus `seed()` gibt
        /// seine Dateien nicht im selben Augenblick frei, in dem er aus dem Scope fällt — ein
        /// nachlaufender WAL-Abgleich änderte sonst `synced.*` zwischen Vorher- und Nachher-Bild
        /// (einmal beobachtet). Zwei gleiche Lesungen im Abstand von 100 ms, höchstens 3 s.
        func quiescentSyncedBytes() throws -> [String: Data] {
            var previous = try syncedBytes()
            for _ in 0..<30 {
                Thread.sleep(forTimeInterval: 0.1)
                let current = try syncedBytes()
                if current == previous { return current }
                previous = current
            }
            return previous
        }

        func syncedBytes() throws -> [String: Data] {
            var result: [String: Data] = [:]
            let names = try FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))
            for name in names where name.hasPrefix("synced.") {
                result[name] = try Data(contentsOf: root.appending(path: name))
            }
            return result
        }
    }

    private func sandbox() throws -> Sandbox { try Sandbox() }

    // MARK: Gate A

    @Test func gateA_probeOpensLocalStoreOfRealTwoConfigurationStore() throws {
        let box = try sandbox()
        defer { box.remove() }
        try box.seed()

        let probe = ModelContainerFactory.probeLocalStore(
            configuration: ModelContainerFactory.makeLocalConfiguration(url: box.localURL)
        )
        #expect(probe == .opens)
    }

    // MARK: Gate B

    @Test func gateB_garbageLocalStoreFailsContainerStartAndProbe() throws {
        let box = try sandbox()
        defer { box.remove() }
        try box.seed()
        try box.corruptLocalStore()

        var startError: NSError?
        do { _ = try box.makeFullContainer() } catch { startError = error as NSError }
        let error = try #require(startError)
        // Gemessen (Gate B): SwiftDataError, Code 1 (loadIssueModelContainer), kein Untercode.

        let probe = ModelContainerFactory.probeLocalStore(
            configuration: ModelContainerFactory.makeLocalConfiguration(url: box.localURL)
        )
        guard case .fails = probe else {
            Issue.record("Probe meldet \(probe), erwartet .fails")
            return
        }

        let failure = StoreLoadFailure.classify(error: error, probe: probe)
        #expect(failure.blame == .local)
        #expect(failure.code == error.code)
    }

    @Test func gateB_destroyPersistentStoreOnGarbage() throws {
        let box = try sandbox()
        defer { box.remove() }
        try box.seed()
        try box.corruptLocalStore()

        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: NSManagedObjectModel())
        // Gemessen (Gate B): destroyPersistentStore wirft auf der Müll-Datei nicht, lässt die
        // Datei aber stehen — deshalb räumt der Eraser danach selbst auf.
        try coordinator.destroyPersistentStore(at: box.localURL, type: .sqlite, options: nil)

        // Der Eraser muss die Nachbedingung auch auf dem Müll-Zustand erreichen.
        try box.corruptLocalStore()
        let eraser = try box.makeEraser()
        try eraser.erase()
        #expect(eraser.remainingCount() == 0)
    }

    // MARK: Schutz

    @Test func eraseLeavesSyncedStoreByteIdenticalAndFullContainerOpensAgain() throws {
        let box = try sandbox()
        defer { box.remove() }
        try box.seed()
        let before = try box.quiescentSyncedBytes()
        #expect(!before.isEmpty)
        try box.corruptLocalStore()

        try box.makeEraser().erase()

        #expect(try box.syncedBytes() == before)
        let container = try box.makeFullContainer()
        let context = ModelContext(container)
        #expect(try context.fetchCount(FetchDescriptor<Source>()) == 1)
        #expect(try context.fetchCount(FetchDescriptor<CachedChannel>()) == 0)
    }

    @Test func eraserInitRejectsOverlapWithProtectedURL() throws {
        let box = try sandbox()
        defer { box.remove() }
        #expect(throws: LocalStoreEraserError.targetOverlapsProtected) {
            try LocalStoreEraser(storeURL: box.localURL, protectedURLs: [box.localURL])
        }
        // Geschützter Ordner über dem Ziel.
        #expect(throws: LocalStoreEraserError.targetOverlapsProtected) {
            try LocalStoreEraser(storeURL: box.localURL, protectedURLs: [box.root])
        }
    }

    @Test func eraserInitRejectsOverlapViaSymlink() throws {
        let box = try sandbox()
        defer { box.remove() }
        try Data("geschuetzt".utf8).write(to: box.syncedURL)
        let linkDirectory = box.root.appending(path: "link", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(
            at: linkDirectory, withDestinationURL: box.root
        )
        // Ziel über den Link, Schutz über den echten Pfad: derselbe Ort.
        let viaLink = linkDirectory.appending(path: "synced.store")
        #expect(throws: LocalStoreEraserError.targetOverlapsProtected) {
            try LocalStoreEraser(storeURL: viaLink, protectedURLs: [box.syncedURL])
        }
        // Hauptdatei selbst als Symlink auf den geschützten Store.
        let linkedLocal = box.root.appending(path: "linked.store")
        try FileManager.default.createSymbolicLink(at: linkedLocal, withDestinationURL: box.syncedURL)
        #expect(throws: LocalStoreEraserError.targetOverlapsProtected) {
            try LocalStoreEraser(storeURL: linkedLocal, protectedURLs: [box.syncedURL])
        }
    }

    /// Jede Nebendatei des geschützten Stores ist selbst geschützt — auch als
    /// „Hauptdatei" eines Löschers und auch über einen Symlink-Ordner.
    @Test(arguments: ["-wal", "-shm"])
    func eraserInitRejectsProtectedSideFileAsTarget(suffix: String) throws {
        let box = try sandbox()
        defer { box.remove() }
        let sideFile = URL(filePath: box.syncedURL.path(percentEncoded: false) + suffix)
        try Data("geschuetzt".utf8).write(to: sideFile)
        #expect(throws: LocalStoreEraserError.targetOverlapsProtected) {
            try LocalStoreEraser(storeURL: sideFile, protectedURLs: [box.syncedURL])
        }
        let linkDirectory = box.root.appending(path: "link", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: linkDirectory, withDestinationURL: box.root)
        let viaLink = linkDirectory.appending(path: "synced.store" + suffix)
        #expect(throws: LocalStoreEraserError.targetOverlapsProtected) {
            try LocalStoreEraser(storeURL: viaLink, protectedURLs: [box.syncedURL])
        }
        #expect(try Data(contentsOf: sideFile) == Data("geschuetzt".utf8))
    }

    @Test func eraserInitRejectsTargetInsideProtectedSupportDirectory() throws {
        let box = try sandbox()
        defer { box.remove() }
        let support = box.root.appending(path: ".synced_SUPPORT", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        #expect(throws: LocalStoreEraserError.targetOverlapsProtected) {
            try LocalStoreEraser(
                storeURL: support.appending(path: "local.store"), protectedURLs: [box.syncedURL]
            )
        }
    }

    /// Ein Rechtefehler ist kein „gibt es nicht". Der Löscher darf dann weder
    /// Erfolg melden noch eine leere Nachbedingung behaupten.
    @Test func unreadableTargetIsNotTreatedAsDeleted() throws {
        let box = try sandbox()
        defer { box.remove() }
        let locked = box.root.appending(path: "locked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        let store = locked.appending(path: "local.store")
        try Data("inhalt".utf8).write(to: store)
        let eraser = try LocalStoreEraser(storeURL: store, protectedURLs: [box.syncedURL])
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: locked.path
            )
        }

        #expect(eraser.remainingCount() > 0)
        #expect(throws: (any Error).self) { try eraser.erase() }

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
        #expect(FileManager.default.fileExists(atPath: store.path))
    }

    // MARK: Idempotenz

    @Test func eraseIsIdempotentAfterHalfDeletedState() throws {
        let box = try sandbox()
        defer { box.remove() }
        let wal = URL(filePath: box.localURL.path(percentEncoded: false) + "-wal")
        try Data("rest".utf8).write(to: wal)
        let eraser = try box.makeEraser()
        #expect(eraser.remainingCount() == 1)

        try eraser.erase()
        #expect(eraser.remainingCount() == 0)
        // Zweiter Lauf auf leerem Zustand.
        try eraser.erase()
        #expect(eraser.remainingCount() == 0)
    }

    @Test func eraseRemovesSupportDirectory() throws {
        let box = try sandbox()
        defer { box.remove() }
        let support = box.root.appending(path: ".local_SUPPORT", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: support.appending(path: "datei"))
        let eraser = try box.makeEraser()
        #expect(eraser.remainingCount() == 1)
        try eraser.erase()
        #expect(eraser.remainingCount() == 0)
    }

    // MARK: Policy

    @Test(arguments: [
        // (blame, retries, reliable, erwartet)
        (StoreLoadBlame.local, 0, true, false),
        (.local, 1, true, true),
        (.local, 3, true, true),
        (.notLocal, 1, true, false),
        (.unknown, 1, true, false),
        (.notLocal, 0, false, false),
        (.notLocal, 1, false, true),
        (.unknown, 1, false, true),
        (.local, 1, false, true)
    ])
    func policyTable(blame: StoreLoadBlame, retries: Int, reliable: Bool, expected: Bool) {
        #expect(
            StoreRecoveryPolicy.offersRebuild(
                blame: blame, failedRetries: retries, probeReliable: reliable
            ) == expected
        )
    }

    /// Eine Fehlerdomäne mit Pfad oder Geheimnis kommt nur als fester Wert durch.
    @Test func classifyReducesFreeTextDomainToFixedCategory() {
        let error = NSError(domain: "/private/var/mobile/token=geheim", code: 3)
        let failure = StoreLoadFailure.classify(error: error, probe: .fails(code: 3))
        #expect(failure.domain == .other)
        #expect(failure.domain.rawValue == "other")
        #expect(StoreErrorDomain(NSCocoaErrorDomain) == .cocoa)
        #expect(StoreErrorDomain("SwiftData.SwiftDataError") == .swiftData)
    }

    @Test func classifyMapsProbeToBlame() {
        let error = NSError(domain: "Test", code: 7)
        #expect(StoreLoadFailure.classify(error: error, probe: .opens).blame == .notLocal)
        #expect(StoreLoadFailure.classify(error: error, probe: .fails(code: 1)).blame == .local)
        #expect(StoreLoadFailure.classify(error: error, probe: .unknown).blame == .unknown)
    }
}

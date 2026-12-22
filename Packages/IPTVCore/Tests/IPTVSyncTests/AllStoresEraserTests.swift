import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-886: Der Alles-Löscher gegen echte Dateien im Temp-Ordner — nie auf Produktionspfaden
/// (`forProductionStores` wird nur gebaut, nie ausgeführt).
@Suite(.serialized)
struct AllStoresEraserTests {

    private struct Sandbox {
        let root: URL
        var syncedURL: URL { root.appending(path: "synced.store") }
        var localURL: URL { root.appending(path: "local.store") }
        var markerURL: URL { root.appending(path: "state.json") }
        var cursorURL: URL { root.appending(path: "sync-cursor.json") }

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appending(path: "b886-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        func remove() { try? FileManager.default.removeItem(at: root) }

        func makeEraser() throws -> AllStoresEraser {
            try AllStoresEraser(
                storeURLs: [localURL, syncedURL], protectedURLs: [markerURL, cursorURL]
            )
        }

        /// Beide Familien samt Müll, dazu Marker und Cursor.
        func writeGarbageFamilies() throws {
            for store in [localURL, syncedURL] {
                try Data("müll".utf8).write(to: store)
                for suffix in ["-wal", "-shm"] {
                    try Data("rest".utf8).write(to: URL(filePath: store.path(percentEncoded: false) + suffix))
                }
                let base = store.deletingPathExtension().lastPathComponent
                let support = root.appending(path: ".\(base)_SUPPORT", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
                try Data("x".utf8).write(to: support.appending(path: "datei"))
            }
            try Data("marker".utf8).write(to: markerURL)
            try Data("cursor".utf8).write(to: cursorURL)
        }

        func makeFullContainer() throws -> ModelContainer {
            let synced = ModelContainerFactory.makeSyncedConfiguration(syncEnabled: false, url: syncedURL)
            let local = ModelContainerFactory.makeLocalConfiguration(url: localURL)
            return try ModelContainer(
                for: ModelContainerFactory.fullSchema, configurations: synced, local
            )
        }
    }

    @Test func erasesBothFamiliesAndKeepsMarkerAndCursor() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.writeGarbageFamilies()
        let eraser = try box.makeEraser()
        #expect(eraser.remainingCount() == 8)

        try eraser.erase()

        #expect(eraser.remainingCount() == 0)
        #expect(try Data(contentsOf: box.markerURL) == Data("marker".utf8))
        #expect(try Data(contentsOf: box.cursorURL) == Data("cursor".utf8))
        // Zweiter Lauf auf leerem Zustand.
        try eraser.erase()
    }

    @Test func finishesAHalfDeletedState() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try Data("rest".utf8).write(to: URL(filePath: box.syncedURL.path(percentEncoded: false) + "-wal"))
        let eraser = try box.makeEraser()
        #expect(eraser.remainingCount() == 1)
        try eraser.erase()
        #expect(eraser.remainingCount() == 0)
    }

    @Test(arguments: ["local.store", "synced.store"])
    func erasesRealStoresAndAFreshContainerOpensAtTheSamePaths(corrupt: String) throws {
        let box = try Sandbox()
        defer { box.remove() }
        do {
            let container = try box.makeFullContainer()
            let context = ModelContext(container)
            context.insert(Source(kind: .m3uURL, displayName: "Quelle"))
            context.insert(CachedChannel(streamID: "1", name: "Kanal"))
            try context.save()
        }
        let broken = box.root.appending(path: corrupt)
        try Data("das ist keine sqlite-datei".utf8).write(to: broken)
        for suffix in ["-wal", "-shm"] {
            try? FileManager.default.removeItem(at: URL(filePath: broken.path(percentEncoded: false) + suffix))
        }
        #expect(throws: (any Error).self) { try box.makeFullContainer() }

        try box.makeEraser().erase()

        let fresh = try box.makeFullContainer()
        let context = ModelContext(fresh)
        #expect(try context.fetchCount(FetchDescriptor<Source>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<CachedChannel>()) == 0)
    }

    @Test func aStuckFamilyDoesNotKeepTheOtherOneAlive() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let locked = box.root.appending(path: "locked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        let stuck = locked.appending(path: "local.store")
        try Data("inhalt".utf8).write(to: stuck)
        try Data("müll".utf8).write(to: box.syncedURL)
        let eraser = try AllStoresEraser(storeURLs: [stuck, box.syncedURL], protectedURLs: [box.markerURL])
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
        }

        #expect(throws: (any Error).self) { try eraser.erase() }
        #expect(eraser.remainingCount() > 0)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
        #expect(!FileManager.default.fileExists(atPath: box.syncedURL.path))
        #expect(FileManager.default.fileExists(atPath: stuck.path))
    }

    // MARK: Schutz

    @Test func rejectsEveryOverlapWithProtectedFamilies() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try Data("geschuetzt".utf8).write(to: box.markerURL)
        let support = box.root.appending(path: ".state_SUPPORT", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let sideFile = URL(filePath: box.syncedURL.path(percentEncoded: false) + "-wal")

        let overlaps: [(stores: [URL], protected: [URL])] = [
            ([box.localURL, box.syncedURL], [box.syncedURL]),
            ([box.localURL, box.syncedURL], [box.root]),
            ([box.localURL, sideFile], [box.syncedURL]),
            ([box.localURL, support.appending(path: "synced.store")], [box.markerURL])
        ]
        for entry in overlaps {
            #expect(throws: LocalStoreEraserError.targetOverlapsProtected) {
                try AllStoresEraser(storeURLs: entry.stores, protectedURLs: entry.protected)
            }
        }
    }

    @Test func rejectsOverlapViaSymlink() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try Data("geschuetzt".utf8).write(to: box.markerURL)
        let linkDirectory = box.root.appending(path: "link", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: linkDirectory, withDestinationURL: box.root)
        // Ziel über den Link, Schutz über den echten Pfad: derselbe Ort.
        #expect(throws: LocalStoreEraserError.targetOverlapsProtected) {
            try AllStoresEraser(
                storeURLs: [linkDirectory.appending(path: "state.json")], protectedURLs: [box.markerURL]
            )
        }
        // Hauptdatei selbst als Symlink auf die geschützte Datei.
        let linked = box.root.appending(path: "linked.store")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: box.markerURL)
        #expect(throws: LocalStoreEraserError.targetOverlapsProtected) {
            try AllStoresEraser(storeURLs: [linked], protectedURLs: [box.markerURL])
        }
    }

    // MARK: Produktion

    @Test func productionFactoryAcceptsUnrelatedProtectedFilesAndRejectsTheStoresThemselves() throws {
        let unrelated = FileManager.default.temporaryDirectory
            .appending(path: "b886-\(UUID().uuidString)/state.json")
        _ = try AllStoresEraser.forProductionStores(protecting: [unrelated])
        let localURL = ModelContainerFactory.makeLocalConfiguration().url
        let syncedURL = ModelContainerFactory.makeSyncedConfiguration(syncEnabled: false).url
        #expect(throws: LocalStoreEraserError.targetOverlapsProtected) {
            try AllStoresEraser.forProductionStores(protecting: [localURL])
        }
        #expect(throws: LocalStoreEraserError.targetOverlapsProtected) {
            try AllStoresEraser.forProductionStores(protecting: [syncedURL])
        }
    }
}

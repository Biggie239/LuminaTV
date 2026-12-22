import Foundation
import IPTVModels
import SwiftData
import Synchronization
import Testing
@testable import IPTVSync

private extension ChannelCacheRepository {
    /// Läuft die Arbeit dieses Aktors gerade auf dem Bedien-Thread?
    func runsOnMainThread() -> Bool { Thread.isMainThread }
}

private extension CatalogSearcher {
    func runsOnMainThread() -> Bool { Thread.isMainThread }
}

/// B-972: Katalog-Lesungen einer Ansicht laufen nie auf dem Hauptthread.
@MainActor
@Suite struct CatalogBackgroundReadTests {
    private func callerIsMain() -> Bool { Thread.isMainThread }

    @Test func derLeserLaeuftAbseitsDesHauptthreads() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        #expect(callerIsMain(), "Voraussetzung: Der Aufrufer ist die Oberfläche")
        for _ in 0..<20 {
            let onMain = try await CatalogBackgroundRead.cache(container) { await $0.runsOnMainThread() }
            #expect(!onMain)
        }
    }

    @Test func derSucherLaeuftAbseitsDesHauptthreads() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let searcher = Task { await CatalogSearcher.makeBackground(modelContainer: container) }
        for _ in 0..<20 {
            let onMain = try await CatalogBackgroundRead.detached { await searcher.value.runsOnMainThread() }
            #expect(!onMain)
        }
    }

    @Test func einAbbruchDesAufrufersErreichtDieLesung() async {
        let (started, continuation) = AsyncStream.makeStream(of: Void.self)
        let caller = Task {
            try await CatalogBackgroundRead.detached {
                continuation.yield()
                try await Task.sleep(for: .seconds(30))
                return true
            }
        }
        for await _ in started { break }
        caller.cancel()
        await #expect(throws: CancellationError.self) { try await caller.value }
    }

    /// Raster geöffnet und sofort verlassen: Die Seite kommt trotzdem an, sonst bliebe die Liste leer.
    @Test func eineSeitenlesungUeberstehtDenAbbruchDesAufrufers() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let (started, continuation) = AsyncStream.makeStream(of: Void.self)
        let (released, release) = AsyncStream.makeStream(of: Void.self)
        let caller = Task {
            try await CatalogBackgroundRead.cache(container) { _ in
                continuation.yield()
                for await _ in released { break }
                return Task.isCancelled ? "abgebrochen" : "Seite"
            }
        }
        for await _ in started { break }
        caller.cancel()
        release.yield()
        #expect(try await caller.value == "Seite")
    }

    @Test func fehlerKommenBeimAufruferAn() async {
        struct Boom: Error {}
        await #expect(throws: Boom.self) { try await CatalogBackgroundRead.detached { throw Boom() } }
    }
}

/// B-972: Der Sitzungsspeicher liefert nie einen Stand aus einem geänderten Katalog.
@Suite struct CatalogDerivedStoreTests {
    private typealias Store = CatalogDerivedStore<Int>

    private func key(_ source: UUID, group: String? = "DE") -> Store.Key {
        Store.Key(sourceID: source, kind: .vod, groupTitle: group)
    }

    @Test func einRuhigerKatalogLiefertDenGemerktenWert() async {
        let store = Store(); let source = UUID()
        #expect(await store.value(for: key(source)) { 1 } == 1)
        #expect(await store.value(for: key(source)) { 2 } == 1)
    }

    @Test func jederTeilDesSchluesselsTrennt() async {
        let store = Store(); let source = UUID()
        _ = await store.value(for: key(source)) { 1 }
        #expect(await store.value(for: key(source, group: "EN")) { 2 } == 2)
        #expect(await store.value(for: key(source, group: nil)) { 3 } == 3)
        #expect(await store.value(for: key(UUID())) { 5 } == 5)
        let series = Store.Key(sourceID: source, kind: .series, groupTitle: "DE")
        #expect(await store.value(for: series) { 6 } == 6)
    }

    @Test func einKatalogschreiberMachtDenWertUngueltig() async throws {
        let store = Store(); let source = UUID()
        _ = await store.value(for: key(source)) { 1 }
        try await SourceWriteGate.withExclusiveAccess(sourceID: source) {}
        #expect(await store.value(for: key(source)) { 2 } == 2)
    }

    /// Ein langer Programm-Import hält das Tor, ändert aber keinen Titel: Die Leiste wartet nicht auf ihn.
    @Test func waehrendEinesSchreibersEntstehtDerWertOhneGemerktZuWerden() async throws {
        let store = Store(); let source = UUID()
        _ = await store.value(for: key(source)) { 1 }
        try await SourceWriteGate.withExclusiveAccess(sourceID: source) {
            #expect(await store.value(for: key(source)) { 2 } == 2)
        }
        #expect(await store.value(for: key(source)) { 3 } == 3)
    }

    /// Ein Wert aus zwei Katalogständen kommt nie zurück; der Aufbau beginnt von vorn.
    @Test(arguments: [true, false]) func einSchreiberWaehrendDesBausErzwingtEinenNeuenAufbau(firstSucceeds: Bool) async {
        let store = Store(); let source = UUID()
        let written = Flag()
        let first = await store.value(for: key(source)) {
            guard !written.isSet else { return 2 }
            try? await SourceWriteGate.withExclusiveAccess(sourceID: source) { written.set() }
            return firstSucceeds ? 1 : nil
        }
        #expect(first == 2)
        #expect(await store.value(for: key(source)) { 3 } == 2, "gemerkt ist nur der neue Stand")
    }

    @Test func einNichtMehrGewuenschterLaufEndet() async {
        let store = Store(); let source = UUID()
        let built = Flag()
        let value = await store.value(for: key(source), isWanted: { !built.isSet }, build: {
            built.set()
            try? await SourceWriteGate.withExclusiveAccess(sourceID: source) {}
            return 1
        })
        #expect(value == nil)
    }

    @Test func einUnvollstaendigerBauWirdNieGemerkt() async {
        let store = Store(); let source = UUID()
        #expect(await store.value(for: key(source)) { nil } == nil)
        #expect(await store.value(for: key(source)) { 2 } == 2)
    }

    @Test func derDeckelVerdraengtDenAmLaengstenUngenutzten() async {
        let store = Store(limit: 2); let source = UUID()
        _ = await store.value(for: key(source, group: "A")) { 1 }
        _ = await store.value(for: key(source, group: "B")) { 2 }
        _ = await store.value(for: key(source, group: "A")) { 9 }
        _ = await store.value(for: key(source, group: "C")) { 3 }
        #expect(await store.value(for: key(source, group: "A")) { 9 } == 1)
        #expect(await store.value(for: key(source, group: "B")) { 9 } == 9)
    }
}

private final class Flag: Sendable {
    private let state = Atomic(false)
    var isSet: Bool { state.load(ordering: .acquiring) }
    func set() { state.store(true, ordering: .releasing) }
}

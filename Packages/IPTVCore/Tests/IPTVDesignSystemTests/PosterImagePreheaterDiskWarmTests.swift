import CoreGraphics
import Foundation
import Testing
@testable import IPTVDesignSystem

/// `warmDisk(url:)`: das Gegenbild nur auf die Platte (B-898 R3b, Plan 3.5, Fassung 2 Punkt 3 und 4).
@Suite struct PosterImagePreheaterDiskWarmTests {
    private static let validPNG = PosterImagePreheaterTests.validPNG

    private func makeStore() throws -> PosterDiskStore {
        let root = URL.temporaryDirectory.appending(path: "preheater-warm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return PosterDiskStore(root: root)
    }

    private func makeURL(_ name: String) throws -> URL {
        try #require(URL(string: "https://example.com/\(name)-\(UUID()).png"))
    }

    /// Zweiter Aufruf: kein Netzabruf, kein Eintrag im Bildspeicher; danach liest `prefetch` von der Platte,
    /// ohne dass der Byte-Lader ein zweites Mal läuft.
    @MainActor
    @Test func warmsOnceAndTheNextPrefetchReadsFromDiskWithoutNetwork() async throws {
        let store = try makeStore()
        let url = try makeURL("warm")
        let counter = ByteLoadCounter(data: Self.validPNG)
        let preheater = PosterImagePreheater(byteLoader: { try await counter.load($0) }, diskStore: store)

        #expect(await preheater.warmDisk(url: url) == .stored)
        #expect(await counter.count == 1)
        #expect(await store.data(for: url) == Self.validPNG)
        #expect(preheater.isWarmedOnDisk(url))
        // Nichts im Arbeitsspeicher: Das Budget bleibt unberührt.
        #expect(PosterImageCache.shared.image(for: url, minimumPixelSize: 1) == nil)

        #expect(await preheater.warmDisk(url: url) == .alreadyOnDisk)
        #expect(await counter.count == 1)
        #expect(PosterImageCache.shared.image(for: url, minimumPixelSize: 1) == nil)

        // Das Drehen: `prefetch` kommt von der Platte, der Zähler bleibt bei eins.
        #expect(await preheater.prefetch(url: url, requiredPixelSize: 200) == .loaded(fromDisk: true))
        #expect(await counter.count == 1)
    }

    /// Unlesbare Bytes kommen nie auf die Platte; der Merker ist wie bei `prefetch` gesetzt.
    @MainActor
    @Test func unreadableBytesAreNeverStoredAndSetTheFailureMemo() async throws {
        let store = try makeStore()
        let url = try makeURL("kaputt")
        let counter = ByteLoadCounter(data: Data("Fehlerseite".utf8))
        let preheater = PosterImagePreheater(byteLoader: { try await counter.load($0) }, diskStore: store)

        #expect(await preheater.warmDisk(url: url) == .terminalFailure(.definitive))
        #expect(await store.data(for: url) == nil)
        #expect(!preheater.isWarmedOnDisk(url))
        // Der Merker wirkt: kein zweiter Abruf, auch nicht über `prefetch`.
        #expect(await preheater.warmDisk(url: url) == .terminalFailure(.definitive))
        #expect(await preheater.prefetch(url: url, requiredPixelSize: 200) == .terminalFailure(.definitive))
        #expect(await counter.count == 1)
    }

    /// Ein beschädigter Plattentreffer wird verworfen und aus dem Netz ersetzt — ohne Fehlermerker.
    @MainActor
    @Test func aCorruptDiskHitIsReplacedFromTheNetwork() async throws {
        let store = try makeStore()
        let url = try makeURL("beschaedigt")
        await store.store(Data("kein Bild".utf8), for: url)
        let counter = ByteLoadCounter(data: Self.validPNG)
        let preheater = PosterImagePreheater(byteLoader: { try await counter.load($0) }, diskStore: store)

        #expect(await preheater.warmDisk(url: url) == .stored)
        #expect(await counter.count == 1)
        #expect(await store.data(for: url) == Self.validPNG)
    }

    /// Eine abgebrochene Aufgabe lädt nichts und legt nichts ab.
    @MainActor
    @Test func aCancelledWarmupLoadsAndStoresNothing() async throws {
        let store = try makeStore()
        let url = try makeURL("abgebrochen")
        let counter = ByteLoadCounter(data: Self.validPNG)
        let preheater = PosterImagePreheater(byteLoader: { try await counter.load($0) }, diskStore: store)

        let task = Task { @MainActor in await preheater.warmDisk(url: url) }
        task.cancel()

        #expect(await task.value == .cancelled)
        #expect(await counter.count == 0)
        #expect(await store.data(for: url) == nil)
        #expect(!preheater.isWarmedOnDisk(url))
    }

    /// Ohne Bytes (offline, Frist) ist der Fehlschlag `transient`, und es liegt nichts auf der Platte.
    @MainActor
    @Test func aNetworkFailureIsTransientAndStoresNothing() async throws {
        let store = try makeStore()
        let url = try makeURL("offline")
        let counter = ByteLoadCounter(error: URLError(.notConnectedToInternet))
        let preheater = PosterImagePreheater(byteLoader: { try await counter.load($0) }, diskStore: store)

        #expect(await preheater.warmDisk(url: url) == .terminalFailure(.transient))
        #expect(await store.data(for: url) == nil)
        #expect(!preheater.isWarmedOnDisk(url))
    }

    /// Lokale Datei-Adressen (Downloads) bekommen keine zweite Kopie auf der Platte.
    @MainActor
    @Test func localFileAddressesAreLeftAlone() async throws {
        let store = try makeStore()
        let datei = URL.temporaryDirectory.appending(path: "warm-\(UUID().uuidString).png")
        try Self.validPNG.write(to: datei)
        let counter = ByteLoadCounter(data: Self.validPNG)
        let preheater = PosterImagePreheater(byteLoader: { try await counter.load($0) }, diskStore: store)

        #expect(await preheater.warmDisk(url: datei) == .notApplicable)
        #expect(await counter.count == 0)
        #expect(await store.data(for: datei) == nil)
    }

    /// Ohne Plattenspeicher gibt es nichts zu wärmen.
    @MainActor
    @Test func withoutADiskStoreNothingHappens() async throws {
        let url = try makeURL("ohneplatte")
        let counter = ByteLoadCounter(data: Self.validPNG)
        let preheater = PosterImagePreheater(byteLoader: { try await counter.load($0) })

        #expect(await preheater.warmDisk(url: url) == .notApplicable)
        #expect(await counter.count == 0)
    }

    // MARK: Unbeschreibbarer Cache, Schreibausgang und Abbruch

    /// **Nicht beschreibbarer Cache:** Die Platte nimmt nichts an (das Verzeichnis lässt sich nicht anlegen). `warmDisk`
    /// meldet `.notStored`, setzt keinen Warm-Merker und keinen Fehlermerker; der Abruf wurde gezählt.
    @MainActor
    @Test func anUnwritableCacheIsNeverReportedAsWarm() async throws {
        // Ein gewöhnliches Datei als „Verzeichnis“: Anlegen scheitert.
        let blocker = URL.temporaryDirectory.appending(path: "warm-blocker-\(UUID().uuidString)")
        try Data("x".utf8).write(to: blocker)
        let store = PosterDiskStore(root: blocker.appending(path: "cache"))
        let url = try makeURL("unbeschreibbar")
        let counter = ByteLoadCounter(data: Self.validPNG)
        let preheater = PosterImagePreheater(byteLoader: { try await counter.load($0) }, diskStore: store)

        #expect(await preheater.warmDisk(url: url) == .notStored)
        #expect(await counter.count == 1)
        #expect(!preheater.isWarmedOnDisk(url))
        // Kein Fehlermerker: Die Adresse selbst taugt, ein sichtbarer Abruf läuft.
        #expect(await preheater.prefetch(url: url, requiredPixelSize: 200) == .loaded(fromDisk: false))
    }

    /// Die Schreibtür unterscheidet die drei Ausgänge.
    @Test func theWriteDoorReportsItsOutcome() async throws {
        let store = try makeStore()
        let url = try makeURL("tuer")
        #expect(await store.store(Data(), for: url) == .notWritten)
        #expect(await store.store(Self.validPNG, for: url) == .written)
        #expect(await store.store(Self.validPNG, for: url) == .alreadyPresent)
    }

    #if DEBUG
    /// **Abbruch mitten in der Probe** (Netzweg): kein Fehlermerker, nichts abgelegt; ein sichtbarer Abruf derselben
    /// Adresse läuft danach durch.
    @MainActor
    @Test func cancellationDuringTheProbeSetsNoFailureMemoAndTheVisibleFetchRuns() async throws {
        let store = try makeStore()
        let url = try makeURL("probe-abbruch")
        let loads = LoadSequence(first: Data("Fehlerseite".utf8), then: Self.validPNG)
        let preheater = PosterImagePreheater(byteLoader: { try await loads.load($0) }, diskStore: store)
        let box = TaskBox()
        preheater.warmProbe = { _ in
            await box.cancel()
            return false
        }

        let task = Task { @MainActor in await preheater.warmDisk(url: url) }
        await box.set(task)

        #expect(await task.value == .cancelled)
        #expect(await store.data(for: url) == nil)
        #expect(!preheater.isWarmedOnDisk(url))
        preheater.warmProbe = nil
        #expect(await preheater.prefetch(url: url, requiredPixelSize: 200) == .loaded(fromDisk: false))
        #expect(await loads.count == 2)
    }

    /// Abbruch mitten in der Probe eines **Plattentreffers**: weder als warm verbucht noch die Datei verworfen.
    @MainActor
    @Test func cancellationDuringTheProbeOfADiskHitIsNeitherWarmNorDestructive() async throws {
        let store = try makeStore()
        let url = try makeURL("treffer-abbruch")
        await store.store(Self.validPNG, for: url)
        let counter = ByteLoadCounter(error: URLError(.notConnectedToInternet))
        let preheater = PosterImagePreheater(byteLoader: { try await counter.load($0) }, diskStore: store)
        let box = TaskBox()
        preheater.warmProbe = { _ in
            await box.cancel()
            return false
        }

        let task = Task { @MainActor in await preheater.warmDisk(url: url) }
        await box.set(task)

        #expect(await task.value == .cancelled)
        #expect(!preheater.isWarmedOnDisk(url))
        #expect(await store.data(for: url) == Self.validPNG)
        #expect(await counter.count == 0)
    }

    /// **Eine späte Probe löscht keine reparierte Datei**: Zwei Läufe lesen dieselbe defekte Datei.
    /// Der erste repariert sie; die späte Probe des zweiten urteilt über die alten Bytes. Die Löschung ist an die
    /// geprüften Bytes gebunden — die reparierte Datei bleibt, der zweite Lauf liest sie erneut und verbucht sie,
    /// ein anschließender `prefetch` braucht kein Netz.
    @MainActor
    @Test func aLateProbeNeverDeletesARepairedDiskHit() async throws {
        let store = try makeStore()
        let url = try makeURL("spaete-probe")
        let defekt = Data("kein Bild".utf8)
        await store.store(defekt, for: url)
        let counter = ByteLoadCounter(data: Self.validPNG)
        let preheater = PosterImagePreheater(byteLoader: { try await counter.load($0) }, diskStore: store)
        let hold = FirstProbeHold(defective: defekt)
        preheater.warmProbe = { data in await hold.verdict(data) }

        let late = Task { @MainActor in await preheater.warmDisk(url: url) }
        await hold.waitUntilParked()

        #expect(await preheater.warmDisk(url: url) == .stored)
        await hold.release()

        #expect(await late.value == .alreadyOnDisk)
        #expect(await store.data(for: url) == Self.validPNG)
        #expect(await counter.count == 1)
        preheater.warmProbe = nil
        #expect(await preheater.prefetch(url: url, requiredPixelSize: 200) == .loaded(fromDisk: true))
        #expect(await counter.count == 1)
    }
    #endif
}

#if DEBUG
/// Reicht die laufende Aufgabe an die Probe weiter, damit diese sich mitten im Lauf selbst abbrechen kann.
private actor TaskBox {
    private var task: Task<PosterDiskWarmResult, Never>?
    private var cancelRequested = false

    func set(_ task: Task<PosterDiskWarmResult, Never>) {
        self.task = task
        if cancelRequested { task.cancel() }
    }

    func cancel() {
        cancelRequested = true
        task?.cancel()
    }
}

/// Erster Abruf liefert unbrauchbare Bytes, jeder weitere ein gültiges Bild.
private actor LoadSequence {
    private(set) var count = 0
    private let first: Data
    private let then: Data

    init(first: Data, then: Data) {
        self.first = first
        self.then = then
    }

    func load(_ url: URL) -> Data {
        count += 1
        return count == 1 ? first : then
    }
}

/// Die erste Probe über die defekten Bytes wartet, bis sie freigegeben wird; jede weitere urteilt sofort.
private actor FirstProbeHold {
    private let defective: Data
    private var calls = 0
    private var parked = false
    private var released = false

    init(defective: Data) { self.defective = defective }

    func verdict(_ data: Data) async -> Bool {
        calls += 1
        guard data == defective else { return true }
        if calls == 1 {
            parked = true
            while !released { try? await Task.sleep(for: .milliseconds(10)) }
        }
        return false
    }

    func waitUntilParked() async {
        for _ in 0..<400 where !parked { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func release() { released = true }
}
#endif

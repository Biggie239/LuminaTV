import Foundation
import SwiftData
import SwiftUI
import Synchronization
import UIKit
import Testing
import IPTVModels
@testable import IPTVSync

// Der Prüfstand der gehosteten Sperrordnungs-Tests (Quelltext bewusst eigenständig, ohne `@testable import` der App,
// damit er auch in einem tvOS-Host mitlaufen kann). Die Tests selbst stehen in `ContentLockOrderHostedTests.swift`.
// MARK: - Gerüst

let so6Platform: String = {
    #if os(tvOS)
    "tvOS"
    #else
    "iOS"
    #endif
}()

func so6WriteResult(_ text: String, name: String) {
    guard let directory = ProcessInfo.processInfo.environment["SO6_RESULT_DIR"], !directory.isEmpty else { return }
    try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    try? text.write(toFile: directory + "/" + name + ".txt", atomically: true, encoding: .utf8)
}

/// Das Protokoll: Die Schritte der Kiste (aus ihrer Prüfnaht, innerhalb ihrer Sperre) und die des Schreibers.
final class SO6Log: Sendable {
    private let events = Mutex<[String]>([])
    func add(_ event: String) { events.withLock { $0.append(event) } }
    var all: [String] { events.withLock { $0 } }
    func count(_ event: String) -> Int { events.withLock { $0.filter { $0 == event }.count } }
}

/// Hält einen Faden an, bis die Quittung kam.
final class SO6Latch: Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    func release(times: Int) { for _ in 0..<times { semaphore.signal() } }
    func wait() { semaphore.wait() }
}

final class SO6Flag: Sendable {
    private let value = Mutex(false)
    func set() { value.withLock { $0 = true } }
    var isSet: Bool { value.withLock { $0 } }
    /// `true` genau einmal.
    func takeOnce() -> Bool { value.withLock { if $0 { return false }; $0 = true; return true } }
}

final class SO6Counter: Sendable {
    private let value = Mutex(0)
    func increment() { value.withLock { $0 += 1 } }
    /// Liest und setzt zurück.
    func take() -> Int { value.withLock { let current = $0; $0 = 0; return current } }
    var count: Int { value.withLock { $0 } }
}

/// Zählt, was die lebende `@Query` je zeigt.
final class SO6QuerySink: Sendable {
    private let seen = Mutex<[Int]>([])
    func record(_ count: Int) { seen.withLock { if $0.last != count { $0.append(count) } } }
    var last: Int? { seen.withLock { $0.last } }
}

private struct SO6QueryView: View {
    @Query(sort: \FavoriteChannel.addedAt) private var favorites: [FavoriteChannel]
    let sink: SO6QuerySink

    var body: some View {
        sink.record(favorites.count)
        return Color.clear
    }
}

/// Der Wächter außerhalb des Hauptakteurs: Läuft die Frist ab, kommt das Protokoll in die Ausgabe und der Prozess
/// bricht hart ab — der Absturzbericht trägt die Stapel aller Fäden.
final class SO6Watchdog: Sendable {
    private let done = DispatchSemaphore(value: 0)

    init(label: String, log: SO6Log, seconds: Double = 120) {
        let done = done
        Thread.detachNewThread {
            if done.wait(timeout: .now() + seconds) == .timedOut {
                let text = "SO6 HÄNGT (\(label)) nach \(seconds) s. Protokoll: \(log.all)"
                print(text)
                so6WriteResult(text, name: "haenger-\(so6Platform)-\(label)")
                fatalError(text)
            }
        }
    }

    func disarm() { done.signal() }
}

enum SO6WriterOutcome: Sendable, Equatable {
    case saved
    case refusedByReset
    case notAdmitted
}

/// Der Hintergrund-Schreiber: genau die Reihenfolge aus Plan §29.17.2 (Tor → Lesung → Anmeldung → Reset-Sperre →
/// Speichern → Abmeldung), mit einem Rumpf, der auf die Quittung „Wechsel steht an“ wartet.
extension FavoriteRepository {
    func so6Ping() {}

    // Die Schreibernaht des Prüfstands bündelt die Haken bewusst in einer Signatur.
    // swiftlint:disable:next function_parameter_count
    func so6WriteOrdered(
        sourceID: UUID, streamID: String, box: ContentLockSnapshotBox, log: SO6Log, tag: String,
        latch: SO6Latch, resetGate: ActivityQuiesce?, waitsForPending: Bool
    ) async throws -> SO6WriterOutcome {
        log.add("start:\(tag)")
        return try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: .syncedUserData) {
            log.add("gate:\(tag)")
            // **Prüfstand, nicht Produktion.** Dieser Schreiber blockiert sich im Abschnitt selbst, bis der Hauptakteur
            // „Wechsel steht an“ meldet. Die Produktion blockiert nie auf eine Quittung; ihr Abschnitt dauert nur das
            // Speichern.
            //
            // - *Beobachtet* (Phase A, iOS-Simulator, Torzustand per `state(sourceID:)` abgefragt): Lief der blockierende
            //   Abschnitt unmittelbar in der Fortsetzung nach `acquire`, kam der zweite Schreiber einer ANDEREN Quelle
            //   nicht durch `acquire`, und das Tor blieb bis zum Prozessende unansprechbar; mit einem `await` davor war
            //   alles normal.
            // - *Scheduler-Verhalten* (Deutung, nicht bewiesen): Der blockierte Faden gehörte dem Lauf des Tor-Aktors.
            // - *API-Vertrag* (`SourceWriteGate.withExclusiveAccess`): `work` läuft in der Isolation des Aufrufers
            //   (hier das Repository); über Fäden sagt der Vertrag nichts.
            //
            // `Task.yield()` garantiert weder eine Suspension noch einen Wechsel des Fadens. Es ist hier nur die
            // beobachtete Abhilfe des Prüfstands, kein Teil des Beweises: Die Tests beweisen über Quittungen und
            // würden bei einem Hänger am Wächter scheitern.
            await Task.yield()
            let reading = box.reading
            var outcome = SO6WriterOutcome.notAdmitted
            let section = {
                box.performOrderedMutation(at: reading.revision) {
                    // Quittung: erst wenn der Hauptakteur in `store` steht, wird gespeichert.
                    if waitsForPending { latch.wait() }
                    do {
                        try requireSourceExists(sourceID, in: self.modelContext)
                        self.modelContext.insert(
                            FavoriteChannel(channelStreamID: streamID, sourceID: sourceID, kind: .vod)
                        )
                        try self.modelContext.saveUnlessResetting()
                        log.add("saved:\(tag)")
                        outcome = .saved
                    } catch is ActivityQuiesced {
                        log.add("saveRefused:\(tag)")
                        outcome = .refusedByReset
                    } catch {
                        log.add("saveFailed:\(tag)")
                        outcome = .notAdmitted
                    }
                }
            }
            if let resetGate {
                let epoch = resetGate.epoch
                resetGate.performGuardedWrite(sinceEpoch: epoch) { _ = section() }
            } else {
                _ = section()
            }
            return outcome
        }
    }

    /// Die Quellenlöschung im Kleinen: hält das Tor der Quelle und wechselt (wie `SourceRepository.delete` mit
    /// `await proceed()`) auf den Hauptakteur; danach hält sie das Tor, bis `hold` gesetzt ist.
    func so6DeleteLike(sourceID: UUID, log: SO6Log, hold: SO6Flag) async {
        try? await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: .syncedUserData) {
            log.add("deleteGate")
            await MainActor.run { log.add("proceedOnMain") }
            while !hold.isSet { try? await Task.sleep(for: .milliseconds(2)) }
        }
        log.add("deleteDone")
    }
}

/// Die Handle des dauernd laufenden Katalog-Imports.
final class SO6ImportHandle: Sendable {
    private let stop = Mutex(false)
    private let task: Mutex<Task<Bool, Never>?> = Mutex(nil)

    var stopRequested: Bool { stop.withLock { $0 } }
    func attach(_ task: Task<Bool, Never>) { self.task.withLock { $0 = task } }

    /// Beendet die Schleife nach dem laufenden Import und liefert, ob alles fehlerfrei lief.
    func stopAndFinish() async -> Bool {
        stop.withLock { $0 = true }
        let task = task.withLock { $0 }
        return await task?.value ?? true
    }
}

/// Der Reset-Aktor: ruft `engage` auf einem eigenen Faden (nie auf dem Hauptakteur).
final class SO6EngageHandle: Sendable {
    private let done = Mutex(false)
    func markDone() { done.withLock { $0 = true } }
    func finished() async -> Bool {
        while !done.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(2)) }
        return true
    }
}

struct SO6Authenticator: DeviceOwnerAuthenticating {
    func isDevicePasscodeSet() async -> Bool { true }
    func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
}

extension ParentalControlModel {
    func so6SetUpPIN(_ digits: String) async -> ParentalSetupOutcome {
        guard let pin = ParentalPIN(digits), await beginNewPIN(pin, purpose: .setUp) == .ready else {
            return .notAllowed
        }
        return await confirmNewPIN(pin)
    }
}

@MainActor
final class SO6Rig {
    let directory: URL
    let container: ModelContainer
    let box: ContentLockSnapshotBox
    let log = SO6Log()
    let sink = SO6QuerySink()
    let resetGate = ActivityQuiesce()
    let sourceIDs: [UUID]
    let importBatches = SO6Counter()
    private let window: UIWindow
    private let latch = SO6Latch()
    private let importRelease = SO6Latch()
    private let heldImports = SO6Counter()
    private let watchdog: SO6Watchdog

    init(sourceCount: Int, box: ContentLockSnapshotBox? = nil) throws {
        // **Der Wächter wird vor allem anderen scharf** (vor dem ersten Schreiber) und läuft bis `tearDown`.
        watchdog = SO6Watchdog(label: "rig", log: log)
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("so6-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Wie im Produktivweg: zwei Konfigurationen (synced, local), beide als Datei, ohne CloudKit.
        let synced = ModelConfiguration(
            "synced", schema: ModelContainerFactory.syncedSchema,
            url: directory.appendingPathComponent("synced.store"), cloudKitDatabase: .none
        )
        let local = ModelConfiguration(
            "local", schema: ModelContainerFactory.localSchema,
            url: directory.appendingPathComponent("local.store"), cloudKitDatabase: .none
        )
        container = try ModelContainer(
            for: ModelContainerFactory.fullSchema, configurations: synced, local
        )
        self.box = box ?? ContentLockSnapshotBox(.off)
        var ids: [UUID] = []
        let context = container.mainContext
        for index in 0..<sourceCount {
            let source = Source(kind: .m3uURL, displayName: "SO6-\(index)")
            ids.append(source.id)
            context.insert(source)
        }
        try context.save()
        sourceIDs = ids

        let host = UIHostingController(rootView: SO6QueryView(sink: sink).modelContainer(container))
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "keine Fenster-Szene im Test-Host"
        )
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
        window.rootViewController = host
        window.makeKeyAndVisible()

        let log = log
        let latch = latch
        let importRelease = importRelease
        let heldImports = heldImports
        self.box.installTrace { step in
            switch step {
            case .registered: log.add("registered")
            case .changePending:
                log.add("changePending")
                // Quittung an alle gerade angemeldeten Schreiber: Der Hauptfaden steht jetzt in `store`.
                latch.release(times: log.count("registered") - log.count("unregistered"))
            case .waitEntered: break
            case .unregistered: log.add("unregistered")
            case .published:
                log.add("published")
                // Gehaltene Importdurchläufe laufen erst nach der Veröffentlichung weiter.
                importRelease.release(times: heldImports.take())
            }
        }
    }

    func tearDown() {
        box.installTrace(nil)
        watchdog.disarm()
        window.isHidden = true
        window.rootViewController = nil
        // Das Verzeichnis bleibt bewusst liegen: Container, Schreiber und Import des Tests können noch offene
        // Dateien halten („vnode unlinked while in use“); das Testgerät räumt seine Daten bei der Rückgabe.
    }

    /// Vor dem ersten Schreiber: Die lebende `@Query` hat ihre erste (leere) Ausgabe geliefert.
    func ready() async {
        await waitUntil { self.sink.last == 0 }
    }

    // MARK: Schreiber, Import, Reset

    /// Ein frisches Repository je Tipp; vor dem Einsatz einmal angesprochen, damit sein Kontext steht, bevor ein
    /// anderer Schreiber blockiert (Erzeugung und erster Zugriff sind nicht Teil dessen, was gemessen wird).
    func freshRepository() async -> FavoriteRepository {
        let repository = FavoriteRepository.make(modelContainer: container)
        await repository.so6Ping()
        return repository
    }

    func spawnWriter(
        sourceIndex: Int, tag: String, streamID: String = "so6-title", guardedByReset: Bool = false,
        waitsForPending: Bool = true, repository: FavoriteRepository
    ) -> Task<SO6WriterOutcome, Never> {
        let sourceID = sourceIDs[sourceIndex]
        let box = box, log = log, latch = latch
        let gate: ActivityQuiesce? = guardedByReset ? resetGate : nil
        let quiesce = resetGate
        // Task-lokal an den eigenen Reset-Schalter binden (inheritierend, nicht losgelöst).
        return ActivityQuiesce.$current.withValue(quiesce) {
            Task {
                do {
                    return try await repository.so6WriteOrdered(
                        sourceID: sourceID, streamID: streamID, box: box, log: log, tag: tag,
                        latch: latch, resetGate: gate, waitsForPending: waitsForPending
                    )
                } catch {
                    log.add("writerError:\(tag)")
                    return .notAdmitted
                }
            }
        }
    }

    private func importChannels(_ count: Int) -> [CachedChannelDTO] {
        (0..<count).map { index in
            CachedChannelDTO(
                streamID: "imp-\(index)", name: "Titel \(index)", groupTitle: "Gruppe \(index % 40)", kind: .vod
            )
        }
    }

    /// Ein Importdurchlauf (`replaceChannels`, 3 Stapel), der nach Stapel 1 **angehalten** wird („importHeld“) und
    /// erst nach der Veröffentlichung des Wechsels weiterläuft; danach „importFinished“.
    func startHeldImport(sourceIndex: Int) -> Task<Bool, Never> {
        let sourceID = sourceIDs[sourceIndex]
        let container = container
        let log = log, release = importRelease, held = heldImports
        let channels = importChannels(3_000)
        return Task.detached {
            let repository = ChannelCacheRepository(modelContainer: container)
            let first = SO6Flag()
            do {
                try await repository.replaceChannels(
                    sourceID: sourceID, channels, batchSize: 1_000,
                    onBatch: { _ in
                        guard first.takeOnce() else { return }
                        held.increment()
                        log.add("importHeld")
                        release.wait()
                    }
                )
            } catch {
                log.add("importFailed")
                return false
            }
            log.add("importFinished")
            return true
        }
    }

    /// Ein dauernd laufender Import (nur Last, keine Überlappungsbehauptung).
    func startImport(sourceIndex: Int) -> SO6ImportHandle {
        let handle = SO6ImportHandle()
        let sourceID = sourceIDs[sourceIndex]
        let container = container
        let batches = importBatches
        let channels = importChannels(20_000)
        let task = Task.detached { () -> Bool in
            let repository = ChannelCacheRepository(modelContainer: container)
            while !handle.stopRequested {
                do {
                    try await repository.replaceChannels(
                        sourceID: sourceID, channels, batchSize: 2000,
                        onBatch: { _ in batches.increment() }
                    )
                } catch {
                    return false
                }
            }
            return true
        }
        handle.attach(task)
        return handle
    }

    func startEngage() -> SO6EngageHandle {
        let handle = SO6EngageHandle()
        let gate = resetGate
        let log = log
        Thread.detachNewThread {
            log.add("engage-begun")
            gate.engage()
            log.add("engage-returned")
            handle.markDone()
        }
        return handle
    }

    // MARK: Warten (nur auf Quittungen; die Frist trägt allein der externe Wächter)

    func waitUntil(_ condition: @MainActor () -> Bool) async {
        while !condition() { try? await Task.sleep(for: .milliseconds(2)) }
    }

    func waitRegistered(_ count: Int) async {
        await waitUntil { self.log.count("registered") >= count }
    }

    func waitLog(_ event: String, count: Int) async {
        await waitUntil { self.log.count(event) >= count }
    }

    func waitImportBatches(_ count: Int) async {
        await waitUntil { self.importBatches.count >= count }
    }

    func waitGateWaiting(sourceIndex: Int, count: Int) async {
        let gate = SourceWriteGate.syncedUserData
        while await gate.state(sourceID: sourceIDs[sourceIndex]).waiting < count {
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    func expectQueryCount(_ expected: Int) async {
        await waitUntil { self.sink.last == expected }
    }

    // MARK: Protokoll

    private func index(of event: String, nth: Int) -> Int? {
        let events = log.all
        return events.indices.filter { events[$0] == event }.dropFirst(nth).first
    }

    /// Lauf `run` belegt seinen eigenen Importdurchlauf: importHeld < changePending < published < importFinished.
    func expectImportOverlap(run: Int) {
        let held = index(of: "importHeld", nth: run)
        let pending = index(of: "changePending", nth: run)
        let published = index(of: "published", nth: run)
        let finished = index(of: "importFinished", nth: run)
        guard let held, let pending, let published, let finished else {
            Issue.record("Importüberlappung unvollständig (Lauf \(run)): \(log.all)")
            return
        }
        #expect(held < pending && pending < published && published < finished,
                "Importdurchlauf \(run) überlappt den Wechsel: \(log.all)")
    }

    /// Die Reihenfolge aus dem Protokoll: angemeldet → Wechsel steht an → gespeichert → abgemeldet → veröffentlicht.
    func expectOrdered(sections: Int, saved: Bool = true) {
        let events = log.all
        let registered = events.indices.filter { events[$0] == "registered" }
        let pending = events.indices.filter { events[$0] == "changePending" }
        let writes = events.indices.filter { events[$0].hasPrefix(saved ? "saved:" : "saveRefused:") }
        let unregistered = events.indices.filter { events[$0] == "unregistered" }
        let published = events.indices.filter { events[$0] == "published" }
        #expect(registered.count == sections, "angemeldet: \(events)")
        #expect(pending.count == 1, "genau ein Wechsel steht an: \(events)")
        #expect(writes.count == sections, "Speichern im Abschnitt: \(events)")
        #expect(unregistered.count == sections, "abgemeldet: \(events)")
        #expect(published.count == 1, "veröffentlicht: \(events)")
        guard let firstPending = pending.first, let published = published.first,
              let lastRegistered = registered.max(), let lastUnregistered = unregistered.max() else {
            Issue.record("Protokoll unvollständig: \(events)")
            return
        }
        #expect(lastRegistered < firstPending, "angemeldet vor „steht an“: \(events)")
        #expect(writes.allSatisfy { $0 > firstPending }, "gespeichert erst nach „steht an“: \(events)")
        #expect(writes.allSatisfy { $0 < published }, "gespeichert vor der Veröffentlichung: \(events)")
        #expect(lastUnregistered < published, "abgemeldet vor der Veröffentlichung: \(events)")
    }
}

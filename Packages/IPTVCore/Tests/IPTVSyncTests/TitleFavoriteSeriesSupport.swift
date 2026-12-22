#if DEBUG
import Testing
import Foundation
import SQLite3
import SwiftData
@testable import IPTVModels
@testable import IPTVSync

/// Hilfen der Serien-Suiten des Titel-Favoriten (B-908 P5b-3a, Plan §29.23.5): ein fremder Halter des Nutzerdatentors, der
/// wartende Tipp, der Wechsel des Schreib-Öffners, ein Protokoll der Kisten-Schritte und eine Bühne auf einem echten Store
/// mit einem Auslöser für einen echten Speicherfehler. Ordnung entsteht nur über Quittungen, Haken und Zähler, nie über Zeit.
extension FavoriteBed {
    /// Hält das Nutzerdatentor der Quelle, bis `release` geöffnet wird (ein fremder Halter wie die Quellenlöschung).
    func holdGate() async -> (release: TestSignal, task: Task<Void, any Error>) {
        let held = TestSignal()
        let release = TestSignal()
        let source = source
        let task = Task {
            try await SourceWriteGate.withExclusiveAccess(sourceID: source, on: .syncedUserData) {
                await held.open()
                await release.wait()
            }
        }
        await held.wait()
        return (release, task)
    }

    /// Startet den Tipp und wartet, bis er am besetzten Tor wartet (`state(sourceID:)` zeigt einen Wartenden).
    func startWaitingTap(
        _ ticket: TitleFavoriteTicket, probe: FavoriteRepository.TitleFavoriteProbe? = nil
    ) async -> Task<TitleFavoriteOutcome, any Error> {
        let task = Task { try await set(ticket, probe: probe) }
        for _ in 0..<5_000 {
            if await SourceWriteGate.syncedUserData.state(sourceID: source).waiting == 1 { return task }
            try? await Task.sleep(for: .milliseconds(1))
        }
        Issue.record("der Tipp wartet nicht am Tor")
        return task
    }

    /// Schreib-Öffner zu und wieder auf: zählt die Generation, der Stand bleibt offen.
    static func flipGate() {
        TitleGroupingReleaseGate.setDebugWriteOverride(false)
        TitleGroupingReleaseGate.setDebugWriteOverride(true)
    }

    @MainActor static func restoringGate<T>(_ body: @MainActor () async throws -> T) async rethrows -> T {
        let previous = TitleGroupingReleaseGate.debugWriteRawValue
        defer { TitleGroupingReleaseGate.setDebugWriteOverride(previous) }
        return try await body()
    }

    /// Ein Protokoll der Schritte der Sperrkiste (`registered`, `changePending`, `unregistered`, `published`).
    func traceLog(pending: FavoriteTestLatch? = nil) -> FavoriteTestLog {
        let log = FavoriteTestLog()
        box.installTrace { step in
            switch step {
            case .registered: log.add("registered")
            case .changePending:
                log.add("changePending")
                pending?.open()
            case .waitEntered: break
            case .unregistered: log.add("unregistered")
            case .published: log.add("published")
            }
        }
        return log
    }

    /// Die Zeilen des Verzeichnis-Decks oder des Stream-Decks als Ankerliste der Fassungen (nur zur Kontrolle der Bühne).
    func deckAnchorIDs() async throws -> [String] {
        switch try await favoriteDeck() {
        case .stream(let deck): return deck.versions.map(\.streamID).sorted()
        case .directory(let deck): return deck.versions.map { String(($0.groupTitle ?? "").dropFirst()) }.sorted()
        }
    }
}

/// Die Zählnaht der Lesungen im Tor, als Wert (Reihenfolge der gemeldeten Lesungen).
final class FavoriteReadLog: Sendable {
    private let entries = FavoriteTestLog()
    func record(_ read: TitleFavoriteRead) { entries.add("\(read)") }
    var all: [String] { entries.all }

    var probe: FavoriteRepository.TitleFavoriteProbe {
        var probe = FavoriteRepository.TitleFavoriteProbe()
        probe.read = { [self] read in record(read) }
        return probe
    }
}

/// Eine Bühne auf einer echten SQLite-Datei (B-908 P5b-3a, Plan §29.24 D8, TS17, TB4). Zwei Container zeigen auf dieselbe
/// Datei: der **schreibbare** (`bed`, für Aufbau, Zweitkontexte und frische Lesungen) und ein **schreibgeschützter**
/// (`allowsSave: false`) für das Repository unter Test. Dessen `save()` wirft einen echten Fehler von SwiftData, der durch
/// denselben Weg läuft wie jeder Speicherfehler; im Produktionscode gibt es dafür keinen Prüfhaken. (Ein Auslöser der
/// Datenbank, der das Speichern scheitern ließe, beendet den Prozess in Core Data; eine gehaltene Schreibsperre lässt das
/// Speichern warten, statt zu scheitern. Beides wurde ausprobiert und taugt nicht.)
struct FavoriteDiskBed: Sendable {
    let bed: FavoriteBed
    let readOnlyContainer: ModelContainer
    private let folder: URL

    init(form: TitleForm) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("favoriten-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.folder = folder
        let schema = ModelContainerFactory.fullSchema
        let url = folder.appendingPathComponent("favoriten.store")
        let writable = ModelConfiguration("favoriten", schema: schema, url: url, cloudKitDatabase: .none)
        bed = try FavoriteBed(container: try ModelContainer(for: schema, configurations: writable), form: form)
        let readOnly = ModelConfiguration("favoriten", schema: schema, url: url, allowsSave: false, cloudKitDatabase: .none)
        readOnlyContainer = try ModelContainer(for: schema, configurations: readOnly)
    }

    /// Das Repository unter Test: lesend wie jedes andere, sein `save()` scheitert.
    func failingRepository() -> FavoriteRepository { FavoriteRepository.make(modelContainer: readOnlyContainer) }

    /// Entfernt den eigenen Ordner (nur diesen).
    func tearDown() { try? FileManager.default.removeItem(at: folder) }
}

extension FavoriteBed {
    /// Ob der **Kontext des Repositories selbst** (einschließlich nicht gespeicherter Änderungen) die Fassung `id` als
    /// Favoritenzeile der eigenen Form sieht. Nach einem fehlgeschlagenen Speichern muss er den Stand der Datei zeigen.
    func repositorySees(_ id: String, in repository: FavoriteRepository) async throws -> Bool {
        switch form {
        case .film: try await repository.isFavorite(channelStreamID: id, sourceID: source, kind: .vod)
        case .xtream: try await repository.isFavorite(channelStreamID: id, sourceID: source, kind: .series)
        case .directory:
            try await repository.isSeriesFavorite(
                sourceID: source, groupTitle: Self.group(of: id), seriesKey: Self.directoryKey
            )
        }
    }
}
#endif

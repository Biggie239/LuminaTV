import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVDownloads

/// Löschen eines Downloads, während die Oberfläche die Zeile noch hält.
///
/// Die Downloadliste liest `OfflineDownload` per `@Query` im Haupt-Kontext; gelöscht wird im
/// Kontext des Registrys. Zwischen beiden liegt ein Fenster, in dem das gehaltene Objekt
/// **weder `isDeleted` noch einen fehlenden `modelContext` meldet**, sein Attributzugriff aber
/// eine Assertion (`EXC_BREAKPOINT`) auslöst — kein `nil`. Deshalb fragt
/// `DownloadSnapshot.init(_:)` den Speicher, nicht das Objekt.
@Suite struct DownloadSnapshotDeletedRowTests {

    /// Der Absturz vom Gerät (2026-11-04): Haupt-Kontext hält Zeile und Versuch, der Registry
    /// löscht beide, der Haupt-Kontext hat die Änderung zusammengeführt. Ohne den Fix traf
    /// `DownloadAttempt.attemptID` in `DownloadSnapshot.init(_:)` dieselbe Assertion wie am Gerät
    /// (Rot-Nachweis: `xctest` mit `EXC_BREAKPOINT`, gleicher Faden).
    @Test("Haupt-Kontext: Eine im Registry gelöschte, noch gehaltene Zeile ergibt keinen Snapshot")
    @MainActor
    func mainContextHeldRowYieldsNoSnapshot() async throws {
        let container = try makeDownloadContainer()
        let registry = DownloadRegistry(modelContainer: container)
        let row = try await registry.enqueue(
            streamID: "s", sourceID: UUID(), kind: .vod, displayTitle: "Film"
        )
        _ = try await registry.apply(.sourceUnavailable, to: row.id)

        let reader = container.mainContext
        let held = try #require(try reader.fetch(FetchDescriptor<OfflineDownload>()).first)
        #expect(held.attempts.count == 1)
        #expect(DownloadSnapshot(held) != nil)

        #expect(try await registry.removeIfIdle(id: row.id).accepted)
        // Begrenztes Warten auf die beobachtete Zusammenführung statt fester Zeit.
        var merged = false
        for _ in 0..<200 where !merged {
            merged = try reader.fetch(FetchDescriptor<OfflineDownload>()).isEmpty
            if !merged { try await Task.sleep(for: .milliseconds(10)) }
        }
        #expect(merged)

        #expect(DownloadSnapshot(held) == nil)
    }

    @Test("Eine im Registry gelöschte Zeile liefert im Leser-Kontext keinen Snapshot")
    func deletedRowYieldsNoSnapshot() async throws {
        let container = try makeDownloadContainer()
        let registry = DownloadRegistry(modelContainer: container)
        let row = try await registry.enqueue(
            streamID: "s", sourceID: UUID(), kind: .vod, displayTitle: "Film"
        )
        // Ruhender Zustand, damit `removeIfIdle` die Zeile samt Versuch wirklich löscht.
        _ = try await registry.apply(.sourceUnavailable, to: row.id)

        let reader = ModelContext(container)
        let held = try #require(try reader.fetch(FetchDescriptor<OfflineDownload>()).first)
        #expect(DownloadSnapshot(held) != nil)

        #expect(try await registry.removeIfIdle(id: row.id).accepted)
        #expect(DownloadSnapshot(held) == nil)
    }

    @Test("Ein im Leser gelöschter, noch ungespeicherter Versuch ergibt keinen Snapshot")
    func locallyDeletedAttemptYieldsNoSnapshot() async throws {
        let container = try makeDownloadContainer()
        let registry = DownloadRegistry(modelContainer: container)
        _ = try await registry.enqueue(
            streamID: "s", sourceID: UUID(), kind: .vod, displayTitle: "Film"
        )
        let reader = ModelContext(container)
        let held = try #require(try reader.fetch(FetchDescriptor<OfflineDownload>()).first)
        let attempt = try #require(held.attempts.first)

        reader.delete(attempt)
        #expect(DownloadSnapshot(held) == nil)
    }

    @Test("Eine im eigenen Kontext gelöschte und gespeicherte Zeile liefert keinen Snapshot")
    func persistedDeletionInSameContextYieldsNoSnapshot() async throws {
        let container = try makeDownloadContainer()
        let registry = DownloadRegistry(modelContainer: container)
        _ = try await registry.enqueue(
            streamID: "s", sourceID: UUID(), kind: .vod, displayTitle: "Film"
        )
        let reader = ModelContext(container)
        let held = try #require(try reader.fetch(FetchDescriptor<OfflineDownload>()).first)
        #expect(DownloadSnapshot(held) != nil)

        // Kaskade: Zeile und Versuch verschwinden gespeichert, das Objekt bleibt in der Hand.
        reader.delete(held)
        try reader.save()
        #expect(DownloadSnapshot(held) == nil)
    }

    @Test("Eine lebende Zeile ergibt weiter ihren Snapshot samt zurückgehaltener Versuche")
    func liveRowKeepsItsSnapshot() async throws {
        let container = try makeDownloadContainer()
        let ids = try Self.seedRowWithHistory(in: container)
        let reader = ModelContext(container)
        let held = try #require(try reader.fetch(FetchDescriptor<OfflineDownload>()).first)

        let snapshot = try #require(DownloadSnapshot(held))
        #expect(snapshot.currentAttemptID == ids.current)
        #expect(snapshot.retainedAttemptIDs == [ids.historic])
    }

    @Test("Extern entfernter aktueller Versuch bei lebender Zeile ergibt keinen Snapshot")
    @MainActor
    func externallyRemovedCurrentAttemptYieldsNoSnapshot() async throws {
        let container = try makeDownloadContainer()
        let ids = try Self.seedRowWithHistory(in: container)
        let reader = container.mainContext
        let held = try #require(try reader.fetch(FetchDescriptor<OfflineDownload>()).first)
        #expect(held.attempts.count == 2)
        #expect(DownloadSnapshot(held)?.retainedAttemptIDs == [ids.historic])

        try Self.removeAttempt(ids.current, in: container)
        try await Self.waitForMerge(in: reader, attemptCount: 1)
        #expect(DownloadSnapshot(held) == nil)
        #expect(DownloadSnapshot.liveSnapshots(from: [held]).isEmpty)
    }

    @Test("Extern entfernter historischer Versuch fehlt im Snapshot, der aktuelle lebt")
    @MainActor
    func externallyRemovedHistoricAttemptDropsOutOfSnapshot() async throws {
        let container = try makeDownloadContainer()
        let ids = try Self.seedRowWithHistory(in: container)
        let reader = container.mainContext
        let held = try #require(try reader.fetch(FetchDescriptor<OfflineDownload>()).first)
        #expect(DownloadSnapshot(held)?.retainedAttemptIDs == [ids.historic])

        try Self.removeAttempt(ids.historic, in: container)
        try await Self.waitForMerge(in: reader, attemptCount: 1)
        let single = try #require(DownloadSnapshot(held))
        #expect(single.currentAttemptID == ids.current)
        #expect(single.retainedAttemptIDs.isEmpty)
        #expect(DownloadSnapshot.liveSnapshots(from: [held]) == [single])
    }

    @Test("Die gebündelte Fassung liefert dieselben Snapshots und fetcht konstant oft")
    func bundledSnapshotsMatchSingleAndFetchConstantly() async throws {
        let container = try makeDownloadContainer()
        for count in [3, 40] {
            let context = ModelContext(container)
            for index in 0..<count {
                Self.insertRow(streamID: "bulk-\(count)-\(index)", into: context)
            }
            try context.save()
        }
        let reader = ModelContext(container)
        let rows = try reader.fetch(FetchDescriptor<OfflineDownload>())
        #expect(rows.count == 43)

        var fetches = 0
        let bundled = DownloadSnapshot.liveSnapshots(from: rows) { fetches += 1 }
        #expect(fetches == 2)
        #expect(bundled.count == 43)

        let single = rows.compactMap { DownloadSnapshot($0) }
        #expect(Set(bundled.map(\.id)) == Set(single.map(\.id)))
        for snapshot in single {
            #expect(bundled.first { $0.id == snapshot.id } == snapshot)
        }

        // Konstant: eine einzelne Zeile kostet dieselben zwei Fetches wie 43.
        var fetchesForOne = 0
        _ = DownloadSnapshot.liveSnapshots(from: [rows[0]]) { fetchesForOne += 1 }
        #expect(fetchesForOne == 2)
    }

    // MARK: - Aufbau

    /// Wartet begrenzt (Zählung, keine Uhr), bis der Leser die Versuchsmenge des Speichers sieht.
    @MainActor
    private static func waitForMerge(in reader: ModelContext, attemptCount: Int) async throws {
        for _ in 0..<200 {
            if try reader.fetchCount(FetchDescriptor<DownloadAttempt>()) == attemptCount { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Die Änderung wurde im Leser-Kontext nicht sichtbar.")
    }

    /// Zeile mit zwei Versuchen: einem historischen und dem aktuellen.
    @discardableResult
    private static func insertRow(
        streamID: String, into context: ModelContext
    ) -> (current: UUID, historic: UUID) {
        let download = OfflineDownload(
            streamID: streamID, sourceID: UUID(), kind: .vod, displayTitle: "Film"
        )
        let historic = DownloadAttempt(downloadID: download.id, status: .failed)
        let current = DownloadAttempt(downloadID: download.id, status: .failed)
        context.insert(download)
        for attempt in [historic, current] {
            attempt.download = download
            download.attempts.append(attempt)
        }
        download.currentAttemptID = current.attemptID
        return (current.attemptID, historic.attemptID)
    }

    private static func seedRowWithHistory(
        in container: ModelContainer
    ) throws -> (current: UUID, historic: UUID) {
        let context = ModelContext(container)
        let ids = insertRow(streamID: "s", into: context)
        try context.save()
        return ids
    }

    /// Löscht einen Versuch in einem zweiten Kontext und speichert — die Zeile lebt weiter.
    private static func removeAttempt(_ attemptID: UUID, in container: ModelContainer) throws {
        let context = ModelContext(container)
        let attempt = try #require(try context.fetch(FetchDescriptor<DownloadAttempt>(
            predicate: #Predicate { $0.attemptID == attemptID }
        )).first)
        context.delete(attempt)
        try context.save()
    }
}

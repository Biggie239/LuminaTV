import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// TDD-Tests für `WatchProgressRepository` (B-201/202 Design-Finish, Task 1) — Muster
/// `FavoriteRepositoryTests` (Identität, Duplikat-Toleranz), zusätzlich die Lösch-Regel bei
/// „fertig geschaut" und das `recent(...)`-Ranking fürs Weiterschauen-Rail. Scoping läuft rein
/// über `sourceID` (B-440 „Quelle = Space" — das frühere Profil-Scoping ist entfallen).
@Suite struct WatchProgressRepositoryTests {
    @Test func recordInsertsNewEntry() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.record(streamID: "1", sourceID: sourceID, kind: .vod, position: 120, duration: 3600)

        let stored = try await repo.progress(streamID: "1", sourceID: sourceID, kind: .vod)
        #expect(stored?.positionSeconds == 120)
        #expect(stored?.durationSeconds == 3600)
    }

    @Test func recordUpsertsInsteadOfDuplicating() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.record(streamID: "1", sourceID: sourceID, kind: .vod, position: 60, duration: 3600)
        try await repo.record(streamID: "1", sourceID: sourceID, kind: .vod, position: 300, duration: 3600)

        #expect(try await repo.matchCount(streamID: "1", sourceID: sourceID, kind: .vod) == 1)
        let stored = try await repo.progress(streamID: "1", sourceID: sourceID, kind: .vod)
        #expect(stored?.positionSeconds == 300)
    }

    @Test func recordIsScopedToKind() async throws {
        // Xtream vergibt Live-/VOD-/Serien-IDs in GETRENNTEN Nummernkreisen — Kanal 42, Film 42
        // und Serie 42 koexistieren in einer Quelle (hier proaktiv abgesichert).
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.record(streamID: "42", sourceID: sourceID, kind: .vod, position: 60, duration: 3600)
        try await repo.record(streamID: "42", sourceID: sourceID, kind: .series, position: 90, duration: 1800)

        let vod = try await repo.progress(streamID: "42", sourceID: sourceID, kind: .vod)
        let series = try await repo.progress(streamID: "42", sourceID: sourceID, kind: .series)
        #expect(vod?.positionSeconds == 60)
        #expect(series?.positionSeconds == 90)
    }

    @Test func recordIsScopedToSource() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceA = UUID()
        try seedSource(sourceID: sourceA, in: container)
        let sourceB = UUID()
        try seedSource(sourceID: sourceB, in: container)

        try await repo.record(streamID: "1", sourceID: sourceA, kind: .vod, position: 60, duration: 3600)

        #expect(try await repo.progress(streamID: "1", sourceID: sourceA, kind: .vod) != nil)
        #expect(try await repo.progress(streamID: "1", sourceID: sourceB, kind: .vod) == nil)
    }

    @Test func recordAboveNinetyFivePercentDeletesEntry() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.record(streamID: "1", sourceID: sourceID, kind: .vod, position: 3600, duration: 3600)

        #expect(try await repo.progress(streamID: "1", sourceID: sourceID, kind: .vod) == nil)
    }

    @Test func recordAboveNinetyFivePercentDeletesExistingEntry() async throws {
        // „Fertig geschaut" muss auch eine BEREITS gespeicherte Zeile entfernen, nicht nur das
        // Anlegen einer neuen verhindern.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.record(streamID: "1", sourceID: sourceID, kind: .vod, position: 120, duration: 3600)
        #expect(try await repo.progress(streamID: "1", sourceID: sourceID, kind: .vod) != nil)

        try await repo.record(streamID: "1", sourceID: sourceID, kind: .vod, position: 3550, duration: 3600)

        #expect(try await repo.progress(streamID: "1", sourceID: sourceID, kind: .vod) == nil)
    }

    @Test func recordWithoutKnownDurationSkipsDeletionRule() async throws {
        // `duration == nil` (unbekannte Dauer, z.B. VLC ohne `length`) darf niemals als „fertig"
        // gewertet werden — es gibt keinen Nenner für die 95-%-Regel.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.record(streamID: "1", sourceID: sourceID, kind: .vod, position: 999_999, duration: nil)

        let stored = try await repo.progress(streamID: "1", sourceID: sourceID, kind: .vod)
        #expect(stored?.positionSeconds == 999_999)
    }

    @Test func recordWithZeroDurationSkipsDeletionRule() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.record(streamID: "1", sourceID: sourceID, kind: .vod, position: 500, duration: 0)

        let stored = try await repo.progress(streamID: "1", sourceID: sourceID, kind: .vod)
        #expect(stored?.positionSeconds == 500)
    }

    @Test func recentSortsByUpdatedAtDescending() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.record(streamID: "older", sourceID: sourceID, kind: .vod, position: 60, duration: 3600)
        try await Task.sleep(for: .milliseconds(10))
        try await repo.record(streamID: "newer", sourceID: sourceID, kind: .vod, position: 60, duration: 3600)

        let recent = try await repo.recent(limit: 10, visibleSourceIDs: [sourceID])

        #expect(recent.map(\.streamID) == ["newer", "older"])
    }

    @Test func recentRespectsLimit() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        for index in 0..<5 {
            try await repo.record(streamID: "\(index)", sourceID: sourceID, kind: .vod, position: 60, duration: 3600)
            try await Task.sleep(for: .milliseconds(5))
        }

        let recent = try await repo.recent(limit: 2, visibleSourceIDs: [sourceID])

        #expect(recent.count == 2)
    }

    @Test func recentExcludesInvisibleSources() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let visibleSource = UUID()
        let hiddenSource = UUID()
        // Seit B-731 schreibt das Repository nur fuer eine EXISTIERENDE Quelle. „Unsichtbar" meint
        // hier nicht „geloescht", sondern „nicht im sichtbaren Satz" — beide Quellen existieren.
        try seedSource(sourceID: visibleSource, in: container)
        try seedSource(sourceID: hiddenSource, in: container)

        try await repo.record(streamID: "1", sourceID: visibleSource, kind: .vod, position: 60, duration: 3600)
        try await repo.record(streamID: "2", sourceID: hiddenSource, kind: .vod, position: 60, duration: 3600)

        let recent = try await repo.recent(limit: 10, visibleSourceIDs: [visibleSource])

        #expect(recent.map(\.streamID) == ["1"])
    }

    // Titel-/Artwork-/Extension-Snapshot-Tests (B-213 `displayTitle`/`episodeSeriesTitle`/
    // `containerExtension`, inkl. Merge-Semantik) leben in der eigenen Suite
    // `WatchProgressRepositorySnapshotTests` (reine Datei-Organisation).

    @Test func recentFindetAeltereEintraegeHinterVielenUnsichtbaren() async throws {
        // Das Limit greift erst NACH dem Sichtbarkeits-Filter —
        // viele jüngere Zeilen versteckter Quellen dürfen ältere gültige nicht abschneiden.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let visibleSource = UUID()
        let hiddenSource = UUID()
        try seedSource(sourceID: visibleSource, in: container)
        try seedSource(sourceID: hiddenSource, in: container)

        try await repo.record(streamID: "alt", sourceID: visibleSource, kind: .vod, position: 60, duration: 3600)
        for index in 0..<30 {
            try await repo.record(streamID: "\(index)", sourceID: hiddenSource, kind: .vod, position: 60, duration: 3600)
        }

        let visible = try await repo.recent(limit: 5, visibleSourceIDs: [visibleSource])
        #expect(visible.map(\.streamID) == ["alt"])
    }

    // MARK: - B-436 „Aus Weiterschauen entfernen"

    @Test func hideFromContinueWatchingRemovesRowFromRecent() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.record(streamID: "1", sourceID: sourceID, kind: .vod, position: 120, duration: 3600)
        #expect(try await repo.recent(limit: 10, visibleSourceIDs: [sourceID]).count == 1)

        try await repo.setHiddenFromContinueWatching(streamID: "1", sourceID: sourceID, kind: .vod)
        #expect(try await repo.recent(limit: 10, visibleSourceIDs: [sourceID]).isEmpty)
        // Kein Löschen: die Position bleibt erhalten, `progress` (Resume) filtert den Marker NICHT.
        let resume = try await repo.progress(streamID: "1", sourceID: sourceID, kind: .vod)
        #expect(resume?.positionSeconds == 120)
    }

    @Test func replayUnhidesFromContinueWatching() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.record(streamID: "1", sourceID: sourceID, kind: .vod, position: 120, duration: 3600)
        try await repo.setHiddenFromContinueWatching(streamID: "1", sourceID: sourceID, kind: .vod)
        #expect(try await repo.recent(limit: 10, visibleSourceIDs: [sourceID]).isEmpty)

        // Re-Play setzt den Marker zurück → Titel erscheint wieder (Netflix-Verhalten).
        try await repo.record(streamID: "1", sourceID: sourceID, kind: .vod, position: 200, duration: 3600)
        #expect(try await repo.recent(limit: 10, visibleSourceIDs: [sourceID]).count == 1)
    }

    @Test func setHiddenOnMissingRowIsNoOp() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        // Kein Treffer → wirft nicht, ändert nichts.
        try await repo.setHiddenFromContinueWatching(streamID: "x", sourceID: UUID(), kind: .vod)
        #expect(try await repo.matchCount(streamID: "x", sourceID: UUID(), kind: .vod) == 0)
    }

    private func makeProgress(
        streamID: String, sourceID: UUID, position: Double, updatedAt: Date
    ) -> WatchProgress {
        let row = WatchProgress(
            streamID: streamID, sourceID: sourceID, kind: .vod, positionSeconds: position, durationSeconds: 3600
        )
        row.updatedAt = updatedAt
        return row
    }

    @Test func hidingPreservesLatestResumePositionAcrossDuplicates() async throws {
        // Bei CloudKit-Duplikaten mit UNTERSCHIEDLICHER Position darf das
        // Ausblenden die maßgebliche Resume-Position (jüngste Zeile) NICHT auf eine ältere kippen.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.insertForTest(makeProgress(
            streamID: "1", sourceID: sourceID, position: 60, updatedAt: Date(timeIntervalSince1970: 100)
        ))
        try await repo.insertForTest(makeProgress(
            streamID: "1", sourceID: sourceID, position: 300, updatedAt: Date(timeIntervalSince1970: 200)
        ))
        // Vor dem Ausblenden ist die jüngste Zeile (300s) maßgeblich.
        #expect(try await repo.progress(streamID: "1", sourceID: sourceID, kind: .vod)?.positionSeconds == 300)

        try await repo.setHiddenFromContinueWatching(streamID: "1", sourceID: sourceID, kind: .vod)

        // Beide ausgeblendet → raus aus recent; die Resume-Position bleibt die jüngste (300s), nicht 60.
        #expect(try await repo.recent(limit: 10, visibleSourceIDs: [sourceID]).isEmpty)
        #expect(try await repo.progress(streamID: "1", sourceID: sourceID, kind: .vod)?.positionSeconds == 300)
    }

    @Test func hidingBumpsUpdatedAtSoItWinsYoungestPerKey() async throws {
        // Das Ausblenden muss der JÜNGSTE Stand werden, sonst sortiert eine
        // per CloudKit später eintreffende neuere unversteckte Duplikat-Zeile davor und der Titel
        // käme trotz Ausblenden zurück (Home/`recent` ranken nach `updatedAt` desc vor dem Filter).
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.record(streamID: "1", sourceID: sourceID, kind: .vod, position: 120, duration: 3600)
        let beforeHide = try #require(try await repo.progress(streamID: "1", sourceID: sourceID, kind: .vod))
        // Kleiner Abstand, damit `Date()` messbar voranschreitet (`progress` filtert Hidden nicht).
        try await Task.sleep(for: .milliseconds(10))
        try await repo.setHiddenFromContinueWatching(streamID: "1", sourceID: sourceID, kind: .vod)
        let afterHide = try #require(try await repo.progress(streamID: "1", sourceID: sourceID, kind: .vod))
        #expect(afterHide.updatedAt > beforeHide.updatedAt)
    }
}

import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-604 — der explizite Abschluss-Marker `markFinished`, eigenständig neben der 95-%-Regel.
///
/// **Warum es diese API braucht:** Die Schwelle in `record()` verlangt eine bekannte, positive
/// Dauer als Nenner. VLC-Streams mit toter Laufzeit-Uhr (B-509) liefern keine — eine solche Folge
/// konnte bisher NIE als abgeschlossen gelten. Das Ende-Ereignis der Engine ist die stärkere
/// Aussage: Das Medium IST durchgelaufen.
///
/// Eigene Datei statt Anbau an `WatchProgressRepositoryTests` — die liegt nahe an der
/// Dateilängen-Schwelle.
@Suite struct WatchProgressMarkFinishedTests {
    @Test func markFinishedWorksWithoutAKnownDuration() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        // Fortschritt OHNE Dauer — die 95-%-Regel könnte hier nie greifen.
        try await repo.record(streamID: "e1", sourceID: sourceID, kind: .series, position: 500, duration: nil)

        try await repo.markFinished(streamID: "e1", sourceID: sourceID, kind: .series)

        // Eine fertige Folge liefert kein Resume mehr — genau daran hängen Weiterschauen-Rail
        // und der „Weiter"-CTA der Detailseite.
        let resume = try await repo.progress(streamID: "e1", sourceID: sourceID, kind: .series)
        #expect(resume == nil)
    }

    /// Eine sehr kurze Folge kann enden, bevor der erste 10-Sekunden-Tick je geschrieben hat —
    /// der Marker braucht dann einen Neueintrag statt eines stillen No-ops.
    @Test func markFinishedUpsertsWhenNoRowExists() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.markFinished(
            streamID: "kurz", sourceID: sourceID, kind: .series,
            displayTitle: "Kurzfolge", episodeSeriesTitle: "Serie"
        )

        let rows = try ModelContext(container).fetch(FetchDescriptor<WatchProgress>())
        #expect(rows.count == 1)
        #expect(rows.first?.finished == true)
        #expect(rows.first?.displayTitle == "Kurzfolge")
    }

    /// Duplikat-Toleranz wie in `record()` (CloudKit kann Mehrfach-Zeilen erzeugen, Regel 5):
    /// ALLE Treffer werden fertig markiert, sonst gewänne beim nächsten Lesen ein unfertiges
    /// Duplikat.
    @Test func markFinishedMarksEveryDuplicate() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let seeding = ModelContext(container)
        for _ in 0..<2 {
            seeding.insert(WatchProgress(
                streamID: "dup", sourceID: sourceID, kind: .series,
                positionSeconds: 100, durationSeconds: 0, finished: false
            ))
        }
        try seeding.save()

        try await repo.markFinished(streamID: "dup", sourceID: sourceID, kind: .series)

        let rows = try ModelContext(container).fetch(FetchDescriptor<WatchProgress>())
        #expect(rows.count == 2)
        #expect(rows.filter { $0.finished }.count == rows.count)
    }

    /// Der Snapshot-Merge bleibt erhalten: `nil` löscht keinen gespeicherten Wert (dieselbe
    /// Semantik wie `record()`).
    @Test func markFinishedDoesNotEraseSnapshotFieldsWithNil() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await repo.record(
            streamID: "e1", sourceID: sourceID, kind: .series, position: 100, duration: nil,
            displayTitle: "Titel", episodeSeriesTitle: "Serie", containerExtension: "mkv"
        )

        try await repo.markFinished(streamID: "e1", sourceID: sourceID, kind: .series)

        let row = try ModelContext(container).fetch(FetchDescriptor<WatchProgress>()).first
        #expect(row?.displayTitle == "Titel")
        #expect(row?.episodeSeriesTitle == "Serie")
        #expect(row?.containerExtension == "mkv")
    }

    /// Filme bleiben selbstreinigend — dieselbe Semantik wie die 95-%-Regel in `record()`.
    @Test func markFinishedDeletesNonSeriesEntries() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await repo.record(streamID: "film", sourceID: sourceID, kind: .vod, position: 100, duration: nil)

        try await repo.markFinished(streamID: "film", sourceID: sourceID, kind: .vod)

        let rows = try ModelContext(container).fetch(FetchDescriptor<WatchProgress>())
        #expect(rows.isEmpty)
    }

    /// Identitäts-Scoping wie überall: Eine fremde Quelle bleibt unberührt.
    @Test func markFinishedIsScopedToTheSource() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let mine = UUID()
        let other = UUID()
        // Seit B-731 schreibt das Repository nur fuer eine EXISTIERENDE Quelle — beide Zeilen
        // brauchen also ihre Quelle im Store.
        try seedSource(sourceID: mine, in: container)
        try seedSource(sourceID: other, in: container)
        try await repo.record(streamID: "e1", sourceID: mine, kind: .series, position: 100, duration: nil)
        try await repo.record(streamID: "e1", sourceID: other, kind: .series, position: 100, duration: nil)

        try await repo.markFinished(streamID: "e1", sourceID: mine, kind: .series)

        let resumeOther = try await repo.progress(streamID: "e1", sourceID: other, kind: .series)
        #expect(resumeOther != nil, "die fremde Quelle bleibt unfertig")
    }
}

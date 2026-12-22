import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-604 — die Abschluss-Konservierung und ihr Gegenstück `reactivate`.
///
/// **Die Regel:** Ein Fortschritts-Schnappschuss OHNE bekannte Dauer nimmt einen bestehenden
/// Abschluss-Marker nicht zurück. Er trägt keine Evidenz, dass die Folge unfertig wäre — genau
/// deshalb existiert `markFinished`. Damit werden die Schreibvorgänge VERTAUSCHBAR: Ob ein
/// nachlaufender Ticker- oder Abschluss-Schnappschuss vor oder nach `markFinished` landet, ist
/// egal.
///
/// **Warum das eine eigene Testdatei verdient:** Diese Regel ersetzt eine ganze Konstruktion aus
/// Versiegelungs-Flags, die über zwei Besitzer (Player und PiP-Halter) hinweg übergeben werden
/// mussten und in drei Anläufen immer neue Lücken zeigte. Sie ist die Nachbedingung, an der
/// alle diese Fälle hängen — bricht sie, kommen sie alle zurück.
@Suite struct WatchProgressFinishConservationTests {
    /// Der Kernfall: Nach dem Abschluss-Marker läuft noch ein Schnappschuss ohne Dauer ein (der
    /// nachlaufende Ticker oder der Abschluss-Schreibvorgang beim Schließen). Der Marker bleibt.
    @Test func anUnknownDurationSnapshotDoesNotUndoTheFinishedMarker() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await repo.record(streamID: "e1", sourceID: sourceID, kind: .series, position: 500, duration: nil)
        try await repo.markFinished(streamID: "e1", sourceID: sourceID, kind: .series)

        // Der Nachzügler — exakt der Schreibvorgang, der den Marker früher wieder freigab.
        try await repo.record(streamID: "e1", sourceID: sourceID, kind: .series, position: 512, duration: nil)

        let row = try #require(try ModelContext(container).fetch(FetchDescriptor<WatchProgress>()).first)
        #expect(row.finished, "der Abschluss überlebt den Nachzügler")
        #expect(row.positionSeconds == 512, "Position wird trotzdem fortgeschrieben")
    }

    /// Die Konservierung gilt für ALLE Duplikate (CloudKit, Regel 5) — sonst gewänne beim
    /// nächsten Lesen ein wieder unfertig gesetztes Duplikat.
    @Test func conservationAppliesToEveryDuplicate() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let seeding = ModelContext(container)
        for _ in 0..<2 {
            seeding.insert(WatchProgress(
                streamID: "dup", sourceID: sourceID, kind: .series,
                positionSeconds: 100, durationSeconds: 0, finished: true
            ))
        }
        try seeding.save()

        try await repo.record(streamID: "dup", sourceID: sourceID, kind: .series, position: 120, duration: nil)

        let rows = try ModelContext(container).fetch(FetchDescriptor<WatchProgress>())
        #expect(rows.count == 2)
        #expect(rows.filter { $0.finished }.count == rows.count)
    }

    /// Die Gegenprobe, damit die Regel nicht zu breit wird: Ein Schnappschuss MIT bekannter Dauer
    /// unter der 95-%-Grenze trägt echte Evidenz eines laufenden erneuten Anschauens und darf den
    /// Marker weiterhin aufheben.
    @Test func aKnownDurationSnapshotBelowTheThresholdStillReactivates() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await repo.markFinished(streamID: "e1", sourceID: sourceID, kind: .series)

        try await repo.record(streamID: "e1", sourceID: sourceID, kind: .series, position: 60, duration: 1_200)

        let resume = try await repo.progress(streamID: "e1", sourceID: sourceID, kind: .series)
        #expect(resume != nil, "bekannte Dauer unter 95 % heißt: läuft wieder")
    }

    /// Eine Neuanlage ohne bestehende Zeile bleibt unfertig — `finished == nil` heißt „stehen
    /// lassen", nicht „fertig".
    @Test func aFreshRowWithUnknownDurationIsNotFinished() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.record(streamID: "neu", sourceID: sourceID, kind: .series, position: 42, duration: nil)

        let row = try #require(try ModelContext(container).fetch(FetchDescriptor<WatchProgress>()).first)
        #expect(row.finished == false)
    }

    /// `reactivate` ist der einzige verbliebene Weg zurück, wenn die Dauer unbekannt ist — die
    /// bewusste Nutzerabsicht „ich schaue das nochmal".
    @Test func reactivateClearsTheMarkerOnEveryDuplicate() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let seeding = ModelContext(container)
        for _ in 0..<2 {
            seeding.insert(WatchProgress(
                streamID: "dup", sourceID: sourceID, kind: .series,
                positionSeconds: 100, durationSeconds: 0, finished: true
            ))
        }
        try seeding.save()

        try await repo.reactivate(streamID: "dup", sourceID: sourceID, kind: .series)

        let rows = try ModelContext(container).fetch(FetchDescriptor<WatchProgress>())
        #expect(rows.filter { $0.finished }.isEmpty)
    }

    /// Ohne bestehende Zeile gibt es keinen Abschluss aufzuheben — stilles No-op statt Fehler oder
    /// Geisterzeile.
    @Test func reactivateIsANoOpWithoutARow() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)

        try await repo.reactivate(streamID: "gibtsnicht", sourceID: UUID(), kind: .series)

        let rows = try ModelContext(container).fetch(FetchDescriptor<WatchProgress>())
        #expect(rows.isEmpty)
    }

    /// Scoping wie überall: Eine fremde Quelle bleibt unberührt.
    @Test func reactivateIsScopedToTheSource() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = WatchProgressRepository.make(modelContainer: container)
        let mine = UUID()
        let other = UUID()
        try seedSource(sourceID: mine, in: container)
        try seedSource(sourceID: other, in: container)
        try await repo.markFinished(streamID: "e1", sourceID: mine, kind: .series)
        try await repo.markFinished(streamID: "e1", sourceID: other, kind: .series)

        try await repo.reactivate(streamID: "e1", sourceID: mine, kind: .series)

        #expect(try await repo.progress(streamID: "e1", sourceID: mine, kind: .series) != nil)
        #expect(try await repo.progress(streamID: "e1", sourceID: other, kind: .series) == nil)
    }
}

import Dispatch
import Foundation
import SwiftData
import Synchronization
import Testing
import IPTVModels
@testable import IPTVSync

/// B-908 P5b-M (Plan §29.21.3, §29.21.8): Beide Migrationsstufen laufen im Nutzerdatentor der Quelle
/// (`SourceWriteGate.syncedUserData`), wie jeder andere Schreiber synchronisierter Nutzerdaten.
///
/// **Was belegt wird:** Solange ein fremder Halter das Tor dieser Quelle hält, steht die Migration in
/// der Schlange und hat die Zeile **bitgleich** gelassen. Erst nach der Freigabe schreibt sie. Die
/// Ordnung entsteht nur über den Halter und `state(sourceID:)`, nie über Wartezeiten.
///
/// **Was nicht belegt wird:** Das Tor ordnet nur Schreiber dieses Prozesses. Über die CloudKit-
/// Zustellung sagt diese Datei nichts (§29.22 C1).
@MainActor
struct FavoriteMigrationGateTests {
    private func makeContainer() throws -> ModelContainer {
        try ModelContainerFactory.makeInMemoryContainer()
    }

    /// Eine M3U-Episode im Kanal-Cache (trägt seit B-425 einen `seriesKey`).
    private func insertEpisode(
        _ container: ModelContainer, streamID: String, sourceID: UUID, group: String
    ) throws {
        container.mainContext.insert(CachedChannel(
            streamID: streamID, name: "4 Blocks S01 E01", groupTitle: group,
            kind: .series, sourceID: sourceID, seriesKey: "4 blocks"
        ))
        try container.mainContext.save()
    }

    /// Alt-Zeile wie die frühere Suche sie anlegte (Stufe 1 schreibt sie um).
    private func insertLegacyFavorite(
        _ container: ModelContainer, streamID: String, sourceID: UUID
    ) throws {
        container.mainContext.insert(
            FavoriteChannel(channelStreamID: streamID, sourceID: sourceID, kind: .series)
        )
        try container.mainContext.save()
    }

    /// Bereits umgeschriebene Zeile mit veralteter Gruppe (Stufe 2 zieht sie nach).
    private func insertMigratedFavorite(
        _ container: ModelContainer, streamID: String, sourceID: UUID, group: String
    ) throws {
        let row = FavoriteChannel(
            channelStreamID: "", sourceID: sourceID, kind: .series,
            seriesKey: "4 blocks", seriesGroupTitle: group
        )
        row.migratedFromStreamID = streamID
        container.mainContext.insert(row)
        try container.mainContext.save()
    }

    private struct Snapshot: Equatable {
        let channelStreamID: String
        let seriesKey: String?
        let seriesGroupTitle: String?
        let migratedFromStreamID: String?
    }

    private func snapshots(_ container: ModelContainer, sourceID: UUID) throws -> [Snapshot] {
        try ModelContext(container).fetch(FetchDescriptor<FavoriteChannel>())
            .filter { $0.sourceID == sourceID }
            .map {
                Snapshot(
                    channelStreamID: $0.channelStreamID, seriesKey: $0.seriesKey,
                    seriesGroupTitle: $0.seriesGroupTitle, migratedFromStreamID: $0.migratedFromStreamID
                )
            }
    }

    /// Fremder Halter des Nutzerdatentors, bis `release()` kommt.
    private final class Holder: Sendable {
        let entered = TestSignal()
        let mayFinish = TestSignal()

        func start(sourceID: UUID) -> Task<Void, any Error> {
            Task {
                try await SourceWriteGate.withExclusiveAccess(
                    sourceID: sourceID, on: .syncedUserData
                ) {
                    await self.entered.open()
                    await self.mayFinish.wait()
                }
            }
        }

        func release() async { await mayFinish.open() }
    }

    /// `nonisolated`, damit die Bedingung nicht an den Hauptakteur dieser Suite gebunden ist.
    private nonisolated func waitForWaiters(_ count: Int, sourceID: UUID, _ expectation: String) async {
        await waitUntil(expectation) {
            await SourceWriteGate.syncedUserData.state(sourceID: sourceID).waiting == count
        }
    }

    /// Beobachtet, ob `task` innerhalb von `seconds` endet, ohne ihn zu warten, wenn nicht. Der Deckel
    /// ist reiner Fehlerschutz gegen ein Hängen bei einer Sperrregression, kein Beleg der Ordnung: Der
    /// Wecker läuft auf einer Dispatch-Queue außerhalb des kooperativen Pools, sodass er auch feuert,
    /// wenn der Pool durch wartende Tasks belegt ist.
    private nonisolated func finishes<T: Sendable>(
        _ task: Task<T, any Error>, within seconds: Double = 30
    ) async -> Bool {
        await withCheckedContinuation { continuation in
            let resumed = Mutex(false)
            let finish: @Sendable (Bool) -> Void = { value in
                let first = resumed.withLock { done -> Bool in
                    defer { done = true }
                    return !done
                }
                if first { continuation.resume(returning: value) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { finish(false) }
            Task { _ = await task.result; finish(true) }
        }
    }

    private func waitForOneWaiter(sourceID: UUID) async {
        await waitForWaiters(1, sourceID: sourceID, "die Migration steht am Nutzerdatentor in der Schlange")
    }

    // MARK: MG1 und MG2

    @Test func mg1Stufe1WartetAmTorUndLaesstDieZeileBitgleich() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insertEpisode(container, streamID: "e1", sourceID: sourceID, group: "SERIE DE")
        try insertLegacyFavorite(container, streamID: "e1", sourceID: sourceID)
        let before = try snapshots(container, sourceID: sourceID)
        let repository = FavoriteRepository.make(modelContainer: container)

        let holder = Holder()
        let holding = holder.start(sourceID: sourceID)
        await holder.entered.wait()
        let migration = Task { try await repository.migrateLegacyEpisodeFavorites(sourceID: sourceID) }
        await waitForOneWaiter(sourceID: sourceID)

        let during = try? snapshots(container, sourceID: sourceID)
        await holder.release()
        #expect(during == before, "bis zur Freigabe bitgleich")
        try await holding.value
        #expect(try await migration.value == 1)
        let after = try snapshots(container, sourceID: sourceID)
        #expect(after.count == 1)
        #expect(after.first?.seriesKey == "4 blocks")
        #expect(after.first?.channelStreamID == "")
    }

    @Test func mg2Stufe2WartetAmTorUndLaesstDieZeileBitgleich() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insertEpisode(container, streamID: "e1", sourceID: sourceID, group: "NEU")
        try insertMigratedFavorite(container, streamID: "e1", sourceID: sourceID, group: "ALT")
        let before = try snapshots(container, sourceID: sourceID)
        let repository = FavoriteRepository.make(modelContainer: container)

        let holder = Holder()
        let holding = holder.start(sourceID: sourceID)
        await holder.entered.wait()
        let refresh = Task { try await repository.refreshMigratedSeriesFavorites(sourceID: sourceID) }
        await waitForOneWaiter(sourceID: sourceID)

        let during = try? snapshots(container, sourceID: sourceID)
        await holder.release()
        #expect(during == before, "bis zur Freigabe bitgleich")
        try await holding.value
        #expect(try await refresh.value == 1)
        #expect(try snapshots(container, sourceID: sourceID).first?.seriesGroupTitle == "NEU")
    }

    // MARK: MG3

    @Test func mg3EineAndereQuelleWartetNicht() async throws {
        let container = try makeContainer()
        let heldSource = UUID()
        let otherSource = UUID()
        try insertEpisode(container, streamID: "e1", sourceID: otherSource, group: "SERIE DE")
        try insertLegacyFavorite(container, streamID: "e1", sourceID: otherSource)
        let repository = FavoriteRepository.make(modelContainer: container)

        let holder = Holder()
        let holding = holder.start(sourceID: heldSource)
        await holder.entered.wait()

        // Läuft vollständig durch, während das Tor der ANDEREN Quelle gehalten wird. Die Beobachtung ist
        // gedeckelt und der Halter wird immer freigegeben, bevor irgendetwas werfen kann.
        let migration = Task { try await repository.migrateLegacyEpisodeFavorites(sourceID: otherSource) }
        let finished = await finishes(migration)
        let waitingOnHeld = await SourceWriteGate.syncedUserData.state(sourceID: heldSource).waiting
        await holder.release()
        let holderResult = await holding.result
        let migrated = try? await migration.value

        #expect(finished, "die andere Quelle wartet nicht auf das gehaltene Tor")
        #expect(migrated == 1)
        #expect(waitingOnHeld == 0)
        #expect((try? holderResult.get()) != nil)
    }

    // MARK: MG4

    @Test func mg4AbbruchImWartenSchreibtNichts() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insertEpisode(container, streamID: "e1", sourceID: sourceID, group: "SERIE DE")
        try insertLegacyFavorite(container, streamID: "e1", sourceID: sourceID)
        let before = try snapshots(container, sourceID: sourceID)
        let repository = FavoriteRepository.make(modelContainer: container)

        let holder = Holder()
        let holding = holder.start(sourceID: sourceID)
        await holder.entered.wait()
        let migration = Task { try await repository.migrateLegacyEpisodeFavorites(sourceID: sourceID) }
        await waitForOneWaiter(sourceID: sourceID)

        migration.cancel()
        let finished = await finishes(migration)
        let duringHold = try? snapshots(container, sourceID: sourceID)
        await holder.release()
        let holderResult = await holding.result
        let migrationResult = await migration.result

        #expect(finished, "der Abbruch beendet das Warten")
        #expect(duringHold == before)
        #expect((try? holderResult.get()) != nil)
        if case .failure(let error) = migrationResult {
            #expect(error is CancellationError)
        } else {
            Issue.record("die abgebrochene Migration darf nicht erfolgreich enden")
        }
        await waitForWaiters(0, sourceID: sourceID, "der abgebrochene Wartende ist aus der Schlange")
        #expect(try snapshots(container, sourceID: sourceID) == before, "auch nach der Freigabe nichts geschrieben")
    }
}

import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// Ein engagiertes Tor lehnt jeden getorten Schreib-Trichter sichtbar ab (B-728).
///
/// Die Ablehnung muss **werfen**, nicht still gelingen: Ein Schreibvorgang, der nicht
/// stattfand, aber Erfolg meldet, ist eine Lüge, auf die der Aufrufer baut.
@Suite struct ResetGatedFunnelTests {
    private func engagedGate() -> ActivityQuiesce {
        let gate = ActivityQuiesce()
        gate.engage()
        return gate
    }

    private func count<T: PersistentModel>(_ type: T.Type, in container: ModelContainer) throws -> Int {
        try ModelContext(container).fetchCount(FetchDescriptor<T>())
    }

    /// Die Lebensdauer-Prüfung (B-731) greift vor der Reset-Tür. Ohne vorhandene Quelle
    /// wäre der Fehler `sourceRemoved` — und die Reset-Sperre bliebe unbewiesen.
    private func insertSource(in container: ModelContainer) async throws -> UUID {
        try await SourceRepository.make(modelContainer: container)
            .add(kind: .m3uURL, displayName: "Reset-Quelle")
    }

    @Test func sourceRepositoryRefusesToWrite() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repository = SourceRepository.make(modelContainer: container)
        await ActivityQuiesce.$current.withValue(engagedGate()) {
            await #expect(throws: ActivityQuiesced.self) {
                _ = try await repository.add(kind: .m3uURL, displayName: "Nach dem Reset")
            }
        }
        #expect(try count(Source.self, in: container) == 0)
    }

    @Test func favoriteRepositoryRefusesToWrite() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = try await insertSource(in: container)
        let repository = FavoriteRepository.make(modelContainer: container)
        await ActivityQuiesce.$current.withValue(engagedGate()) {
            await #expect(throws: ActivityQuiesced.self) {
                _ = try await repository.toggle(
                    channelStreamID: "1", sourceID: sourceID, kind: .vod
                )
            }
        }
        #expect(try count(FavoriteChannel.self, in: container) == 0)
    }

    /// Der wichtigste der vier: Ein laufender Film schreibt alle paar Sekunden. Ohne dieses
    /// Tor legt er den eben gelöschten Fortschritt wieder an — und die Zeile reist über die
    /// private CloudKit-Datenbank auf iPad und Apple TV.
    @Test func watchProgressRepositoryRefusesToWrite() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = try await insertSource(in: container)
        let repository = WatchProgressRepository.make(modelContainer: container)
        await ActivityQuiesce.$current.withValue(engagedGate()) {
            await #expect(throws: ActivityQuiesced.self) {
                try await repository.record(
                    streamID: "1", sourceID: sourceID, kind: .vod,
                    position: 120, duration: 600
                )
            }
        }
        #expect(try count(WatchProgress.self, in: container) == 0)
    }

    @Test func hiddenGroupRepositoryRefusesToWrite() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = try await insertSource(in: container)
        let repository = HiddenGroupRepository.make(modelContainer: container)
        await ActivityQuiesce.$current.withValue(engagedGate()) {
            await #expect(throws: ActivityQuiesced.self) {
                try await repository.hide(sourceID: sourceID, kind: .live, groupTitle: "Sport")
            }
        }
        #expect(try count(HiddenGroup.self, in: container) == 0)
    }

    @Test func favoriteGroupRepositoryRefusesToWrite() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = try await insertSource(in: container)
        let repository = FavoriteGroupRepository.make(modelContainer: container)
        await ActivityQuiesce.$current.withValue(engagedGate()) {
            await #expect(throws: ActivityQuiesced.self) {
                try await repository.favorite(sourceID: sourceID, kind: .live, groupTitle: "Sport")
            }
        }
        #expect(try count(FavoriteGroup.self, in: container) == 0)
    }

    /// Gegenprobe: Ohne Sperre schreiben dieselben Trichter unverändert. Ohne sie belegte
    /// die Suite nur, dass die Aufrufe irgendetwas werfen.
    @Test func theSameFunnelsWriteWhenNoResetIsRunning() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        try await ActivityQuiesce.$current.withValue(ActivityQuiesce()) {
            let sourceID = try await SourceRepository.make(modelContainer: container)
                .add(kind: .m3uURL, displayName: "Vor dem Reset")
            try await WatchProgressRepository.make(modelContainer: container).record(
                streamID: "1", sourceID: sourceID, kind: .vod, position: 120, duration: 600
            )
        }
        #expect(try count(Source.self, in: container) == 1)
        #expect(try count(WatchProgress.self, in: container) == 1)
    }

    /// Derselbe Aktor, der die Ablehnung gesehen hat, speichert danach etwas anderes.
    /// Ohne Rollback läge die abgelehnte Zeile noch im Kontext und würde mitfestgeschrieben.
    @Test func aRefusedWriteDoesNotResurrectOnTheNextSaveOnTheSameActor() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repository = WatchProgressRepository.make(modelContainer: container)
        let gate = ActivityQuiesce()
        let sourceID = try await insertSource(in: container)
        try await ActivityQuiesce.$current.withValue(gate) {
            gate.engage()
            await #expect(throws: ActivityQuiesced.self) {
                try await repository.record(
                    streamID: "abgelehnt", sourceID: sourceID, kind: .vod,
                    position: 10, duration: 100
                )
            }
            gate.release()
            try await repository.record(
                streamID: "erlaubt", sourceID: sourceID, kind: .vod,
                position: 20, duration: 100
            )
        }
        let rows = try ModelContext(container).fetch(FetchDescriptor<WatchProgress>())
        #expect(rows.map(\.streamID) == ["erlaubt"])
    }
}

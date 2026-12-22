import Foundation
import SwiftData
import Testing
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// **B-826** — der gespeicherte Beliebt-Abgleich: Datei trägt ohne Scan, jede Abweichung des
/// Schlüssels scannt neu, ein Fehlscan veröffentlicht nichts, bei geschlossenem Lese-Tor wird nichts
/// gelesen.
@Suite @MainActor struct TrendingRailStoreMatchesHostedTests {
    private typealias Fixture = TrendingRailHostedFixture
    private typealias Flag = Fixture.Flag

    // MARK: - Datei trägt

    @Test func aMatchingFileRestoresTheMatchesWithoutAScan() async throws {
        let scans = Fixture.Zaehler()
        let aufbau = try Fixture.aufbau(seams: Fixture.zaehlenderScan(scans, ergebnis: Fixture.Matches()))
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let katalog = try Fixture.seed(aufbau.container)
        let liste = Fixture.gueltigeListe()
        try await aufbau.fileStore.write(liste)
        try await Fixture.writeFile(aufbau, key: Fixture.key(katalog, liste: liste))
        _ = await aufbau.store.cachedList()

        await aufbau.store.warmResolutions(sourceID: katalog.sourceID, catalogGeneration: 0)

        #expect(scans.stand == 0, "kein Katalog-Scan")
        #expect(aufbau.store.revision == 1)
        let matches = aufbau.store.memoizedMatches(
            in: liste, mediaType: .movie, sourceID: katalog.sourceID, catalogGeneration: 0
        )
        #expect(matches?.count == 1)
        guard case .movie(let snapshots)? = matches?.first?.resolution else {
            Issue.record("Erwartete einen Filmtreffer")
            return
        }
        #expect(snapshots.map(\.streamID) == ["v1"])
    }

    /// E1: Die Datei hängt an `listFetchedAt`; eine abgelaufene, aber noch angezeigte Liste hat ihren
    /// Abgleich weiter — Reihen sofort, ohne Scan.
    @Test func anExpiredButDisplayedListStillRestoresItsMatchesWithoutAScan() async throws {
        let scans = Fixture.Zaehler()
        let aufbau = try Fixture.aufbau(seams: Fixture.zaehlenderScan(scans, ergebnis: Fixture.Matches()))
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let katalog = try Fixture.seed(aufbau.container)
        let liste = Fixture.gueltigeListe(fetchedAt: Date().addingTimeInterval(-8 * 24 * 3600))
        try await aufbau.fileStore.write(liste)
        try await Fixture.writeFile(aufbau, key: Fixture.key(katalog, liste: liste))
        #expect(await aufbau.store.cachedList() == liste, "Voraussetzung: abgelaufen, aber angezeigt")

        await aufbau.store.warmResolutions(sourceID: katalog.sourceID, catalogGeneration: 0)

        #expect(scans.stand == 0)
        #expect(aufbau.store.memoizedMatches(
            in: liste, mediaType: .movie, sourceID: katalog.sourceID, catalogGeneration: 0
        )?.count == 1)
    }

    @Test func aDifferentGenerationScansAndOverwritesTheFile() async throws {
        let scans = Fixture.Zaehler()
        let aufbau = try Fixture.aufbau(seams: Fixture.zaehlenderScan(scans, ergebnis: Fixture.treffer))
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let katalog = try Fixture.seed(aufbau.container)
        let liste = Fixture.gueltigeListe()
        try await aufbau.fileStore.write(liste)
        try await Fixture.writeFile(aufbau, key: Fixture.key(katalog, liste: liste, vod: UUID()))
        _ = await aufbau.store.cachedList()

        await aufbau.store.warmResolutions(sourceID: katalog.sourceID, catalogGeneration: 0)

        #expect(scans.stand == 1)
        #expect(await aufbau.matchStore.stored(sourceID: katalog.sourceID)?.key == Fixture.key(katalog, liste: liste))
    }

    @Test func aDifferentListStampScansAgain() async throws {
        let scans = Fixture.Zaehler()
        let aufbau = try Fixture.aufbau(seams: Fixture.zaehlenderScan(scans, ergebnis: Fixture.treffer))
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let katalog = try Fixture.seed(aufbau.container)
        let liste = Fixture.gueltigeListe()
        let andere = Fixture.gueltigeListe(fetchedAt: liste.fetchedAt.addingTimeInterval(-3600))
        try await aufbau.fileStore.write(liste)
        try await Fixture.writeFile(aufbau, key: Fixture.key(katalog, liste: andere))
        _ = await aufbau.store.cachedList()

        await aufbau.store.warmResolutions(sourceID: katalog.sourceID, catalogGeneration: 0)

        #expect(scans.stand == 1)
        #expect(await aufbau.matchStore.stored(sourceID: katalog.sourceID)?.key == Fixture.key(katalog, liste: liste))
    }

    @Test func aCompleteResultWithoutHitsIsStoredAndRestoredWithoutAScan() async throws {
        let scans = Fixture.Zaehler()
        let erster = try Fixture.aufbau(seams: Fixture.zaehlenderScan(scans, ergebnis: Fixture.Matches()))
        defer { try? FileManager.default.removeItem(at: erster.directory) }
        let katalog = try Fixture.seed(erster.container)
        let liste = Fixture.gueltigeListe()
        try await erster.fileStore.write(liste)
        _ = await erster.store.cachedList()
        await erster.store.warmResolutions(sourceID: katalog.sourceID, catalogGeneration: 0)
        #expect(scans.stand == 1)
        #expect(await erster.matchStore.stored(sourceID: katalog.sourceID) != nil, "auch ein leeres Ergebnis gilt")

        // Neustart: neuer Store, gleiche Dateien und gleicher Katalog.
        let weitere = Fixture.Zaehler()
        let zweiter = try Fixture.aufbau(
            seams: Fixture.zaehlenderScan(weitere, ergebnis: Fixture.Matches()),
            container: erster.container, directory: erster.directory
        )
        _ = await zweiter.store.cachedList()
        await zweiter.store.warmResolutions(sourceID: katalog.sourceID, catalogGeneration: 0)

        #expect(weitere.stand == 0)
        #expect(zweiter.store.revision == 1)
        #expect(zweiter.store.memoizedMatches(
            in: liste, mediaType: .movie, sourceID: katalog.sourceID, catalogGeneration: 0
        )?.isEmpty == true)
    }

    // MARK: - Lese-Tor

    @Test func withAClosedGateNothingIsReadAndTheGateAnswersAgainOnceItIsOn() async throws {
        let scans = Fixture.Zaehler()
        let dateiLesungen = Fixture.Zaehler()
        let offen = Flag(false)
        var seams = Fixture.zaehlenderScan(scans, ergebnis: Fixture.Matches())
        seams.isReadAllowed = { offen.value }
        seams.readStored = { store, sourceID in
            dateiLesungen.erhoehen()
            return await store.stored(sourceID: sourceID)
        }
        let aufbau = try Fixture.aufbau(seams: seams)
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let katalog = try Fixture.seed(aufbau.container)
        let liste = Fixture.gueltigeListe()
        try await aufbau.fileStore.write(liste)
        try await Fixture.writeFile(aufbau, key: Fixture.key(katalog, liste: liste))

        #expect(await aufbau.store.cachedList() == nil)
        await aufbau.store.refreshIfDue()
        await aufbau.store.warmResolutions(sourceID: katalog.sourceID, catalogGeneration: 0)
        #expect(await aufbau.store.resolution(
            id: 1, mediaType: .movie, sourceID: katalog.sourceID, catalogGeneration: 0
        ) == .miss)
        #expect(dateiLesungen.stand == 0, "Gate zu: keine Abgleich-Datei gelesen")
        #expect(scans.stand == 0)
        #expect(aufbau.store.revision == 0)

        // Gegenprobe: dieselbe Lage mit offenem Tor liest die Datei.
        offen.value = true
        #expect(await aufbau.store.cachedList() == liste)
        await aufbau.store.warmResolutions(sourceID: katalog.sourceID, catalogGeneration: 0)
        #expect(dateiLesungen.stand == 1)
        #expect(aufbau.store.revision == 1)
    }

    // MARK: - Fehlscan

    @Test func aFailedScanPublishesNothingAndTheNextCallScansAgain() async throws {
        let scans = Fixture.Zaehler()
        let wirft = Flag(true)
        let aufbau = try Fixture.aufbau(seams: Fixture.zaehlenderScan(scans, ergebnis: Fixture.treffer, wirft: wirft))
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let katalog = try Fixture.seed(aufbau.container)
        let liste = Fixture.gueltigeListe()
        try await aufbau.fileStore.write(liste)
        _ = await aufbau.store.cachedList()

        await aufbau.store.warmResolutions(sourceID: katalog.sourceID, catalogGeneration: 0)

        #expect(scans.stand == 1)
        #expect(aufbau.store.revision == 0)
        #expect(aufbau.store.memoizedMatches(
            in: liste, mediaType: .movie, sourceID: katalog.sourceID, catalogGeneration: 0
        ) == nil, "kein Memo")
        #expect(await aufbau.matchStore.stored(sourceID: katalog.sourceID) == nil, "keine Datei")

        wirft.value = false
        await aufbau.store.warmResolutions(sourceID: katalog.sourceID, catalogGeneration: 0)

        #expect(scans.stand == 2, "der zweite Aufruf scannt erneut")
        #expect(aufbau.store.revision == 1)
        #expect(await aufbau.matchStore.stored(sourceID: katalog.sourceID) != nil)
    }
}

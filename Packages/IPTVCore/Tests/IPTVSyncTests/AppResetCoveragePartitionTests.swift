import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// Die Abdeckungs-Invarianten des Resets (B-728, erweitert in B-743).
///
/// Ausgelagert aus `AppResetEngineTests`: Die dortige Suite stellt Abläufe nach, diese hier
/// prüft Mengen. Zwei Geschichten, zwei Dateien — und die Typgröße bleibt unter der Grenze,
/// die das Projekt sich gesetzt hat.
@Suite struct AppResetCoveragePartitionTests {
    /// Jeder synchronisierte Typ wird gelöscht — **außer** dem einen, der die Nachricht selbst
    /// trägt (B-743). Bewusst nicht zu `reset ⊆ factory` abgeschwächt: Die Gleichheit gegen die
    /// ausdrückliche Ausnahme ist das, was eine neue, vergessene Tabelle auffliegen lässt.
    @Test func syncedCoverageMatchesFactoryExceptTheSignal() {
        let reset = Set(AppResetSyncedCoverage.deletionOrder)
        let factory = Set(ModelContainerFactory.syncedTypes.map { ObjectIdentifier($0) })
        let ausnahme: Set<ObjectIdentifier> = [ObjectIdentifier(ResetSignal.self)]

        #expect(reset == factory.subtracting(ausnahme))
        #expect(factory.contains(ObjectIdentifier(ResetSignal.self)), "ResetSignal fehlt im Schema.")
    }

    /// Die beiden lokalen Partitionen ergeben zusammen genau `localTypes` und überschneiden sich
    /// nicht (B-743). Wer eine Tabelle anlegt, ohne sie einzuordnen, fällt hier durch.
    @Test func localPartitionsCoverEveryLocalTypeExactlyOnce() {
        let katalog = Set(AppResetLocalCoverage.catalogTypes)
        let downloads = Set(AppResetLocalCoverage.downloadTypes)
        let alle = Set(ModelContainerFactory.localTypes.map { ObjectIdentifier($0) })

        #expect(katalog.union(downloads) == alle)
        #expect(katalog.isDisjoint(with: downloads))
        #expect(
            AppResetLocalCoverage.catalogTypes.count + AppResetLocalCoverage.downloadTypes.count
                == AppResetLocalCoverage.types.count,
            "Eine Partition führt einen Typ doppelt."
        )
    }

    @Test func localCoverageMatchesFactory() {
        #expect(
            Set(AppResetLocalCoverage.types)
                == Set(ModelContainerFactory.localTypes.map { ObjectIdentifier($0) })
        )
    }

    @Test func fullResetClearsSeededRowsFilesAndDefaults() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()

        try await env.runReset()

        try env.expectEmptyStores()
        #expect(env.fileExists == false)
        #expect(env.defaults.object(forKey: "appearanceMode") == nil)
        #expect(env.keychain.count >= 2)
        #expect(env.participant.count == 1)
        #expect(env.quiesce.mayStart())
        #expect(env.stateStore.load() == .idle)
    }
}

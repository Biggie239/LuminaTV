import SwiftData
import SwiftUI
import Testing
import UIKit
@testable import IPTVModels
import IPTVMetadata
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// Die zweite Schreibstelle der Zahl: `SourceSwitchPreparation.categories` (Quellwechsel), ohne Ansicht. Welt wie GZ1.
@MainActor
@Suite(.serialized) struct SourceSwitchCountHostedTests {
    private let sourceID = UUID()
    private let container: ModelContainer
    private let epoch = ContentLockEpoch.off

    init() throws {
        container = try ModelContainerFactory.makeInMemoryContainer()
        _ = try seedCountCatalog(container: container, sourceID: sourceID, stars: ["a", "b", "x"])
    }

    private var grouping: TitleStarMode {
        TitleStarMode(
            mode: TitleListMode(isGrouping: true, gate: .init(isOpen: true, generation: 0)),
            writeGate: .init(isOpen: true, generation: 3)
        )
    }

    private func prepare(_ star: TitleStarMode) async throws -> PreparedSourceCategories {
        try await SourceSwitchPreparation.categories(sourceID: sourceID, container: container, epoch: epoch, star: star)
    }

    /// Die Vorbereitung zählt Titel, nicht Zeilen (eins), ohne Betriebsart die Basisleser (zwei Zeilen); der Schlüssel der Zahl nennt die
    /// Betriebsart, unter der sie entstand (Basiszählung: `star == nil`).
    @Test func thePreparationCountsThroughTheGroupReadingAndCarriesItsKey() async throws {
        let grouped = try await prepare(grouping)
        #expect(grouped.films.count?.reading.count == 1 && grouped.films.count?.key.bundledUnder == grouping.writeGate)
        let plain = try await prepare(.base(.init(isOpen: true, generation: 3)))
        #expect(plain.films.count?.reading.count == 2 && plain.films.count?.key.isBase == true)
    }

    /// Weg „Serien-Reparatur“: Die Reparaturrevision wird **vor** der Zählung erfasst; repariert ein laufender Heal währenddessen, trägt die Vorbereitung die
    /// alte Revision (und die Ansicht verwirft die Zahl), nicht die neue. Rot: die Revision erst nach den Lesungen lesen.
    @Test func theHealRevisionOfThePreparationIsTakenBeforeTheCount() async throws {
        let key = SeriesDirectoryHealCoordinator.revisionKey
        let before = UserDefaults.standard.integer(forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key) }
        let prepared = try await SourceSwitchPreparation.$countFault.withValue({ UserDefaults.standard.set(before + 7, forKey: key) }, operation: {
            try await prepare(grouping)
        })
        #expect(prepared.series.count?.scope.healRevision == before, "die Revision vor der Lesung")
        #expect(prepared.series.identity.seriesHealRevision == before)
        #expect(UserDefaults.standard.integer(forKey: key) == before + 7)
    }

    /// VZ4: Scheitert **nur** die Zählung, bleibt die Vorbereitung gültig, der Wechsel läuft weiter (kein Wurf); es gibt dann nur keine
    /// vorbereitete Zahl (`nil`), die Ansicht zählt selbst. Ein Abbruch wird weitergereicht. Rot: den Fehlerzweig von `titleCount` werfen
    /// lassen.
    @Test func vz4ACountFailureKeepsThePreparationButNoCountAndACancellationPropagates() async throws {
        let prepared = try await SourceSwitchPreparation.$countFault.withValue({ throw CountFailure() }, operation: {
            try await prepare(grouping)
        })
        #expect(prepared.films.count == nil && !prepared.films.groups.isEmpty, "Kategorien bleiben, nur die Zahl fehlt")
        #expect(prepared.catalog(for: .vod) == nil, "ohne Zahl kein vorbereiteter Stand für die Ansicht")
        await #expect(throws: CancellationError.self) {
            try await SourceSwitchPreparation.$countFault.withValue({ throw CancellationError() }, operation: { try await prepare(grouping) })
        }
    }
}
#endif

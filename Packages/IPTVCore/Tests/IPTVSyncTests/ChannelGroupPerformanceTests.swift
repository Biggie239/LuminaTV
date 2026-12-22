import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Die beiden Zeitschranken des Gruppen-Verzeichnisses (B-415) — bewusst **außerhalb** des
/// normalen Laufs (B-692).
///
/// **Warum sie aus `ChannelGroupMaintenanceTests` herausgezogen sind.** Beide behaupten eine
/// Obergrenze in Sekunden. Swift Testing führt die Tests eines Ziels standardmäßig nebenläufig
/// aus, das Testskript schaltet nur die Testziele hintereinander — die Uhr dieser beiden Tests
/// lief also gegen eine Maschine, die gleichzeitig den Rest des Pakets rechnete. Belegt am
/// 2026-08-10: Der Selbstheilungs-Scan brauchte unter Paketlast 7,72 statt der zugesagten 5
/// Sekunden, einzeln lief er grün. Eine Messung, bei der zwei Dinge gleichzeitig anders sind,
/// belegt nichts.
///
/// **Warum die Grenzen NICHT angehoben wurden.** Eine hochgesetzte Schranke bewacht nichts mehr;
/// sie hätte den Fehlalarm gegen ein stilles Verschweigen echter Verlangsamung getauscht. Die
/// Zahlen bleiben unverändert, nur der Zeitpunkt der Messung ändert sich.
///
/// **Wie das Ausklinken gemacht ist — und warum NICHT über eine Umgebungsvariable.** Der
/// naheliegende Weg wäre `.enabled(if: ProcessInfo…environment["IPTV_MEASURE"] != nil)` gewesen,
/// wie ihn `CatalogGenerationIndexMeasurementTests` bereits benutzt. **Dieser Weg funktioniert in
/// diesem Projekt nicht:** Am 2026-08-10 gegengeprüft, erreicht die Variable den Testprozess im
/// Simulator auf keinem der Wege — weder als vorangestellte Variable noch über `TEST_RUNNER_…`
/// noch über `SIMCTL_CHILD_…`. Die vier Messläufe jener Datei sind seit ihrer Einführung
/// **immer** übersprungen worden; der Befund steht als eigener Backlog-Punkt.
///
/// Ausgeklinkt wird deshalb über den Testlauf selbst: Das Testskript schließt diese Suite mit
/// `-skip-testing` aus. Das ist ein Filter auf der Kommandozeile und braucht keine Variable, die
/// unterwegs verloren gehen kann.
///
/// **Was das kostet.** Die Schranken bewachen nicht mehr jeden Lauf. Sie sind bei jeder Änderung
/// an `ChannelGroupDirectory`, am Gruppen-Schreibpfad oder an den Indizes zu wiederholen:
///
/// ```
/// xcodebuild test … -only-testing:IPTVSyncTests/ChannelGroupPerformanceTests
/// ```
///
/// `.serialized` hält zusätzlich die beiden Läufe dieser Datei auseinander, damit sie sich bei
/// genau diesem Aufruf nicht gegenseitig messen.
@Suite(.serialized)
struct ChannelGroupPerformanceTests {

    /// B-415 — Perf-Beleg für den REGULÄREN Lesepfad: nach einem normalen Import (Gruppen-Zeilen
    /// bereits vorberechnet, siehe `replaceChannelsUnscopedBuildsGroupCountsAcrossMixedKinds`)
    /// liest `liveGroups` NUR die kleine `CachedChannelGroup`-Tabelle — die reale Playlist aus dem
    /// Gerätetest trägt 138k `.live`-Einträge, hier konservativ mit 50k geprüft (Muster:
    /// `SourceImporterM3UTests.importM3U50kChannels…`). Die Insert-Phase (inkl. Gruppen-Pflege)
    /// läuft außerhalb der Messung — gemessen wird NUR der Lesepfad, der klar unter einer Sekunde
    /// bleiben muss (er liest O(Gruppen), nicht O(Kanäle)).
    @Test func liveGroupsHandles50kChannelsWellUnderOneSecondViaPrecomputedTable() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let dtos = (0..<50_000).map {
            CachedChannelDTO(streamID: "\($0)", name: "Channel \($0)", groupTitle: "Group \($0 % 20)", kind: .live)
        }
        try await repo.replaceChannels(sourceID: sourceID, dtos)

        let duration = try await ContinuousClock().measure {
            let groups = try await repo.liveGroups(sourceIDs: [sourceID], locks: .off)
            #expect(groups.count == 20)
            #expect(groups.allSatisfy { $0.channelCount == 2_500 })
        }
        #expect(duration < .seconds(1))
    }

    /// B-415 — separater, dokumentiert großzügigerer Test für den SELBSTHEILUNGS-Scan: eine
    /// Bestands-Quelle mit 50k `.live`-Kanälen OHNE Gruppen-Zeilen (Kanäle direkt über einen
    /// rohen `ModelContext` eingefügt, am Gruppen-Pflege-Pfad vorbei — simuliert einen Import vor
    /// Einführung von `CachedChannelGroup`). Budget bewusst 5s statt 1s: dieser Pfad läuft nur
    /// EINMAL pro Quelle (danach persistiert, siehe
    /// `liveGroupsSelfHealsWhenChannelsExistButGroupsDoNotYet`) und ist auf einem Debug-Simulator-
    /// Build gemessen — keine Zusage für Produktions-Hardware, nur eine Obergrenze gegen eine
    /// erneute Verlangsamung dieses Einmal-Scans.
    @Test func liveGroupsSelfHealingScanCompletesWithin5SecondsFor50kChannels() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let legacyContext = ModelContext(container)
        for index in 0..<50_000 {
            legacyContext.insert(CachedChannel(
                streamID: "\(index)", name: "Channel \(index)", groupTitle: "Group \(index % 20)",
                kind: .live, sourceID: sourceID
            ))
        }
        try legacyContext.save()

        let duration = try await ContinuousClock().measure {
            let groups = try await repo.liveGroups(sourceIDs: [sourceID], locks: .off)
            #expect(groups.count == 20)
            #expect(groups.allSatisfy { $0.channelCount == 2_500 })
        }
        #expect(duration < .seconds(5))
    }
}

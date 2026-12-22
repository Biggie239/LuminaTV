import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-609: Solange ein Import läuft, darf KEIN Heil-Pfad
/// abgeleitete Zeilen dieser Quelle persistieren.
///
/// Der Import löscht die alten Kanäle und schreibt die neuen erst nach und nach. Ein Healer, der
/// diesen Zwischenstand festschreibt, kann NACH dem Import fertig werden und dessen korrekte
/// Zähler mit unvollständigen überschreiben — und das überlebt einen ansonsten ERFOLGREICHEN
/// Import. Deshalb sitzt die Sperre an der Mutation (`ImportActivityRegistry`), nicht am
/// Auslöser: Der Gruppen-Heal hat gar keinen Coordinator, er liegt synchron im Lesepfad.
///
/// Jeder Test benutzt eigene `sourceID`s — die Registry ist danach gekeyt, parallele Tests
/// stören sich also nicht.
@Suite struct ImportActivityGateTests {
    private func seedChannels(
        container: ModelContainer, sourceID: UUID, kind: ChannelKind, groups: [String: Int]
    ) throws {
        let context = ModelContext(container)
        var order = 0
        for (group, count) in groups.sorted(by: { $0.key < $1.key }) {
            for index in 0..<count {
                context.insert(CachedChannel(
                    streamID: "\(group)-\(index)", name: "\(group) \(index)", logoURL: nil,
                    groupTitle: group, kind: kind, sourceID: sourceID,
                    normalizedStreamKey: "key-\(group)-\(index)", importOrder: order
                ))
                order += 1
            }
        }
        try context.save()
    }

    private func persistedGroupRowCount(container: ModelContainer, sourceID: UUID) throws -> Int {
        let context = ModelContext(container)
        return try context.fetch(FetchDescriptor<CachedChannelGroup>(
            predicate: #Predicate { $0.sourceID == sourceID }
        )).count
    }

    /// **Überlappende Importe derselben Quelle**. `SourceImporter` ist
    /// `public` und `Sendable` und verbietet nebenläufige Aufrufe nicht. Mit einer Menge statt
    /// eines Zählers hätte der zuerst fertige Import das Fenster geschlossen, während der zweite
    /// noch schreibt — und ab da hätten die Sperren „kein Import aktiv" gemeldet.
    @Test func registryCountsOverlappingImportsPerSource() async throws {
        let registry = ImportActivityRegistry()
        let sourceID = UUID()

        registry.begin(sourceID: sourceID)
        registry.begin(sourceID: sourceID)
        #expect(registry.isImporting(sourceID: sourceID) == true)

        // Der erste Import ist fertig — der zweite schreibt noch.
        registry.end(sourceID: sourceID)
        #expect(registry.isImporting(sourceID: sourceID) == true)

        registry.end(sourceID: sourceID)
        #expect(registry.isImporting(sourceID: sourceID) == false)
    }

    /// Ein `end` ohne passendes `begin` darf den Zähler nicht unter null drücken — sonst
    /// schlösse ein doppeltes `end` das Fenster eines noch laufenden Imports.
    @Test func unmatchedEndCannotCloseALaterWindow() async throws {
        let registry = ImportActivityRegistry()
        let sourceID = UUID()

        registry.end(sourceID: sourceID)
        registry.end(sourceID: sourceID)

        registry.begin(sourceID: sourceID)
        #expect(registry.isImporting(sourceID: sourceID) == true)
        registry.end(sourceID: sourceID)
        #expect(registry.isImporting(sourceID: sourceID) == false)
    }

    /// Quellen sind unabhängig — ein Import blockiert nie eine andere Quelle.
    @Test func registryKeepsSourcesIndependent() async throws {
        let registry = ImportActivityRegistry()
        let first = UUID()
        let second = UUID()

        registry.begin(sourceID: first)
        #expect(registry.isImporting(sourceID: first) == true)
        #expect(registry.isImporting(sourceID: second) == false)
        registry.end(sourceID: first)
        #expect(registry.isImporting(sourceID: first) == false)
    }

    /// **Die vier Verschachtelungen**. Eine Momentaufnahme am Ende („läuft
    /// gerade ein Import?") ist blind für einen Import, der komplett INNERHALB des Scans lag.
    /// Deshalb vergleicht der Commit eine Epoche, die bei `begin` UND bei `end` steigt.
    @Test func scanTokenDetectsEveryOverlapShape() async throws {
        let registry = ImportActivityRegistry()

        // ① Import beginnt und endet vollständig im Scan — der Fall, den die alte Prüfung übersah.
        let a = UUID()
        var token = registry.beginScan(sourceID: a)
        registry.begin(sourceID: a)
        registry.end(sourceID: a)
        #expect(registry.mayCommit(token) == false)

        // ② Import beginnt im Scan und läuft noch.
        let b = UUID()
        token = registry.beginScan(sourceID: b)
        registry.begin(sourceID: b)
        #expect(registry.mayCommit(token) == false)

        // ③ Import lief bei Scan-Start und endet vor dem Commit.
        let c = UUID()
        registry.begin(sourceID: c)
        token = registry.beginScan(sourceID: c)
        registry.end(sourceID: c)
        #expect(registry.mayCommit(token) == false)

        // ④ Import lief bei Scan-Start und läuft noch.
        let d = UUID()
        registry.begin(sourceID: d)
        token = registry.beginScan(sourceID: d)
        #expect(registry.mayCommit(token) == false)

        // Und der ungestörte Fall darf schreiben.
        let e = UUID()
        token = registry.beginScan(sourceID: e)
        #expect(registry.mayCommit(token) == true)
    }

    /// Die Epoche darf nicht zurückgesetzt werden, wenn der letzte Import einer Quelle endet —
    /// sonst vergliche ein alter Token gegen einen frischen Anfangswert und käme durch.
    @Test func epochSurvivesTheLastImportOfASource() async throws {
        let registry = ImportActivityRegistry()
        let sourceID = UUID()

        let token = registry.beginScan(sourceID: sourceID)
        registry.begin(sourceID: sourceID)
        registry.end(sourceID: sourceID)
        #expect(registry.isImporting(sourceID: sourceID) == false)
        #expect(registry.mayCommit(token) == false)
    }

    /// **Am echten Heal.** Der Scan sammelt aus dem alten Bestand, ein
    /// vollständiger Import läuft dazwischen durch, und erst danach kommt der Commit. Vorher
    /// hätte der Heal die frisch geschriebenen Zähler mit den veralteten überschrieben.
    ///
    /// Deterministisch ohne Timing: Der Test hängt sich zwischen Sammeln und Schreiben ein —
    /// über einen Test-Seam, nicht über einen Haltepunkt im Produktivpfad.
    @Test func groupHealDiscardsScanThatAnImportOverlapped() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        // Alter Bestand, den der Scan sieht.
        try seedChannels(container: container, sourceID: sourceID, kind: .live, groups: ["Alt": 5])

        let result = try await repo.healInTwoStepsForTest(sourceID: sourceID, kind: .live) {
            // Zwischen Scan und Commit läuft ein kompletter Import durch und schreibt seinen
            // eigenen, korrekten Stand.
            ImportActivityRegistry.shared.begin(sourceID: sourceID)
            let context = ModelContext(container)
            context.insert(CachedChannelGroup(
                sourceID: sourceID, kind: .live, groupTitle: "Neu", channelCount: 2
            ))
            try? context.save()
            ImportActivityRegistry.shared.end(sourceID: sourceID)
        }

        // Der Heal hat NICHT geschrieben — die Zeile des Imports steht unangetastet …
        let context = ModelContext(container)
        let rows = try context.fetch(FetchDescriptor<CachedChannelGroup>(
            predicate: #Predicate { $0.sourceID == sourceID }
        ))
        #expect(rows.map(\.groupTitle) == ["Neu"])
        #expect(rows.map(\.channelCount) == [2])
        // … und geliefert wird der frische Stand aus dem Store, nicht die veraltete Scan-Zahl.
        #expect(result.map(\.groupTitle) == ["Neu"])
    }

    /// Die Verschärfung des Falls darüber: Der dazwischenkommende
    /// Import **schaltet die Generation um**. Der Ausweichzweig darf dann nicht mehr die
    /// Generation von vor dem Scan filtern — die ist genau die eine, die sicher nicht mehr gilt.
    ///
    /// Der Bestand ist bewusst so gebaut, dass ein Rückfall auf die alte Generation und ein
    /// Rückfall auf die Scan-Zahlen zu **verschiedenen** Ergebnissen führen: Es gibt eine alte
    /// Gruppenzeile derselben Quelle, die weiterhin im Store liegt. Ein Zweig, der auf der alten
    /// Generation filtert, lieferte „Alt" — und das sähe wie ein plausibles Ergebnis aus.
    @Test func groupHealFallbackFollowsTheGenerationSwitch() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        let neueGeneration = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try seedChannels(container: container, sourceID: sourceID, kind: .live, groups: ["Alt": 5])
        // Eine ungestempelte Gruppenzeile aus der Zeit vor dem Umschwenk — die Falle.
        let vorher = ModelContext(container)
        vorher.insert(CachedChannelGroup(
            sourceID: sourceID, kind: .live, groupTitle: "Alt", channelCount: 5
        ))
        try vorher.save()

        let result = try await repo.healInTwoStepsForTest(sourceID: sourceID, kind: .live) {
            ImportActivityRegistry.shared.begin(sourceID: sourceID)
            let context = ModelContext(container)
            // Erst der Inhalt, dann der Marker — dieselbe Phasenordnung wie im Schreibpfad.
            context.insert(CachedChannelGroup(
                sourceID: sourceID, kind: .live, groupTitle: "Neu", channelCount: 2,
                generation: neueGeneration
            ))
            let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date())
            meta.setActiveChannelGeneration(neueGeneration, for: .live)
            context.insert(meta)
            try? context.save()
            ImportActivityRegistry.shared.end(sourceID: sourceID)
        }

        #expect(
            result.map(\.groupTitle) == ["Neu"],
            "der Ausweichzweig muss dem Umschwenk folgen statt auf der Scan-Generation zu filtern"
        )
        #expect(result.map(\.channelCount) == [2])
    }

    /// Gegenstück: Kam kein Import dazwischen, schreibt der Heal ganz normal.
    @Test func groupHealCommitsWhenNoImportOverlapped() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try seedChannels(container: container, sourceID: sourceID, kind: .live, groups: ["Alt": 5])

        _ = try await repo.healInTwoStepsForTest(sourceID: sourceID, kind: .live) {}

        let context = ModelContext(container)
        let rows = try context.fetch(FetchDescriptor<CachedChannelGroup>(
            predicate: #Predicate { $0.sourceID == sourceID }
        ))
        #expect(rows.map(\.groupTitle) == ["Alt"])
        #expect(rows.map(\.channelCount) == [5])
    }

    /// Kern des Fixes: Im offenen Import-Fenster liefert der Gruppen-Heal zwar Ergebnisse — die
    /// Oberfläche bleibt also bedienbar, das Zapping läuft weiter —, schreibt sie aber NICHT.
    @Test func groupHealComputesButDoesNotPersistDuringImport() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try seedChannels(
            container: container, sourceID: sourceID, kind: .live,
            groups: ["Nachrichten": 3, "Sport": 2]
        )

        ImportActivityRegistry.shared.begin(sourceID: sourceID)
        defer { ImportActivityRegistry.shared.end(sourceID: sourceID) }

        let summaries = try await repo.groups(sourceIDs: [sourceID], kind: .live, locks: .off)
        // Berechnet und geliefert …
        #expect(summaries.map(\.groupTitle) == ["Nachrichten", "Sport"])
        #expect(summaries.map(\.channelCount) == [3, 2])
        // … aber nichts in den Store geschrieben.
        #expect(try persistedGroupRowCount(container: container, sourceID: sourceID) == 0)
    }

    /// Ohne offenes Fenster bleibt das Bestandsverhalten unverändert: Der Heal persistiert.
    @Test func groupHealPersistsWhenNoImportIsRunning() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try seedChannels(
            container: container, sourceID: sourceID, kind: .live,
            groups: ["Nachrichten": 3, "Sport": 2]
        )

        _ = try await repo.groups(sourceIDs: [sourceID], kind: .live, locks: .off)
        #expect(try persistedGroupRowCount(container: container, sourceID: sourceID) == 2)
    }

    /// End-zu-End-Regression für die Reihenfolge, die real auftritt: Heal im Fenster, danach
    /// schreibt der Import, danach liest jemand — die Zähler müssen die des Imports sein.
    ///
    /// **Ehrliche Einordnung:** Dieser Test allein BEWEIST die Sperre nicht. In der Gegenprobe
    /// (beide Sperren ausgebaut) bleibt er grün, weil `replaceChannels` die Gruppenzeilen am
    /// Ende ohnehin neu schreibt und der Heal hier sequenziell davor liegt. Die echte
    /// Verzahnung — Heal-Scan läuft, Import schreibt fertig, Heal persistiert DANACH — ließe
    /// sich nur mit einem Haltepunkt mitten im Produktivpfad herstellen, und den einzubauen wäre
    /// teurer als das Restrisiko. Den Beweis führen deshalb
    /// `groupHealComputesButDoesNotPersistDuringImport` und `seriesHealDoesNotStampDuringImport`
    /// (beide fallen ohne ihre Sperre); dieser Test sichert den erwarteten Endzustand ab.
    @Test func healDuringImportDoesNotOverwriteFinalImportCounts() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        // Teilbestand, wie er mitten im Import auf der Platte liegt.
        try seedChannels(container: container, sourceID: sourceID, kind: .live, groups: ["Nachrichten": 1])

        ImportActivityRegistry.shared.begin(sourceID: sourceID)
        _ = try await repo.groups(sourceIDs: [sourceID], kind: .live, locks: .off)
        // Der Import schreibt jetzt seinen vollständigen Stand.
        try await repo.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(streamID: "n1", name: "Sender 1", groupTitle: "Nachrichten", kind: .live),
            CachedChannelDTO(streamID: "n2", name: "Sender 2", groupTitle: "Nachrichten", kind: .live),
            CachedChannelDTO(streamID: "s1", name: "Sport 1", groupTitle: "Sport", kind: .live)
        ])
        ImportActivityRegistry.shared.end(sourceID: sourceID)

        let after = try await repo.groups(sourceIDs: [sourceID], kind: .live, locks: .off)
        #expect(after.map(\.groupTitle) == ["Nachrichten", "Sport"])
        #expect(after.map(\.channelCount) == [2, 1])
    }

    /// Die Serien-Heilung muss dieselbe Sperre respektieren — und zwar in ihr selbst, nicht nur
    /// im Coordinator. Auch der öffentliche Einstieg `healSeriesDirectoryIfNeeded(sourceIDs:)`
    /// umgeht den Coordinator; die Zusicherung darf nicht daran hängen, wer die Heilung anstößt.
    /// (Seit B-615 stößt sie kein Lesepfad mehr an — geprüft in `SeriesDirectoryHealSkipTests`.)
    @Test func seriesHealDoesNotStampDuringImport() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let context = ModelContext(container)
        context.insert(CachedChannel(
            streamID: "e1", name: "Serie A S01E01", logoURL: nil,
            groupTitle: "Serien Top", kind: .series, sourceID: sourceID,
            normalizedStreamKey: "key-e1", importOrder: 0
        ))
        try context.save()
        #expect(try await repo.needsSeriesDirectoryHeal(sourceID: sourceID) == true)

        ImportActivityRegistry.shared.begin(sourceID: sourceID)
        // Der ausdrückliche Heil-Auftrag — genau der Weg, der den Coordinator umgeht.
        try await repo.healSeriesDirectoryIfNeeded(sourceIDs: [sourceID])
        #expect(try await repo.needsSeriesDirectoryHeal(sourceID: sourceID) == true)

        ImportActivityRegistry.shared.end(sourceID: sourceID)
        try await repo.healSeriesDirectoryIfNeeded(sourceIDs: [sourceID])
        #expect(try await repo.needsSeriesDirectoryHeal(sourceID: sourceID) == false)
    }
}

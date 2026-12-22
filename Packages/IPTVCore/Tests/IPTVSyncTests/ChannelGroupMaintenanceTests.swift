import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Tests für die schreib-seitige Pflege des `CachedChannelGroup`-Aggregat-Caches (B-415) und den
/// Selbstheilungs-Pfad für Bestands-Installationen. Read-API-Korrektheit (`liveGroups`/
/// `liveChannels`) deckt `ChannelGroupDirectoryTests.swift` ab — eigene Datei hier, weil ein
/// Read-Time-Scan über den vollen `.live`-Bestand sich als zu langsam erwiesen hat (siehe Doku an
/// `ChannelGroupDirectory.swift`) und die Gruppen-Summen seitdem beim Schreiben vorberechnet
/// werden.
@Suite struct ChannelGroupMaintenanceTests {
    // MARK: - CachedChannelGroup-Pflege beim Schreiben

    /// Ungescopte Überladung: `channels` kann gemischte Kinds tragen (M3U-Import nach der
    /// B-415-Heuristik) — die Gruppen-Tabelle wird für ALLE Kinds dieser Quelle aus dem einen
    /// DTO-Array aufgebaut.
    @Test func replaceChannelsUnscopedBuildsGroupCountsAcrossMixedKinds() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(sourceID: sourceID, [
            CachedChannelDTO(streamID: "l1", name: "Das Erste", groupTitle: "DE", kind: .live),
            CachedChannelDTO(streamID: "l2", name: "ZDF", groupTitle: "DE", kind: .live),
            CachedChannelDTO(streamID: "v1", name: "Der Film", groupTitle: "VOD", kind: .vod),
            CachedChannelDTO(streamID: "s1", name: "Breaking Bad S01E01", groupTitle: nil, kind: .series),
        ])

        let liveGroups = try await repo.liveGroups(sourceIDs: [sourceID], locks: .off)
        #expect(liveGroups == [ChannelGroupSummary(sourceID: sourceID, groupTitle: "DE", channelCount: 2)])
    }

    /// Verteidigung in der Tiefe: `ImportMapping.normalizedGroupTitle`
    /// normalisiert seit diesem Fix an der Quelle, aber `replaceChannelGroups` faltet zusätzlich
    /// selbst — falls ein DTO ausnahmsweise mit `groupTitle == ""` ankommt (z.B. ein künftiger
    /// Mapper, der die Normalisierung vergisst), darf daraus kein separater Leer-Bucket entstehen.
    @Test func replaceChannelGroupsFoldsEmptyAndNilGroupTitleIntoOneBucket() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(streamID: "l1", name: "Kanal 1", groupTitle: nil, kind: .live),
            CachedChannelDTO(streamID: "l2", name: "Kanal 2", groupTitle: "", kind: .live)
        ])

        let groups = try await repo.liveGroups(sourceIDs: [sourceID], locks: .off)

        #expect(groups == [ChannelGroupSummary(sourceID: sourceID, groupTitle: nil, channelCount: 2)])
    }

    /// Ein erneutes ungescoptes Replace muss die Gruppen-Zeilen ERSETZEN, nicht aufaddieren.
    @Test func replaceChannelsUnscopedReplacesRatherThanAccumulatesGroupCounts() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(sourceID: sourceID, [
            CachedChannelDTO(streamID: "l1", name: "Das Erste", groupTitle: "DE", kind: .live),
            CachedChannelDTO(streamID: "l2", name: "ZDF", groupTitle: "DE", kind: .live),
        ])
        try await repo.replaceChannels(sourceID: sourceID, [
            CachedChannelDTO(streamID: "l1", name: "Das Erste", groupTitle: "DE", kind: .live),
        ])

        let groups = try await repo.liveGroups(sourceIDs: [sourceID], locks: .off)
        #expect(groups == [ChannelGroupSummary(sourceID: sourceID, groupTitle: "DE", channelCount: 1)])
    }

    /// Kind-gescopte Überladung: ein erneutes `.vod`-Replace darf die `.live`-Gruppen derselben
    /// Quelle nicht anfassen — dieselbe Garantie wie
    /// `ChannelCacheRepositoryTests.replaceChannelsKindScopedLeavesOtherKindsOfSameSourceUntouched`
    /// auf der Kanal-Ebene, hier für die Gruppen-Ebene.
    @Test func replaceChannelsKindScopedLeavesOtherKindGroupsUntouched() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(streamID: "l1", name: "Das Erste", groupTitle: "DE", kind: .live),
        ])
        try await repo.replaceChannels(sourceID: sourceID, kind: .vod, [
            CachedChannelDTO(streamID: "v1", name: "Film A", groupTitle: "Action", kind: .vod),
        ])
        // Erneutes .vod-Replace mit anderem Gruppen-Titel — .live-Gruppe muss unverändert bleiben.
        try await repo.replaceChannels(sourceID: sourceID, kind: .vod, [
            CachedChannelDTO(streamID: "v2", name: "Film B", groupTitle: "Drama", kind: .vod),
        ])

        let liveGroups = try await repo.liveGroups(sourceIDs: [sourceID], locks: .off)
        #expect(liveGroups == [ChannelGroupSummary(sourceID: sourceID, groupTitle: "DE", channelCount: 1)])

        // Gruppen-Tabelle direkt prüfen: .vod hat nur noch „Drama", nicht mehr „Action".
        let ctx = ModelContext(container)
        let vodGroups = try ctx.fetch(FetchDescriptor<CachedChannelGroup>(
            predicate: #Predicate<CachedChannelGroup> { $0.sourceID == sourceID && $0.kindRawValue == "vod" }
        ))
        #expect(vodGroups.map(\.groupTitle) == ["Drama"])
    }

    @Test func removeAllClearsChannelGroupsForSourceOnly() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceA = UUID()
        try seedSource(sourceID: sourceA, in: container)
        let sourceB = UUID()
        try seedSource(sourceID: sourceB, in: container)

        try await repo.replaceChannels(sourceID: sourceA, kind: .live, [
            CachedChannelDTO(streamID: "a1", name: "A1", groupTitle: "DE", kind: .live),
        ])
        try await repo.replaceChannels(sourceID: sourceB, kind: .live, [
            CachedChannelDTO(streamID: "b1", name: "B1", groupTitle: "DE", kind: .live),
        ])

        try await repo.removeAll(sourceID: sourceA)

        let ctx = ModelContext(container)
        let remainingForA = try ctx.fetchCount(FetchDescriptor<CachedChannelGroup>(
            predicate: #Predicate<CachedChannelGroup> { $0.sourceID == sourceA }
        ))
        #expect(remainingForA == 0)
        let expected = [ChannelGroupSummary(sourceID: sourceB, groupTitle: "DE", channelCount: 1)]
        #expect(try await repo.liveGroups(sourceIDs: [sourceB], locks: .off) == expected)
    }

    // MARK: - Selbstheilung (Bestands-Installationen ohne Gruppen-Zeilen)

    /// Simuliert eine Quelle, die VOR Einführung von `CachedChannelGroup` importiert wurde: Kanäle
    /// werden über einen rohen `ModelContext` direkt eingefügt (am `ChannelCacheRepository`
    /// vorbei — genau das Szenario, das die Selbstheilung abfangen muss), OHNE passende
    /// Gruppen-Zeilen. `liveGroups` muss den vollen Bestand dieser einen Quelle scannen, korrekt
    /// gruppieren UND die Zeilen persistieren (nicht nur transient zurückgeben).
    @Test func liveGroupsSelfHealsWhenChannelsExistButGroupsDoNotYet() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let legacyContext = ModelContext(container)
        legacyContext.insert(
            CachedChannel(streamID: "l1", name: "Das Erste", groupTitle: "DE", kind: .live, sourceID: sourceID)
        )
        legacyContext.insert(
            CachedChannel(streamID: "l2", name: "ZDF", groupTitle: "DE", kind: .live, sourceID: sourceID)
        )
        legacyContext.insert(
            CachedChannel(streamID: "l3", name: "BBC One", groupTitle: "UK", kind: .live, sourceID: sourceID)
        )
        try legacyContext.save()

        let groups = try await repo.liveGroups(sourceIDs: [sourceID], locks: .off)

        #expect(groups.contains(ChannelGroupSummary(sourceID: sourceID, groupTitle: "DE", channelCount: 2)))
        #expect(groups.contains(ChannelGroupSummary(sourceID: sourceID, groupTitle: "UK", channelCount: 1)))

        // Persistenz: ein unabhängiger Context auf demselben Container sieht die geheilten Zeilen.
        let verifyContext = ModelContext(container)
        let persisted = try verifyContext.fetch(FetchDescriptor<CachedChannelGroup>(
            predicate: #Predicate<CachedChannelGroup> { $0.sourceID == sourceID }
        ))
        #expect(persisted.count == 2)
        #expect(persisted.allSatisfy { $0.kind == .live })
    }

    /// Bestands-Zeilen aus der Zeit vor `ImportMapping.normalizedGroupTitle`
    /// tragen teils `groupTitle == nil`, teils `groupTitle == ""` für denselben „Ohne Gruppe"-
    /// Sammel-Bucket (der M3U-Parser reicht ein leeres `group-title`-Attribut als leeren statt
    /// fehlenden String durch). Die Selbstheilung muss beide beim Zählen in EINEN Bucket falten,
    /// nicht zwei separate `CachedChannelGroup`-Zeilen erzeugen.
    @Test func healFoldsEmptyAndNilGroupTitleIntoOneBucket() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let legacyContext = ModelContext(container)
        legacyContext.insert(
            CachedChannel(streamID: "l1", name: "Kanal 1", groupTitle: nil, kind: .live, sourceID: sourceID)
        )
        legacyContext.insert(
            CachedChannel(streamID: "l2", name: "Kanal 2", groupTitle: "", kind: .live, sourceID: sourceID)
        )
        legacyContext.insert(
            CachedChannel(streamID: "l3", name: "Kanal 3", groupTitle: "DE", kind: .live, sourceID: sourceID)
        )
        try legacyContext.save()

        let groups = try await repo.liveGroups(sourceIDs: [sourceID], locks: .off)

        #expect(groups.count == 2)
        #expect(groups.contains(ChannelGroupSummary(sourceID: sourceID, groupTitle: nil, channelCount: 2)))
        #expect(groups.contains(ChannelGroupSummary(sourceID: sourceID, groupTitle: "DE", channelCount: 1)))
    }

    @Test func liveGroupsSelfHealingSkipsSourceWithNoLiveChannels() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        #expect(try await repo.liveGroups(sourceIDs: [sourceID], locks: .off).isEmpty)
    }

    @Test func liveGroupsSelfHealingOnlyHealsUncoveredSources() async throws {
        // Quelle A hat bereits Gruppen-Zeilen (regulärer Import-Pfad), Quelle B ist „legacy"
        // (Kanäle ohne Gruppen-Zeilen) — beide zusammen angefragt liefern korrekte Ergebnisse für
        // BEIDE, ohne dass die bereits gepflegte Quelle A unnötig neu gescannt wird.
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceA = UUID()
        try seedSource(sourceID: sourceA, in: container)
        let sourceB = UUID()
        try seedSource(sourceID: sourceB, in: container)

        try await repo.replaceChannels(sourceID: sourceA, kind: .live, [
            CachedChannelDTO(streamID: "a1", name: "A1", groupTitle: "DE", kind: .live),
        ])

        let legacyContext = ModelContext(container)
        legacyContext.insert(
            CachedChannel(streamID: "b1", name: "B1", groupTitle: "FR", kind: .live, sourceID: sourceB)
        )
        try legacyContext.save()

        let groups = try await repo.liveGroups(sourceIDs: [sourceA, sourceB], locks: .off)

        #expect(groups.contains(ChannelGroupSummary(sourceID: sourceA, groupTitle: "DE", channelCount: 1)))
        #expect(groups.contains(ChannelGroupSummary(sourceID: sourceB, groupTitle: "FR", channelCount: 1)))
    }

    /// Teil 1 (idempotentes Schreiben): zwei FRISCHE
    /// `ChannelCacheRepository`-Actor-Instanzen desselben Containers (echte, unabhängige
    /// `ModelContext`s — simuliert z.B. `LiveListScreen` + `SourceChannelListView`, die beim
    /// App-Start gleichzeitig dieselbe unversorgte Quelle zum ersten Mal anfragen) heilen
    /// dieselbe (sourceID, kind)-Kombination.
    ///
    /// **Zur Testmethode:** ein ECHTER `async let`-Wettlauf über `groups(sourceIDs:kind:)` auf
    /// zwei Actor-Instanzen wurde geprüft, hing aber auf diesem Toolchain-Stand reproduzierbar
    /// (zweimal beobachtet: einmal Verbindungsabbruch, einmal 600s-Timeout beim Diagnose-Sammeln
    /// — mutmaßlich Thread-Starvation, wenn zwei `@ModelActor`-Instanzen gleichzeitig synchron
    /// gegen denselben `ModelContainer`-Store schreiben, siehe SwiftData/Core-Data-Store-Locking).
    /// Ein hängender Test ist schlechter als ein deterministischer — dieser Test erzwingt deshalb
    /// über den `healForTest`-Seam (Muster `FavoriteRepository.insertForTest`) das WORST-CASE-
    /// Ergebnis eines echten Rennens (BEIDE Läufe kommen tatsächlich bis Insert+Save), OHNE auf
    /// eine reale Thread-Verzahnung angewiesen zu sein: sequenziell aufgerufen, aber jeder Aufruf
    /// ignoriert (test-seam-bedingt) den „bereits versorgt"-Kurzschluss, den ein echtes Rennen
    /// durch die Timing-Lücke ebenfalls umgehen würde.
    @Test func healForTestTwiceOnSeparateActorInstancesConvergesToOneRowSetPerGroup() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let legacyContext = ModelContext(container)
        legacyContext.insert(
            CachedChannel(streamID: "l1", name: "Das Erste", groupTitle: "DE", kind: .live, sourceID: sourceID)
        )
        legacyContext.insert(
            CachedChannel(streamID: "l2", name: "ZDF", groupTitle: "DE", kind: .live, sourceID: sourceID)
        )
        legacyContext.insert(
            CachedChannel(streamID: "l3", name: "BBC One", groupTitle: "UK", kind: .live, sourceID: sourceID)
        )
        try legacyContext.save()

        let repoA = ChannelCacheRepository.make(modelContainer: container)
        let repoB = ChannelCacheRepository.make(modelContainer: container)

        // Beide Läufe scannen denselben, zu diesem Zeitpunkt noch unveränderten Kanal-Bestand —
        // exakt das, was zwei ECHT gleichzeitige Heilungs-Läufe ebenfalls sähen (keiner der
        // beiden hat die Zeilen des jeweils anderen gesehen, als er zu scannen begann).
        let resultA = try await repoA.healForTest(sourceID: sourceID, kind: .live)
        let resultB = try await repoB.healForTest(sourceID: sourceID, kind: .live)

        // Dictionary-Vergleich statt Array-Gleichheit: `heal` sortiert NICHT (nur `groups` tut das
        // über `groupSummaryIsOrderedBefore`) — die Dictionary-Iterationsreihenfolge in `heal`s
        // Zähl-Schleife ist nicht deterministisch garantiert.
        let expectedCounts: [String?: Int] = ["DE": 2, "UK": 1]
        #expect(Dictionary(uniqueKeysWithValues: resultA.map { ($0.groupTitle, $0.channelCount) }) == expectedCounts)
        #expect(Dictionary(uniqueKeysWithValues: resultB.map { ($0.groupTitle, $0.channelCount) }) == expectedCounts)

        // Persistenz: KEINE doppelten `CachedChannelGroup`-Zeilen im Store — der zweite Heal-Lauf
        // hat den ersten (idempotent) ersetzt, nicht daneben eingefügt.
        let verifyContext = ModelContext(container)
        let persisted = try verifyContext.fetch(FetchDescriptor<CachedChannelGroup>(
            predicate: #Predicate<CachedChannelGroup> { $0.sourceID == sourceID }
        ))
        #expect(persisted.count == 2)
    }

    /// Teil 2 (defensive Lese-Dedup): selbst wenn (aus welchem
    /// Grund auch immer, z.B. ein enges Zeitfenster zwischen zwei ECHT gleichzeitigen Läufen, das
    /// der Fix in Teil 1 nicht vollständig schließt) doppelte `CachedChannelGroup`-Zeilen für
    /// dieselbe (sourceID, groupTitle) im Store landen, darf `groups(sourceIDs:kind:)` sie NICHT
    /// als zwei separate Summen zurückgeben (doppelte `ForEach`-IDs in der UI). Die Duplikat-Zeile
    /// wird hier direkt über einen rohen `ModelContext` eingefügt (am Heal-Pfad vorbei) — simuliert
    /// den Zustand NACH einem Rennen, unabhängig davon, wie es entstanden ist.
    @Test func groupsDeduplicatesDuplicateGroupRowsOnRead() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(sourceID: sourceID, kind: .live, [
            CachedChannelDTO(streamID: "l1", name: "Das Erste", groupTitle: "DE", kind: .live),
            CachedChannelDTO(streamID: "l2", name: "ZDF", groupTitle: "DE", kind: .live)
        ])

        // Duplikat-Zeile für dieselbe (sourceID, groupTitle) direkt einfügen — am regulären
        // Schreib-Pfad vorbei, simuliert einen bereits entstandenen Duplikat-Zustand.
        let rawContext = ModelContext(container)
        rawContext.insert(CachedChannelGroup(sourceID: sourceID, kind: .live, groupTitle: "DE", channelCount: 2))
        try rawContext.save()

        let verifyContext = ModelContext(container)
        let rowCountBeforeRead = try verifyContext.fetchCount(FetchDescriptor<CachedChannelGroup>(
            predicate: #Predicate<CachedChannelGroup> { $0.sourceID == sourceID }
        ))
        #expect(rowCountBeforeRead == 2, "Testaufbau: zwei physische Zeilen für dieselbe Gruppe müssen existieren")

        let groups = try await repo.groups(sourceIDs: [sourceID], kind: .live, locks: .off)

        #expect(groups == [ChannelGroupSummary(sourceID: sourceID, groupTitle: "DE", channelCount: 2)])
    }

    // MARK: - Perf
    //
    // B-692: Die beiden Zeitschranken dieses Bereichs stehen seit dem 2026-08-10 in
    // `ChannelGroupPerformanceTests`. Sie behaupten Sekunden und maßen unter der Nebenläufigkeit
    // des Testziels die Auslastung der Maschine mit. Die Grenzen selbst sind unverändert.
    //
    // Ausgeklinkt wird über den Lauf, NICHT über einen Umgebungsschalter: Das Testskript
    // schließt die Suite aus, gezielt läuft sie per `-only-testing`. Die Begründung — der
    // `IPTV_MEASURE`-Weg erreicht den Testprozess nachweislich nicht — steht am Kopf der neuen
    // Datei und als B-704 im Backlog.
}

import Foundation
import SwiftData
import Testing
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-908 P6-5-1 (Plan §30.d BN7, §30.e R10): Der Katalog-Kopf in Betriebsart. Betriebsart und Tor-Generation gehören in
/// Memo-Schlüssel und gespeicherte Bühne; der Scan bekommt die Betriebsart, die Kennungen reichen bis in die Rangfolge; der
/// Aufbau übernimmt sein Ergebnis nur unter demselben Auslöser. Kein Netz, keine Wartezeiten; alle Fixtures erfunden.
@MainActor
struct CatalogHeroTitleListHostedTests {
    private let bed = HeroStoreBed()

    private func grouping(generation: Int = 0) -> TitleListMode {
        TitleListMode(isGrouping: true, gate: .init(isOpen: true, generation: generation))
    }

    private func seed(_ container: ModelContainer, sourceID: UUID) throws {
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(
            container, streamID: "a", name: "Film A", sourceID: sourceID, logoURL: "https://anbieter.test/a.jpg"
        )
    }

    private func addB(_ container: ModelContainer, sourceID: UUID) throws {
        try bed.insertMovie(
            container, streamID: "b", name: "Film B", sourceID: sourceID, logoURL: "https://anbieter.test/b.jpg",
            firstSeenDaysAgo: 1
        )
    }

    // MARK: - BN7 Memo

    /// Eine andere Tor-Generation ist ein anderer Memo-Schlüssel (der Scan läuft erneut; ohne Dateilesung, die Datei kennt
    /// die Tor-Generation bewusst nicht). Rot, wenn `titleGate` nicht im Schlüssel steht.
    @Test func bn7AnotherGateGenerationScansAgain() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seedTitles(container, sourceID: sourceID, stampCurrent: true)
        let seen = ScanModes()
        let store = bed.makeStore(container, readStored: { _, _, _ in nil }, readRecentAdditions: { container, scan in
            seen.record(scan.titleMode)
            return try await CatalogHeroStore.scanRecentAdditions(container, scan)
        })
        _ = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [], titleMode: grouping(generation: 1))
        _ = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [], titleMode: grouping(generation: 1))
        #expect(seen.modes.count == 1, "gleiche Generation: Memo")
        _ = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [], titleMode: grouping(generation: 2))
        #expect(seen.modes.count == 2, "andere Generation: neu gebaut")
    }

    /// BN7: Die gespeicherte Bühne einer anderen Betriebsart gilt nicht (neue Instanz, gleiche Datei, kein Memo). Ohne
    /// Betriebsart zwei Plätze, mit Betriebsart ein gebündelter. Rot, wenn `titleBundling` nicht im dauerhaften Schlüssel steht.
    @Test func bn7TheStoredFileOfAnotherModeIsIgnored() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seedTitles(container, sourceID: sourceID, stampCurrent: true)
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let off = await bed.makeStore(container, fileStore: CatalogHeroFileStore(directoryURL: directory))
            .slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        let on = await bed.makeStore(container, fileStore: CatalogHeroFileStore(directoryURL: directory))
            .slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [], titleMode: grouping())
        let offAgain = await bed.makeStore(container, fileStore: CatalogHeroFileStore(directoryURL: directory))
            .slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        #expect(off.count == 2, "ohne Betriebsart: beide Fassungen einzeln")
        #expect(on.count == 1, "andere Betriebsart: Datei gilt nicht, gebündelt")
        #expect(offAgain.count == 2, "die Datei der Betriebsart gilt ohne Betriebsart nicht")
    }

    // MARK: - Stempel zuerst nicht aktuell

    /// Zwei Fassungen eines Titels (Kennung `t:1`) mit Kennungs-Stempel; `current` bestimmt, ob er aktuell ist.
    private func seedTitles(_ container: ModelContainer, sourceID: UUID, stampCurrent: Bool) throws {
        try bed.insertSource(container, id: sourceID)
        let generation = UUID()
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date())
        meta.setActiveChannelGeneration(generation, for: .vod)
        meta.setTitleKeyVersion(stampCurrent ? TitleIdentity.ruleVersion : 0, for: .vod)
        container.mainContext.insert(meta)
        for (id, group, order, days) in [("a", "Frei", 0, 2.0), ("b", "Movies EN", 1, 1.0)] {
            let channel = CachedChannel(
                streamID: id, name: "Moonlit Platform", logoURL: "https://anbieter.test/\(id).jpg", groupTitle: group, kind: .vod,
                sourceID: sourceID, importOrder: order, generation: generation, titleKey: "t:1"
            )
            channel.firstSeenAt = Date().addingTimeInterval(-days * 24 * 3600)
            container.mainContext.insert(channel)
        }
        try container.mainContext.save()
    }

    private func makeStampCurrent(_ container: ModelContainer) throws {
        let meta = try #require(try container.mainContext.fetch(FetchDescriptor<CachedSourceMeta>()).first)
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .vod)
        try container.mainContext.save()
    }

    /// Gleiche Instanz: Wurde die Bühne gebaut, solange der Stempel nicht aktuell war (zwei Plätze, ungebündelt), wird
    /// sie weder gemerkt noch gespeichert; der Aufbau bei aktuellem Stempel bündelt (ein Platz mit zwei Fassungen). Rot, wenn
    /// das ungebündelte Ergebnis wie ein gebündeltes gemerkt wird.
    @Test func anUnbundledStageIsReplacedOnceTheStampIsCurrentInTheSameSession() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seedTitles(container, sourceID: sourceID, stampCurrent: false)
        let store = bed.makeStore(container)
        let first = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [], titleMode: grouping())
        #expect(first.count == 2, "Stempel nicht aktuell: ungebündelt")
        try makeStampCurrent(container)
        let second = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [], titleMode: grouping())
        #expect(second.count == 1, "Stempel aktuell: neu gebaut und gebündelt")
        #expect(second.first.map { slide in
            if case let .movie(versions) = slide.target { return versions.all.count } else { return 0 }
        } == 2)
    }

    /// Über den Neustart: Eine neue Instanz auf derselben Datei findet keine ungebündelte Bühne und bündelt. Rot, wenn
    /// die ungebündelte Bühne in die Datei geschrieben wird.
    @Test func anUnbundledStageIsNotStoredAcrossARestart() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seedTitles(container, sourceID: sourceID, stampCurrent: false)
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = await bed.makeStore(container, fileStore: CatalogHeroFileStore(directoryURL: directory))
            .slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [], titleMode: grouping())
        #expect(first.count == 2)
        try makeStampCurrent(container)
        let restarted = await bed.makeStore(container, fileStore: CatalogHeroFileStore(directoryURL: directory))
            .slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [], titleMode: grouping())
        #expect(restarted.count == 1, "nach dem Neustart gebündelt")
    }

    // MARK: - Scan

    /// Der Scan bekommt die Betriebsart nur, wenn sie bündelt; „aus“ und „nicht übergeben“ sind dasselbe (`nil`). Rot, wenn
    /// die Betriebsart immer oder nie durchgereicht wird.
    @Test(arguments: [0, 1, 2]) func theScanGetsTheModeOnlyWhenGrouping(case caseIndex: Int) async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let seen = ScanModes()
        let store = bed.makeStore(container, readRecentAdditions: { container, scan in
            seen.record(scan.titleMode)
            return try await CatalogHeroStore.scanRecentAdditions(container, scan)
        })
        let mode: TitleListMode? = caseIndex == 0 ? nil
            : caseIndex == 1 ? TitleListMode(isGrouping: false, gate: .init(isOpen: false, generation: 0)) : grouping()
        _ = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [], titleMode: mode)
        #expect(seen.modes.count == 1)
        #expect(seen.modes.first.map { $0 != nil } == (caseIndex == 2), "nur eine bündelnde Betriebsart erreicht den Scan")
    }

    /// Die Kennungen des Scans erreichen die Rangfolge: zwei Fassungen eines Titels ergeben einen Platz mit zwei Fassungen.
    /// Rot, wenn `bundleKeys` nicht an `rank` gehen.
    @Test func theScanKeysReachTheRanking() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        try addB(container, sourceID: sourceID)
        let store = bed.makeStore(container, readRecentAdditions: { container, scan in
            let read = try await CatalogHeroStore.scanRecentAdditions(container, scan)
            let keys = Dictionary(uniqueKeysWithValues: read.additions.allIDs.map { ($0, "t:1") })
            return RecentAdditionsRead(additions: read.additions, generation: read.generation, bundleKeys: keys)
        })
        let slides = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [], titleMode: grouping())
        #expect(slides.count == 1)
        guard case let .movie(versions)? = slides.first?.target else { Issue.record("Film erwartet"); return }
        #expect(Set(versions.all.map(\.streamID)) == ["a", "b"])
    }
}

private extension RecentCatalogAdditions {
    var allIDs: [String] {
        switch self {
        case let .movies(rows), let .xtreamSeries(rows): rows.map(\.id)
        case let .m3uSeries(rows): rows.map(\.id)
        }
    }
}

/// Hält die Betriebsarten, mit denen der Scan gerufen wurde.
@MainActor
private final class ScanModes {
    private(set) var modes: [TitleListMode?] = []
    func record(_ mode: TitleListMode?) { modes.append(mode) }
}

/// B-908 P6-5-1 (Plan §30.b Grundsatz 7): Der Aufbau des Kopfes übernimmt sein Ergebnis nur unter derselben Lese-Epoche
/// und demselben Auslöser. Jede Bedingung steht einzeln; dieselben Bestandteile stehen im Aufgabenschlüssel, damit ein
/// verworfener Lauf einen Nachfolger hat.
@MainActor
struct CatalogHeroAdoptionHostedTests {
    private let source = UUID()

    private func trigger(
        grouping: Bool = true, gate: Int = 0, lock: Int = 0, epoch: Int = 0, generation: Int = 0
    ) -> TitleListTrigger? {
        TitleListTrigger(
            mode: TitleListMode(isGrouping: grouping, gate: .init(isOpen: grouping, generation: gate)),
            lockRevision: lock, catalogEpoch: epoch, catalogGeneration: generation
        )
    }

    private func adopt(
        cancelled: Bool = false, startEpoch: ContentLockEpoch = .off, nowEpoch: ContentLockEpoch = .off,
        start: TitleListTrigger?, now: TitleListTrigger?
    ) -> Bool {
        CatalogHeroAdoption.mayAdopt(
            isCancelled: cancelled, startEpoch: startEpoch, nowEpoch: nowEpoch, startTitleList: start, nowTitleList: now
        )
    }

    @Test func theSameStateAdopts() {
        #expect(adopt(start: trigger(), now: trigger()))
        #expect(adopt(start: nil, now: nil), "ohne Betriebsart wie heute")
    }

    /// Rot, wenn der Abbruch nicht geprüft wird.
    @Test func aCancelledRunDoesNotAdopt() {
        #expect(!adopt(cancelled: true, start: trigger(), now: trigger()))
    }

    /// Rot, wenn die Lese-Epoche nicht verglichen wird.
    @Test func anotherLockEpochDoesNotAdopt() {
        #expect(!adopt(startEpoch: .off, nowEpoch: ContentLockEpoch(scope: .off, catalog: 1), start: trigger(), now: trigger()))
    }

    /// Rot, wenn der Auslöser nicht verglichen wird. Jeder Bestandteil des Auslösers verwirft einzeln.
    @Test(arguments: ["mode", "gate", "lock", "epoch", "generation"])
    func eachComponentOfTheTriggerDiscards(component: String) {
        let changed: TitleListTrigger? = switch component {
        case "mode": nil
        case "gate": trigger(gate: 1)
        case "lock": trigger(lock: 1)
        case "epoch": trigger(epoch: 1)
        default: trigger(generation: 1)
        }
        #expect(!adopt(start: trigger(), now: changed))
    }

    /// **Auslöser = Erfassung:** Jeder Bestandteil, der ein Ergebnis verwirft, steht auch im Aufgabenschlüssel und startet
    /// damit einen neuen Lauf. Rot, wenn `titleList` nicht im Schlüssel steht oder ein Bestandteil des Auslösers fehlt.
    @Test(arguments: ["mode", "gate", "lock", "epoch", "generation"])
    func eachComponentOfTheTriggerStartsANewRun(component: String) {
        func id(_ trigger: TitleListTrigger?) -> CatalogHeroTaskID {
            CatalogHeroTaskID(
                sourceID: source, kind: "vod", hiddenGroupIDs: [], isTabSelected: true,
                configuration: CatalogHeroConfiguration(credentialGeneration: 0), titleList: trigger
            )
        }
        let changed: TitleListTrigger? = switch component {
        case "mode": nil
        case "gate": trigger(gate: 1)
        case "lock": trigger(lock: 1)
        case "epoch": trigger(epoch: 1)
        default: trigger(generation: 1)
        }
        #expect(id(trigger()) != id(changed))
        #expect(id(nil) == id(nil), "ohne Betriebsart ändert sich der Schlüssel nie")
    }
}

import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-908 P6-5-1, Plan §30.d BN5, BN6, BN9 und die Wächter der Titel-Kennung im Neuzugangs-Scan. Alle Fixtures sind
/// erfunden. Die Kennung entsteht in der Klammer des Scans (nicht aus der rohen `titleKey`), ohne Betriebsart bleibt der
/// Scan ohne jede zusätzliche Abfrage.
@MainActor
struct RecentAdditionsScannerTitlesTests {
    private let world: TitleListWorld

    init() throws { world = try TitleListWorld() }

    private func scan(
        kind: ChannelKind = .vod, mode: TitleListMode? = TitleListWorld.grouping, locks: ContentLockSnapshot = .off,
        probe: TitleListAnchors.Probe? = nil
    ) async throws -> RecentAdditionsRead {
        try world.save()
        let scanner = RecentAdditionsScanner.make(modelContainer: world.container)
        return try await TitleListAnchors.Probe.$current.withValue(probe) {
            try await scanner.recentAdditionsRead(
                kind: kind, sourceID: world.source, locks: locks, titleMode: mode, generationReader: nil
            )
        }
    }

    private func movieIDs(_ read: RecentAdditionsRead) -> [String] {
        guard case let .movies(rows) = read.additions else { return [] }
        return rows.map(\.id)
    }

    private func id(_ stream: String) -> String { "\(world.source.uuidString)/vod/\(stream)" }

    /// Positiv: Zwei Fassungen eines Titels und ein anderer Titel tragen ihre Kennung aus dem Anker, mit EINEM Ankeraufruf.
    @Test func bundleKeysComeFromTheAnchorWithOneCall() async throws {
        world.row("a", key: "t:1", order: 1)
        world.row("b", key: "t:1", order: 2)
        world.row("c", key: "t:2", order: 3)
        let calls = TitleListCounter()
        let read = try await scan(probe: world.countingProbe(calls))
        #expect(read.bundleKeys == [id("a"): "t:1", id("b"): "t:1", id("c"): "t:2"])
        #expect(calls.value == 1)
        #expect(movieIDs(read).count == 3)
    }

    /// Ohne Betriebsart (nil und „aus“): keine Kennung, keine Ankerabfrage, der Scan liefert dieselben Zeilen. Rot, wenn die
    /// Betriebsart nicht vor der ersten Abfrage geprüft wird.
    @Test(arguments: [0, 1]) func withoutModeThereIsNoAnchorCall(case caseIndex: Int) async throws {
        world.row("a", key: "t:1", order: 1)
        let calls = TitleListCounter()
        let mode: TitleListMode? = caseIndex == 0 ? nil : TitleListWorld.ungrouped
        let read = try await scan(mode: mode, probe: world.countingProbe(calls))
        #expect(read.bundleKeys.isEmpty)
        #expect(calls.value == 0)
        #expect(movieIDs(read).count == 1)
    }

    /// BN5: Stempel nicht aktuell: keine Kennungen, kein Ankerabruf; die Zeilen kommen trotzdem.
    @Test func bn5StaleStampGivesNoKeys() async throws {
        world.row("a", key: "t:1")
        world.row("b", key: "t:1")
        try world.setStamp(0)
        let calls = TitleListCounter()
        let read = try await scan(probe: world.countingProbe(calls))
        #expect(read.bundleKeys.isEmpty)
        #expect(calls.value == 0)
        #expect(movieIDs(read).count == 2)
    }

    /// BN6: Der Stempel wechselt im Scan (mitten im Ankerabruf): keine Kennungen. Rot, wenn die zweite Lesung fehlt.
    @Test func bn6StampFlipDuringTheScanGivesNoKeys() async throws {
        world.row("a", key: "t:1")
        world.row("b", key: "t:1")
        try world.save()
        let read = try await scan(probe: world.flipStampOnFirstFetch(to: 0))
        #expect(read.bundleKeys.isEmpty)
        #expect(movieIDs(read).count == 2)
    }

    /// BN9 (K2): Ein Stream mit zweiter Kennung und ein Stream mit gesperrter Zweitzeile bekommen keine Kennung (eigenes
    /// Ziel); der freie Nachbar behält seine. Rot, wenn die rohe Kennung der Zeile gilt.
    @Test func bn9AmbiguousOrLockedSecondRowGivesNoKey() async throws {
        world.row("zwei", group: "A", key: "t:1", order: 1)
        world.row("zwei", group: "B", key: "t:2", order: 2)
        world.row("gemischt", group: "Frei", key: "t:3", order: 3)
        world.row("gemischt", group: "Zu", key: "t:3", order: 4)
        world.row("frei", group: "Frei", key: "t:3", order: 5)
        let read = try await scan(locks: world.locked(["Zu"]))
        #expect(read.bundleKeys[id("zwei")] == nil, "zwei Kennungen: uneindeutig")
        #expect(read.bundleKeys[id("gemischt")] == nil, "gesperrte Zweitzeile: nie streng frei")
        #expect(read.bundleKeys[id("frei")] == "t:3")
    }

    /// Der Scan meldet, dass die Kennungen **ausblieben** (Stempel vor dem Scan oder nach dem Ankerabruf nicht
    /// aktuell), nur in Betriebsart und nur mit Zeilen; sonst nie. Rot, wenn das Ausbleiben nicht gemeldet wird.
    @Test func theScanReportsMissingKeysOnlyInModeWithRows() async throws {
        world.row("a", key: "t:1")
        world.row("b", key: "t:1")
        try world.setStamp(0)
        #expect(try await scan().titleKeysUnavailable, "Stempel nicht aktuell")
        #expect(try await scan(mode: nil).titleKeysUnavailable == false, "ohne Betriebsart nichts, was ausblieb")
        #expect(try await scan(mode: TitleListWorld.ungrouped).titleKeysUnavailable == false)
    }

    @Test func theScanReportsNothingMissingWithACurrentStamp() async throws {
        world.row("a", key: "t:1")
        #expect(try await scan().titleKeysUnavailable == false)
    }

    @Test func aStampFlipDuringTheScanReportsMissingKeys() async throws {
        world.row("a", key: "t:1")
        world.row("b", key: "t:1")
        try world.save()
        #expect(try await scan(probe: world.flipStampOnFirstFetch(to: 0)).titleKeysUnavailable)
    }

    /// „Alles gesperrt“ liest nichts und liefert nichts.
    @Test func lockEverythingReadsNothing() async throws {
        world.row("a", key: "t:1")
        let calls = TitleListCounter()
        let read = try await scan(locks: .lockEverything, probe: world.countingProbe(calls))
        #expect(read.bundleKeys.isEmpty)
        #expect(calls.value == 0)
    }

    /// M3U-Serien: die Kennung der Verzeichniszeile unter dem Verzeichnis-Stempel, leere Kennung nie.
    @Test func directoryKeysComeFromTheDirectoryRows() async throws {
        world.dir("s1", key: "t:1", order: 1)
        world.dir("s2", key: "t:1", order: 2)
        world.dir("s3", key: "", order: 3)
        let read = try await scan(kind: .series)
        guard case let .m3uSeries(rows) = read.additions else { Issue.record("m3uSeries erwartet"); return }
        let byKey = Dictionary(uniqueKeysWithValues: rows.map { ($0.seriesKey, $0.id) })
        #expect(read.bundleKeys[byKey["s1"]!] == "t:1")
        #expect(read.bundleKeys[byKey["s2"]!] == "t:1")
        #expect(read.bundleKeys[byKey["s3"]!] == nil, "leere Kennung nie")
    }

    @Test func directoryStampNotCurrentGivesNoKeys() async throws {
        world.dir("s1", key: "t:1")
        try world.save()
        TitleListWorld.setDirectoryStamp(0, container: world.container)
        let read = try await scan(kind: .series)
        #expect(read.bundleKeys.isEmpty)
        #expect(read.additions.count == 1)
    }
}

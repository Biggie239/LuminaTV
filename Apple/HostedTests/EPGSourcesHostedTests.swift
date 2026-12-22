import Foundation
import SwiftUI
import Testing
import IPTVDesignSystem
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

/// Eine Schranke, an der Lesungen warten, bis der Test sie öffnet — und die zählt, wer angekommen ist.
private actor ReadGate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    private(set) var arrived = 0
    private(set) var running = 0
    private(set) var maxRunning = 0

    func pass() async {
        arrived += 1
        running += 1
        maxRunning = max(maxRunning, running)
        if !isOpen { await withCheckedContinuation { waiters.append($0) } }
        running -= 1
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }

    /// Wartet begrenzt, bis `count` Lesungen angekommen sind.
    func waitUntilArrived(_ count: Int) async -> Bool {
        for _ in 0..<400 {
            if arrived >= count { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }
}

/// Das, was der Koordinator gerade hält — die eine Wahrheit des Status in diesen Tests.
private actor FakeBoard {
    var statuses: [EPGRefreshTarget: EPGRunStatus] = [:]
    func set(_ new: [EPGRefreshTarget: EPGRunStatus]) { statuses = new }
}

private func run(_ target: EPGRefreshTarget, _ phase: EPGRunPhase) -> [EPGRefreshTarget: EPGRunStatus] {
    [target: EPGRunStatus(runID: UUID(), target: target, phase: phase)]
}

/// B-905 PR 6a, Plan §24.4: das Lesemodell der Seite „TV-Programm“ (U-01 bis U-06), die Übersicht bei geschlossenem
/// und offenem Schalter (U-13) und die Texte in beiden Sprachen.
@Suite @MainActor struct EPGSourcesHostedTests {
    // MARK: - U-01 / U-02 Status = Signal plus Nachlesen

    @Test func aStatusReadAfterDisappearAssignsNothing() async {
        let gate = ReadGate()
        let (signals, feed) = AsyncStream.makeStream(of: [EPGRefreshTarget: EPGRunStatus].self)
        let target = EPGRefreshTarget.external(entryID: UUID())
        let model = EPGSourcesModel(ports: .init(
            statusSignals: { signals },
            readStatus: { await gate.pass(); return run(target, .running(count: 5)) },
            readAddresses: { EPGSourceAddressSnapshot() }
        ))
        let observing = Task { await model.observeStatus() }
        feed.yield([:])
        #expect(await gate.waitUntilArrived(1), "Die Nachlesung hat begonnen")
        // Die Seite verschwindet, während `status()` noch liest; danach kehrt die Lesung zurück.
        observing.cancel()
        await gate.open()
        await observing.value
        #expect(model.statuses.isEmpty, "Nach dem Abbruch weist die Lesung nichts mehr zu")
        feed.finish()
    }

    @Test func outOfOrderSignalsEndOnTheCoordinatorState() async {
        let target = EPGRefreshTarget.external(entryID: UUID())
        let stale = run(target, .waiting)
        let current = run(target, .running(count: 9))
        let board = FakeBoard()
        await board.set(current)
        let (signals, feed) = AsyncStream.makeStream(of: [EPGRefreshTarget: EPGRunStatus].self)
        let model = EPGSourcesModel(ports: .init(
            statusSignals: { signals },
            readStatus: { await board.statuses },
            readAddresses: { EPGSourceAddressSnapshot() }
        ))
        let observing = Task { await model.observeStatus() }
        // Der Erstwert (veraltet) trifft NACH einem neueren Element ein (§24.0 B-2): Beide sind nur Signale.
        feed.yield(current)
        feed.yield(stale)
        feed.finish()
        await observing.value
        #expect(model.statuses == current, "Am Ende steht, was der Koordinator hält — nicht das zuletzt gelieferte Element")
    }

    // MARK: - U-03 / U-04 / U-06 Adress-Lesung

    @Test func aFailedAddressReadLeavesEveryAddressUnknown() async {
        let entry = UUID()
        let snapshot = EPGSourceAddressSnapshot(localVersions: [entry: []])
        let flaky = Flaky(snapshot: snapshot)
        let model = EPGSourcesModel(ports: .init(
            statusSignals: { AsyncStream { $0.finish() } },
            readStatus: { [:] },
            readAddresses: { try await flaky.next() }
        ))
        await model.refreshAddresses()
        #expect(model.addresses == snapshot)
        await flaky.setFailing(true)
        await model.refreshAddresses()
        #expect(model.addresses == nil, "Eine gescheiterte Lesung lässt keinen veralteten Befund stehen")
        // Die Liste behauptet dann nie „fehlt“.
        let create = EPGSourceChange(
            entryID: entry, kindRaw: EPGChangeKind.create.rawValue, counter: 0,
            createdAt: Date(timeIntervalSince1970: 1), displayName: "Q", addressVersionID: UUID(), flag: true, sortIndex: 0
        )
        let state = EPGSourceListState.build(sources: [], changes: [create], metas: [], addresses: model.addresses)
        #expect(state.ownRows.first?.address == .unknown)
    }

    @Test func aRequestDuringAReadLeadsToExactlyOneMoreRead() async {
        let gate = ReadGate()
        let model = EPGSourcesModel(ports: .init(
            statusSignals: { AsyncStream { $0.finish() } },
            readStatus: { [:] },
            readAddresses: { await gate.pass(); return EPGSourceAddressSnapshot() }
        ))
        model.requestAddressRead()
        #expect(await gate.waitUntilArrived(1))
        // Drei Anforderungen während der laufenden Lesung (Erscheinen, Zeilenänderung, Vordergrund).
        model.requestAddressRead()
        model.requestAddressRead()
        model.requestAddressRead()
        #expect(await gate.arrived == 1, "Keine überlappende Lesung")
        await gate.open()
        #expect(await gate.waitUntilArrived(2))
        // Genug Zeit, damit eine fälschlich vorgemerkte dritte Lesung sichtbar würde.
        try? await Task.sleep(for: .milliseconds(150))
        #expect(await gate.arrived == 2, "Genau eine weitere Lesung")
        #expect(await gate.maxRunning == 1, "Nie zwei zugleich")
    }

    @Test func foregroundRequestsANewAddressRead() async {
        let entry = UUID()
        let before = EPGSourceAddressSnapshot(localVersions: [entry: []])
        let after = EPGSourceAddressSnapshot(localVersions: [entry: [UUID()]])
        let box = SnapshotBox(before)
        let model = EPGSourcesModel(ports: .init(
            statusSignals: { AsyncStream { $0.finish() } },
            readStatus: { [:] },
            readAddresses: { await box.value }
        ))
        await model.refreshAddresses()
        #expect(model.addresses == before)
        // Eine Fassung trifft später ein (G-1): Erst die nächste Lesung — Vordergrund, Erscheinen — sieht sie.
        await box.set(after)
        #expect(model.addresses == before)
        model.requestAddressRead()
        await model.refreshAddresses()
        #expect(model.addresses == after)
    }

    @Test func aReadFinishingAfterStopAssignsNothing() async {
        let gate = ReadGate()
        let model = EPGSourcesModel(ports: .init(
            statusSignals: { AsyncStream { $0.finish() } },
            readStatus: { [:] },
            readAddresses: { await gate.pass(); return EPGSourceAddressSnapshot(unreadableEntries: [UUID()]) }
        ))
        model.requestAddressRead()
        #expect(await gate.waitUntilArrived(1))
        model.stop()
        await gate.open()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(model.addresses == nil)
        // Nach dem Verschwinden beginnt ein neues Erscheinen sauber von vorn.
        model.requestAddressRead()
        #expect(await gate.waitUntilArrived(2))
    }

    // MARK: - U-13 geschlossen / offen

    @Test func tvProgrammePageIsOfferedWhenTheGateIsOpenAndHiddenWhenClosed() {
        #expect(EPGSourcesReleaseGate.isOfferedInThisBuild, "Der Schalter ist in 2.0 geöffnet")
        for group in [SettingsPage.Group.content, .system] {
            #expect(!SettingsPage.pages(in: group, parentalControlOffered: true, epgSourcesOffered: false).contains(.tvProgramme))
        }
        #expect(SettingsPage.pages(in: .content).contains(.tvProgramme))
        #expect(!SettingsPage.pages(in: .system).contains(.tvProgramme))
        let open = SettingsPage.pages(in: .content, parentalControlOffered: false, epgSourcesOffered: true)
        #expect(open == [.sources, .tvProgramme, .library, .search, .playback, .appearance, .storage])
        #expect(SettingsPage.tvProgramme.group == .content)
    }

    /// Geschlossen ist die Übersicht Zeile für Zeile die von vorher: dieselben Seiten in derselben Folge, dieselben
    /// Kurzwerte, und die Seite „TV-Programm“ rendert nichts — kein Modell, keine Abfrage, kein Koordinator-Zugriff.
    @Test func closedGateOverviewMatchesTheBaseline() {
        let baselineContent: [SettingsPage] = [.sources, .library, .search, .playback, .appearance, .storage]
        #expect(SettingsPage.pages(in: .content, parentalControlOffered: false, epgSourcesOffered: false) == baselineContent)
        #expect(SettingsPage.pages(in: .content, parentalControlOffered: true, epgSourcesOffered: false) == baselineContent + [.parentalControl])
        #expect(SettingsPage.pages(in: .system, epgSourcesOffered: false) == [.iCloudAndData, .about])
        let values = SettingsOverviewValues(
            sourceCount: 3, appearance: .dark, posterCacheBytes: 2048, version: "1.2.2 (25)"
        )
        #expect(values.value(for: .tvProgramme) == nil, "Ohne Zahl kein Kurzwert")
        for page in baselineContent + [.iCloudAndData, .about, .parentalControl] {
            var withCount = values
            withCount.epgSourceCount = 4
            #expect(withCount.value(for: page) == values.value(for: page), "\(page): die Zahl berührt nur die neue Seite")
        }
        // Die geschlossene Seite hat keine Fläche; die Gegenprobe zeigt, dass das Messen etwas misst.
        let probe = CGSize(width: 390, height: 800)
        let control = UIHostingController(rootView: Text(verbatim: "x")).sizeThatFits(in: probe)
        #expect(control.height > 0)
        let closed = UIHostingController(rootView: SettingsPageContent(
            page: .tvProgramme, posterCache: PosterDiskCacheStatus(), epgSourcesOffered: false
        )).sizeThatFits(in: probe)
        #expect(closed == .zero)
    }

    @Test func tvProgrammeReportsItsGatedArea() {
        #expect(SettingsPage.tvProgramme.gatedArea == .sourceManagement, "N-4: dasselbe Tor wie „Quellen“")
    }

    @Test func theTVProgrammeRowShowsTheCountOnlyWhenKnown() {
        var values = SettingsOverviewValues(sourceCount: 1, appearance: .dark, posterCacheBytes: nil, version: "1")
        #expect(values.value(for: .tvProgramme) == nil)
        values.epgSourceCount = 0
        #expect(values.value(for: .tvProgramme) == .count(0), "Eine gezählte Null ist ein Wert")
        values.epgSourceCount = 3
        #expect(values.value(for: .tvProgramme) == .count(3))
    }

    // MARK: - Texte und Symbole

    private static let identicalInBothLanguages: Set<String> = ["Playlists", "Details"]

    @Test(arguments: EPGSourcesText.allKeys)
    func everyTVProgrammeKeyIsTranslatedInBothLanguages(key: String) throws {
        var counts: [Int] = []
        for language in ["de", "en"] {
            let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try #require(Bundle(path: path))
            let missing = "\u{1}fehlt\u{1}"
            let value = bundle.localizedString(forKey: key, value: missing, table: nil)
            #expect(value != missing, "Eintrag fehlt in \(language).lproj für \(key)")
            if language == "de" { #expect(value == key) }
            if language == "en", !Self.identicalInBothLanguages.contains(key) {
                #expect(value != key, "Englische Übersetzung fehlt für \(key)")
            }
            counts.append(value.components(separatedBy: "%").count)
        }
        #expect(counts.first == counts.last, "Platzhalter in beiden Sprachen gleich: \(key)")
    }

    /// Jede im Code deklarierte Zeichenkette steht wörtlich in `allKeys` — ein Tippfehler dort fiele sonst erst im
    /// englischen Betrieb auf — und umgekehrt.
    @Test func theKeyListMatchesTheDeclaredTexts() {
        let declared: [LocalizedStringKey] = [
            EPGSourcesText.pageTitle, EPGSourcesText.playlistsHeader, EPGSourcesText.ownSourcesHeader,
            EPGSourcesText.playlistsFooter, EPGSourcesText.ownSourcesFooter, EPGSourcesText.emptyOwnSources,
            EPGSourcesText.notLoaded, EPGSourcesText.waiting, EPGSourcesText.running, EPGSourcesText.addressMissing,
            EPGSourcesText.notUsed, EPGSourcesText.providerFailed, EPGSourcesText.providerUnavailable,
            EPGSourcesText.updated("x"), EPGSourcesText.runningCount(3), EPGSourcesText.truncated(3),
            EPGSourcesText.failure(Text(verbatim: "x")),
            EPGSourcesText.failureDownload, EPGSourcesText.failureBlocked, EPGSourcesText.failureTooLarge,
            EPGSourcesText.failureUnpack, EPGSourcesText.failureNotXMLTV, EPGSourcesText.failureInsecureRedirect,
            EPGSourcesText.failureWrite,
            EPGSourcesText.keepsPreviousState("x"), EPGSourcesText.waitsForReplacement("x"),
            EPGSourcesText.defaultName(2), EPGSourcesText.legacyName("x"),
            EPGSourcesText.addSource, EPGSourcesText.syncAll, EPGSourcesText.syncSingle, EPGSourcesText.checkAddress,
            EPGSourcesText.changeAddress, EPGSourcesText.enterAddress, EPGSourcesText.deleteSource,
            EPGSourcesText.intervalHeader, EPGSourcesText.every6Hours, EPGSourcesText.every12Hours,
            EPGSourcesText.every24Hours, EPGSourcesText.every48Hours, EPGSourcesText.manualOnly,
            EPGSourcesText.probing, EPGSourcesText.probeReachable, EPGSourcesText.probeUnreachable,
            EPGSourcesText.probeInvalid, EPGSourcesText.probeInsecureRedirect,
            EPGSourcesText.deleteConfirmation, EPGSourcesText.limitReached, EPGSourcesText.unknownSource,
            EPGSourcesText.deletedElsewhere, EPGSourcesText.keychainUnreadable, EPGSourcesText.saveFailed,
            EPGSourcesText.addressNotShown, EPGSourcesText.moveUp, EPGSourcesText.moveDown, EPGSourcesText.details,
            // PR 6c: das Adressfeld und der freigegebene Satz (E10).
            EPGSourcesText.addressFieldLabel, EPGSourcesText.addressDisclosure,
            // PR 7b: Apple-TV-Texte (Plan §25.8, AT-8).
            EPGSourcesText.changeOnPhone, EPGSourcesText.appleTVAddressOnly,
            EPGSourcesText.position(1, of: 3), EPGSourcesText.selectToOpenDetails
        ]
        let keys = declared.map(Self.keyString)
        #expect(Set(keys) == Set(EPGSourcesText.allKeys))
        #expect(keys.count == EPGSourcesText.allKeys.count)
    }

    /// Die Ansage hat für jeden Zustand ein Wort (dieselben Schlüssel wie die Anzeige, keine neuen Texte).
    @Test func announcementTextsExistForEveryPhase() {
        let phases: [EPGSourceRowStatus.Phase] = [
            .waiting, .running(count: 0), .running(count: 5), .addressMissing, .notUsed, .failed(.providerFailed),
            .failed(.providerUnavailable), .failed(.download), .truncated(count: 300_000), .updated(Date()), .notLoaded
        ]
        for phase in phases {
            #expect(!phase.announcementText(updatedAt: EPGSourceRowView.relative).isEmpty)
        }
    }

    @Test func everyStatusSymbolExists() {
        let phases: [EPGSourceRowStatus.Phase] = [
            .waiting, .running(count: 0), .addressMissing, .notUsed, .failed(.download), .truncated(count: 1),
            .updated(Date()), .notLoaded
        ]
        #expect(Set(phases.map(\.symbolName)).count == phases.count, "Jeder Zustand hat sein eigenes Symbol")
        for phase in phases {
            #expect(UIImage(systemName: phase.symbolName) != nil, "\(phase.symbolName) ist kein SF-Symbol")
        }
        #expect(UIImage(systemName: SettingsPage.tvProgramme.systemImage) != nil)
    }

    private static func keyString(_ key: LocalizedStringKey) -> String {
        Mirror(reflecting: key).children.first { $0.label == "key" }?.value as? String ?? "?"
    }
}

/// Lebenszyklus der Adresslesung (Belegung bis zur Rückkehr, Warten des Aktualisierens).
extension EPGSourcesHostedTests {
    /// `stop()` während einer Lesung, sofort neues Erscheinen — die neue Lesung startet erst, wenn die
    /// alte tatsächlich zurückgekehrt ist, genau einmal, und nur sie setzt den Schnappschuss.
    @Test func aRequestAfterStopWaitsForTheStillRunningRead() async {
        let gate = StepGate()
        let fresh = EPGSourceAddressSnapshot(localVersions: [UUID(): [UUID()]])
        let model = EPGSourcesModel(ports: .init(
            statusSignals: { AsyncStream { $0.finish() } },
            readStatus: { [:] },
            readAddresses: {
                let number = await gate.pass()
                return number == 1 ? EPGSourceAddressSnapshot(unreadableEntries: [UUID()]) : fresh
            }
        ))
        model.requestAddressRead()
        #expect(await gate.waitUntilArrived(1))
        model.stop()
        model.requestAddressRead()
        try? await Task.sleep(for: .milliseconds(150))
        #expect(await gate.arrived == 1, "Keine zweite Lesung, solange die erste noch läuft")
        await gate.release(1)
        #expect(await gate.waitUntilArrived(2))
        #expect(await gate.maxRunning == 1, "Nie zwei zugleich")
        await gate.release(2)
        for _ in 0..<200 where model.addresses != fresh { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(model.addresses == fresh, "Nur die Lesung der neuen Seitenphase setzt den Schnappschuss")
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await gate.arrived == 2, "Genau eine weitere Lesung")
    }

    /// Die Seite verschwindet, während ein Aktualisieren auf seine vorgemerkte Lesung wartet — das
    /// Warten endet sofort (vor Freigabe der laufenden Lesung), und die alte Vormerkung löst keine weitere Lesung aus.
    @Test func leavingThePageEndsAWaitingRefreshWithoutAFurtherRead() async {
        let gate = StepGate()
        let model = EPGSourcesModel(ports: .init(
            statusSignals: { AsyncStream { $0.finish() } },
            readStatus: { [:] },
            readAddresses: { _ = await gate.pass(); return EPGSourceAddressSnapshot() }
        ))
        model.requestAddressRead()
        #expect(await gate.waitUntilArrived(1))
        let done = DoneFlag()
        let refresh = Task { await model.refreshAddresses(); await done.set() }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await done.value == false)
        model.stop()
        for _ in 0..<200 where await !done.value { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(await done.value, "Das Warten endet vor Freigabe der laufenden Lesung")
        await gate.release(1)
        await refresh.value
        try? await Task.sleep(for: .milliseconds(150))
        #expect(await gate.arrived == 1, "Die alte Vormerkung löst keine weitere Lesung aus")
        #expect(model.addresses == nil)
    }

    /// Ziehen zum Aktualisieren während einer laufenden Lesung wartet auf die vorgemerkte nächste.
    @Test func pullToRefreshWaitsForTheReadThatServesIt() async {
        let gate = StepGate()
        let fresh = EPGSourceAddressSnapshot(localVersions: [UUID(): [UUID()]])
        let model = EPGSourcesModel(ports: .init(
            statusSignals: { AsyncStream { $0.finish() } },
            readStatus: { [:] },
            readAddresses: {
                let number = await gate.pass()
                return number == 1 ? EPGSourceAddressSnapshot() : fresh
            }
        ))
        model.requestAddressRead()
        #expect(await gate.waitUntilArrived(1))
        let done = DoneFlag()
        let refresh = Task { await model.refreshAddresses(); await done.set() }
        try? await Task.sleep(for: .milliseconds(50))
        await gate.release(1)
        #expect(await gate.waitUntilArrived(2))
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await done.value == false, "Die erste Lesung erfüllt die Anforderung nicht")
        await gate.release(2)
        await refresh.value
        #expect(model.addresses == fresh)
    }
}

/// Eine Quelle, die wahlweise scheitert.
private actor Flaky {
    struct Failure: Error {}
    private let snapshot: EPGSourceAddressSnapshot
    private var failing = false
    init(snapshot: EPGSourceAddressSnapshot) { self.snapshot = snapshot }
    func setFailing(_ value: Bool) { failing = value }
    func next() throws -> EPGSourceAddressSnapshot {
        if failing { throw Failure() }
        return snapshot
    }
}

private actor SnapshotBox {
    private(set) var value: EPGSourceAddressSnapshot
    init(_ value: EPGSourceAddressSnapshot) { self.value = value }
    func set(_ new: EPGSourceAddressSnapshot) { value = new }
}

/// Eine Schranke, an der jede Lesung einzeln wartet, bis der Test genau ihre Nummer freigibt.
private actor StepGate {
    private var waiters: [Int: CheckedContinuation<Void, Never>] = [:]
    private var released: Set<Int> = []
    private(set) var arrived = 0
    private(set) var running = 0
    private(set) var maxRunning = 0

    func pass() async -> Int {
        arrived += 1
        let number = arrived
        running += 1
        maxRunning = max(maxRunning, running)
        if !released.contains(number) { await withCheckedContinuation { waiters[number] = $0 } }
        running -= 1
        return number
    }

    func release(_ number: Int) {
        released.insert(number)
        waiters.removeValue(forKey: number)?.resume()
    }

    func waitUntilArrived(_ count: Int) async -> Bool {
        for _ in 0..<400 {
            if arrived >= count { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }
}

private actor DoneFlag {
    private(set) var value = false
    func set() { value = true }
}

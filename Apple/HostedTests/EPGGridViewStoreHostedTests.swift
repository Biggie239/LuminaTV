import Foundation
import SwiftData
import Testing
import IPTVDesignSystem
import IPTVEPG
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-878 C: Der Vertrag des Raster-Speichers — Epoche statt Ersatz, Pakete, verworfene
/// Altantworten, Wiederholversuch nach Fehlern, Beschreibung über den aufgelösten
/// Sender, Ankerwechsel und der Zap-Index aus dem Raster.
///
/// **Grenze:** Echte SwiftUI-Spuren lassen sich hier nicht aufbauen. Geprüft wird der Speicher mit
/// echtem `ProgrammeStore` auf einem In-Memory-Container; nur die Lesestelle ist umhüllt, damit eine
/// Antwort zurückgehalten oder ein Fehler eingespielt werden kann. Gewartet wird über eine Zahl von
/// Versuchen, nie über eine Wanduhr-Schwelle (B-887).
@Suite("EPGGridViewStore · Raster-Speicher")
@MainActor
struct EPGGridViewStoreHostedTests {
    private static let tvgID = "doku.one"
    private static let otherID = "doku.two"

    // MARK: - Aufbau

    private struct Fixture {
        let container: ModelContainer
        let sourceID: UUID
        let reader: ScriptedGridReader
        let store: EPGGridViewStore
        let now: Date
    }

    @MainActor private final class Clock {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    private func makeFixture(
        clock: Clock? = nil, retryDelay: Duration = .milliseconds(30)
    ) throws -> Fixture {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        let now = clock?.now ?? Date.now
        let context = ModelContext(container)
        let running = Seed(tvgID: Self.tvgID, title: "Laufend", span: -1800..<1800, desc: "Läuft gerade")
        insertProgramme(running, now: now, sourceID: sourceID, in: context)
        insertProgramme(Seed(tvgID: Self.tvgID, title: "Danach", span: 1800..<5400, desc: "Was danach kommt"), now: now, sourceID: sourceID, in: context)
        insertProgramme(Seed(tvgID: Self.otherID, title: "Zweiter Sender", span: -600..<3000), now: now, sourceID: sourceID, in: context)
        try context.save()
        let reader = ScriptedGridReader(store: ProgrammeStore.make(modelContainer: container))
        let readClock: @MainActor @Sendable () -> Date
        if let clock {
            readClock = { clock.now }
        } else {
            readClock = { Date.now }
        }
        let store = EPGGridViewStore(
            reader: reader, sourceID: sourceID,
            clock: readClock,
            batchDelay: .milliseconds(5), retryDelay: retryDelay
        )
        return Fixture(container: container, sourceID: sourceID, reader: reader, store: store, now: now)
    }

    /// Eine Sendung relativ zu `now` (Sekunden).
    private struct Seed {
        let tvgID: String
        let title: String
        let span: Range<TimeInterval>
        var desc: String?
        var generation: UUID?
    }

    private func insertProgramme(_ seed: Seed, now: Date, sourceID: UUID, in context: ModelContext) {
        context.insert(CachedProgramme(
            channelTvgID: seed.tvgID, title: seed.title, desc: seed.desc,
            start: now.addingTimeInterval(seed.span.lowerBound), stop: now.addingTimeInterval(seed.span.upperBound),
            sourceID: sourceID, generation: seed.generation
        ))
    }

    private func lookup(_ tvgID: String = tvgID) throws -> EPGGridViewStore.Lookup {
        try #require(LiveProgrammeLayout.channelLookup(tvgID: tvgID, name: "Sender \(tvgID)", shiftSeconds: nil))
    }

    private func titles(_ state: EPGGridLaneState) -> [String] {
        guard case .loaded(let data) = state else { return [] }
        return data.segments.compactMap { $0.programme?.title }
    }

    /// Wartet begrenzt (Zahl der Versuche) auf einen Zustand.
    private func waitUntil(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<500 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await condition()
    }

    private func isLoaded(_ state: EPGGridLaneState) -> Bool {
        if case .loaded = state { true } else { false }
    }

    // MARK: - Laden

    @Test func visibleLanesAreLoadedTogetherInOneBatch() async throws {
        let fx = try makeFixture()
        let first = try lookup()
        let second = try lookup(Self.otherID)
        fx.store.laneAppeared(first)
        fx.store.laneAppeared(second)

        #expect(await waitUntil { isLoaded(fx.store.box(for: first).state) && isLoaded(fx.store.box(for: second).state) })
        #expect(titles(fx.store.box(for: first).state) == ["Laufend", "Danach"])
        #expect(titles(fx.store.box(for: second).state) == ["Zweiter Sender"])
        // Beide Spuren kamen gesammelt in EINER Lesung.
        #expect(await fx.reader.calls.count == 1)
    }

    @Test func aBatchForLanesThatVanishedBeforeTheStartIsDropped() async throws {
        let fx = try makeFixture()
        let lane = try lookup()
        fx.store.laneAppeared(lane)
        fx.store.laneDisappeared(lane)
        await fx.store.flush()
        try? await Task.sleep(for: .milliseconds(40))
        #expect(await fx.reader.calls.isEmpty)
        #expect(fx.store.box(for: lane).state == .notLoaded)
    }

    // MARK: - Epoche

    @Test func invalidationRefillsVisibleLanesWithoutANewRegistration() async throws {
        let fx = try makeFixture()
        let lane = try lookup()
        let box = fx.store.box(for: lane)
        fx.store.laneAppeared(lane)
        #expect(await waitUntil { isLoaded(box.state) })

        let epoch = fx.store.epoch
        fx.store.invalidateAll()
        #expect(fx.store.epoch == epoch + 1)
        #expect(box.state == .notLoaded)
        // Dieselbe Box füllt sich neu — die Spur hat sich nicht neu angemeldet.
        #expect(await waitUntil { isLoaded(box.state) })
        #expect(fx.store.box(for: lane) === box)
        #expect(titles(box.state) == ["Laufend", "Danach"])
    }

    @Test func anAnswerFromAnOlderEpochIsDropped() async throws {
        let fx = try makeFixture()
        let lane = try lookup()
        await fx.reader.holdNextAnswer()
        fx.store.laneAppeared(lane)
        #expect(await waitUntil { await fx.reader.isHolding })

        // Während die erste Antwort zurückgehalten wird, ändert sich der Bestand, und der Speicher
        // wird invalidiert. Die zweite Lesung sieht den neuen Stand.
        let context = ModelContext(fx.container)
        insertProgramme(Seed(tvgID: Self.tvgID, title: "Neu", span: 5400..<9000), now: fx.now, sourceID: fx.sourceID, in: context)
        try context.save()
        fx.store.invalidateAll()
        #expect(await waitUntil { titles(fx.store.box(for: lane).state).contains("Neu") })

        // Jetzt kommt die alte Antwort (ohne „Neu") — sie darf nichts überschreiben.
        await fx.reader.release()
        try? await Task.sleep(for: .milliseconds(40))
        #expect(titles(fx.store.box(for: lane).state) == ["Laufend", "Danach", "Neu"])
    }

    @Test func aChangedGenerationRefillsEveryVisibleLane() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        let now = Date.now
        let oldGeneration = UUID()
        let context = ModelContext(container)
        context.insert(CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: now, activeProgrammeGeneration: oldGeneration))
        insertProgramme(Seed(tvgID: Self.tvgID, title: "Alt", span: -600..<600, generation: oldGeneration), now: now, sourceID: sourceID, in: context)
        insertProgramme(Seed(tvgID: Self.otherID, title: "Alt zwei", span: -600..<600, generation: oldGeneration), now: now, sourceID: sourceID, in: context)
        try context.save()
        let store = EPGGridViewStore(
            reader: ScriptedGridReader(store: ProgrammeStore.make(modelContainer: container)),
            sourceID: sourceID, batchDelay: .milliseconds(5)
        )
        let first = try lookup()
        store.laneAppeared(first)
        #expect(await waitUntil { titles(store.box(for: first).state) == ["Alt"] })

        // Stille Erneuerung: neue Generation umgeschwenkt.
        let newGeneration = UUID()
        insertProgramme(Seed(tvgID: Self.tvgID, title: "Frisch", span: -600..<600, generation: newGeneration), now: now, sourceID: sourceID, in: context)
        insertProgramme(Seed(tvgID: Self.otherID, title: "Frisch zwei", span: -600..<600, generation: newGeneration), now: now, sourceID: sourceID, in: context)
        let meta = try #require(try context.fetch(FetchDescriptor<CachedSourceMeta>()).first)
        meta.activeProgrammeGeneration = newGeneration
        try context.save()

        // Eine weitere Spur liest — und bemerkt die neue Generation: auch die erste Spur wird neu gelesen.
        let second = try lookup(Self.otherID)
        store.laneAppeared(second)
        #expect(await waitUntil {
            titles(store.box(for: first).state) == ["Frisch"] && titles(store.box(for: second).state) == ["Frisch zwei"]
        })
    }

    // MARK: - Fehler

    @Test func aFailedLaneIsRetriedAfterADelay() async throws {
        let fx = try makeFixture()
        let lane = try lookup()
        await fx.reader.failNext(1)
        fx.store.laneAppeared(lane)
        #expect(await waitUntil { fx.store.box(for: lane).state == .failed })
        #expect(await waitUntil { titles(fx.store.box(for: lane).state) == ["Laufend", "Danach"] })
        #expect(await fx.reader.calls.count == 2)
    }

    // MARK: - Beschreibung

    @Test func theDescriptionIsReadThroughTheResolvedChannel() async throws {
        let fx = try makeFixture()
        let lane = try lookup()
        let programme = GridProgramme(
            title: "Danach", start: fx.now.addingTimeInterval(1800), stop: fx.now.addingTimeInterval(5400)
        )
        // Vor dem Laden gibt es keinen aufgelösten Sender — offen ist das keine Aussage (.discarded, PR 5d).
        #expect(await fx.store.programmeDescription(for: lane, programme: programme).outcome == .discarded)

        fx.store.laneAppeared(lane)
        #expect(await waitUntil { isLoaded(fx.store.box(for: lane).state) })
        #expect(await fx.store.programmeDescription(for: lane, programme: programme).outcome == .text("Was danach kommt"))
        // B-890: auch die laufende Sendung — ihre Zweitaktion (Gedrückthalten) öffnet die Information.
        let running = GridProgramme(title: "Laufend", start: fx.now.addingTimeInterval(-1800), stop: fx.now.addingTimeInterval(1800))
        #expect(await fx.store.programmeDescription(for: lane, programme: running).outcome == .text("Läuft gerade"))
        #expect(await fx.reader.descriptionChannels.count == 2)
    }

    // MARK: - Anker (Plan §2 Regel 1)

    @Test func anAnchorOlderThanAnHourReanchorsAndRefillsVisibleLanes() async throws {
        let clock = Clock(Date.now)
        let fx = try makeFixture(clock: clock)
        let lane = try lookup()
        fx.store.laneAppeared(lane)
        #expect(await waitUntil { isLoaded(fx.store.box(for: lane).state) })
        let window = fx.store.window
        let request = fx.store.scrollToNowRequest

        clock.now = fx.store.anchor.addingTimeInterval(59 * 60)
        #expect(!fx.store.refreshAnchorIfNeeded())

        clock.now = fx.store.anchor.addingTimeInterval(61 * 60)
        #expect(fx.store.refreshAnchorIfNeeded())
        #expect(fx.store.window != window)
        #expect(fx.store.window == EPGGridLayout.window(anchor: EPGGridLayout.anchor(for: clock.now)))
        #expect(fx.store.scrollToNowRequest == request + 1)
        #expect(await waitUntil { isLoaded(fx.store.box(for: lane).state) })
    }

    @Test func aPausedStoreLoadsNothingUntilResumed() async throws {
        let fx = try makeFixture()
        let lane = try lookup()
        fx.store.suspend()
        fx.store.laneAppeared(lane)
        try? await Task.sleep(for: .milliseconds(40))
        #expect(await fx.reader.calls.isEmpty)
        fx.store.resume()
        #expect(await waitUntil { isLoaded(fx.store.box(for: lane).state) })
    }

    // MARK: - Zap-Index aus dem Raster (B-787 Befund B)

    @Test func aGridRowStartsWithTheRawCatalogOffsetOfItsWindowPosition() {
        let sourceID = UUID()
        let channels = ["Eins", "Zwei", "Drei"].map {
            CachedChannelSnapshot(streamID: "s-\($0)", name: $0, kind: .live, sourceID: sourceID)
        }
        // Zwischen „Eins" und „Zwei" lag im rohen Katalog ein Promo-Eintrag.
        let rawOffsets = [0, 2, 3]
        let rows = ChannelGroupScreen.gridRows(for: channels)
        #expect(rows.map(\.windowIndex) == [0, 1, 2])
        #expect(rows.map(\.id) == channels.enumerated().map { "\($0.offset)|\($0.element.id)" })

        let row = rows[1]
        let selection = ChannelGroupScreen.liveSelection(
            channel: row.channel, windowIndex: row.windowIndex, channelRawOffsets: rawOffsets, liveSort: .playlist
        )
        #expect(selection.channel.name == "Zwei")
        #expect(selection.rawCatalogOffset == 2)
    }

    /// B-878 D: Unter HD zählt die Spurkennung in der gefilterten Liste, der
    /// Zap-Startpunkt bleibt die wahre Fensterposition — auch hinter einem Promo-Eintrag.
    @Test func aFilteredGridRowKeepsItsWindowPositionForTheZapStart() {
        let sourceID = UUID()
        let channels = ["Eins", "Zwei HD", "Drei", "Vier HD"].map {
            CachedChannelSnapshot(streamID: "s-\($0)", name: $0, kind: .live, sourceID: sourceID)
        }
        // Zwischen „Zwei HD" und „Drei" lag im rohen Katalog ein Promo-Eintrag.
        let rawOffsets = [0, 1, 3, 4]
        let rows = ChannelGroupScreen.gridRows(entries: [
            (channel: channels[1], windowIndex: 1), (channel: channels[3], windowIndex: 3)
        ])
        #expect(rows.map(\.id) == ["0|\(channels[1].id)", "1|\(channels[3].id)"])
        #expect(rows.map(\.windowIndex) == [1, 3])

        let selection = ChannelGroupScreen.liveSelection(
            channel: rows[1].channel, windowIndex: rows[1].windowIndex, channelRawOffsets: rawOffsets, liveSort: .playlist
        )
        #expect(selection.channel.name == "Vier HD")
        #expect(selection.rawCatalogOffset == 4)
    }

    /// B-878 D: Favoriten liegen außerhalb des geladenen Fensters — die Spur trägt
    /// keinen Zap-Startpunkt, der Player startet ohne Zap-Kontext statt mit falschen Nachbarn.
    @Test func aFavouriteGridRowStartsWithoutAZapOffset() {
        let sourceID = UUID()
        let favourite = CachedChannelSnapshot(streamID: "s-fav", name: "Lieblingssender", kind: .live, sourceID: sourceID)
        let rows = ChannelGroupScreen.gridRows(entries: [(channel: favourite, windowIndex: nil)])
        #expect(rows.map(\.windowIndex) == [nil])
        let selection = ChannelGroupScreen.liveSelection(
            channel: rows[0].channel, windowIndex: rows[0].windowIndex, channelRawOffsets: [0, 1, 2], liveSort: .playlist
        )
        #expect(selection.channel.name == "Lieblingssender")
        #expect(selection.rawCatalogOffset == nil)
    }
}

/// Umhüllt den echten `ProgrammeStore`: kann eine Antwort NACH dem Lesen zurückhalten und Fehler
/// einspielen. Zählt Aufrufe.
actor ScriptedGridReader: EPGGridProgrammeReading {
    private let store: ProgrammeStore
    private(set) var calls: [[LiveProgrammeLayout.ChannelLookup]] = []
    private(set) var descriptionChannels: [ResolvedChannel] = []
    private var failuresRemaining = 0
    private var holdNext = false
    private var gate: CheckedContinuation<Void, Never>?
    /// B-905 PR 5d: Eine andere Lesefassung für alle folgenden Antworten (ohne Wechsel der Generation).
    private var versionOverride: EPGReadVersion?
    /// Die nächste Antwort wird nach dem Lesen festgehalten und danach als Fehler geworfen.
    private var holdThenFail = false
    private var holdNextDescription = false
    /// Die nächste Lesung wird **vor** dem Lesen festgehalten (getrennte Haltepunkte).
    private var holdBeforeNext = false
    private var beforeGate: CheckedContinuation<Void, Never>?
    /// B-905 PR 5d: Die Lesefassung der Beschreibung weicht ab (die Lesereihenfolge hat sich seit dem Laden der Spur geändert).
    private var descriptionVersionOverride: EPGReadVersion?
    private var descriptionGate: CheckedContinuation<Void, Never>?

    struct InjectedFailure: Error {}

    init(store: ProgrammeStore) {
        self.store = store
    }

    var isHolding: Bool { gate != nil }

    func holdNextAnswer() { holdNext = true }
    func failNext(_ count: Int) { failuresRemaining = count }
    func overrideVersion(_ version: EPGReadVersion?) { versionOverride = version }
    func holdTheNextAnswerThenFail() {
        holdNext = true
        holdThenFail = true
    }
    func holdTheNextDescription() { holdNextDescription = true }
    func holdTheNextReadBeforeReading() { holdBeforeNext = true }
    var isHoldingBefore: Bool { beforeGate != nil }
    func releaseBefore() {
        beforeGate?.resume()
        beforeGate = nil
    }
    func overrideDescriptionVersion(_ version: EPGReadVersion?) { descriptionVersionOverride = version }
    var isHoldingDescription: Bool { descriptionGate != nil }

    func release() {
        gate?.resume()
        gate = nil
        descriptionGate?.resume()
        descriptionGate = nil
    }

    func programmes(
        lookups: [LiveProgrammeLayout.ChannelLookup], sourceID: UUID, window: Range<Date>, resolvingAt now: Date
    ) async throws -> ProgrammeWindowRead {
        calls.append(lookups)
        if holdBeforeNext {
            holdBeforeNext = false
            await withCheckedContinuation { beforeGate = $0 }
        }
        if failuresRemaining > 0 {
            failuresRemaining -= 1
            throw InjectedFailure()
        }
        var read = try await store.programmes(lookups: lookups, sourceID: sourceID, window: window, resolvingAt: now)
        if let versionOverride {
            read = ProgrammeWindowRead(
                generation: read.generation, lanes: read.lanes, channels: read.channels, version: versionOverride
            )
        }
        if holdNext {
            holdNext = false
            await withCheckedContinuation { gate = $0 }
            if holdThenFail {
                holdThenFail = false
                throw InjectedFailure()
            }
        }
        return read
    }

    func programmeDescription(
        channel: ResolvedChannel, programme: GridProgramme, sourceID: UUID
    ) async throws -> ProgrammeDescriptionRead {
        descriptionChannels.append(channel)
        var read = try await store.programmeDescriptionRead(channel: channel, programme: programme, sourceID: sourceID)
        if let descriptionVersionOverride {
            read = ProgrammeDescriptionRead(description: read.description, version: descriptionVersionOverride)
        }
        if holdNextDescription {
            holdNextDescription = false
            await withCheckedContinuation { descriptionGate = $0 }
        }
        return read
    }
}

/// **Messpaket B-905 PR 5, Füllzeit** (Plan §4.6 Nr. 5, §23.8, §23.11): Liste und Raster so gebaut wie in der App
/// (`NowNextViewStore(container:sourceID:)`, `EPGGridViewStore(container:sourceID:)`, Wächter `.current` folgt dem
/// Freigabeschalter). **Start:** alle sichtbaren Zeilen bzw. Spuren melden sich im selben Augenblick an (die Seite
/// erscheint). **Ende:** die erste sichtbare Seite ist vollständig befüllt — einschließlich Sammelfenster (Liste 40 ms
/// bei offenem Schalter, Raster 120 ms). Abgetastet wird jede Millisekunde. Eigener Bestand mit Kennungsliste, 500
/// Sender, In-Memory-Container. Läuft nur mit Umgebungsschalter (`TEST_RUNNER_B905_MESS_FILL=1`,
/// `TEST_RUNNER_B905_MESS_OUTPUT=<Ordner>`), nie in der CI; der Schalter wird nur lokal und nie committet geöffnet.
@Suite("EPGGridViewStore · Füllzeit-Messung (B-905)", .serialized)
@MainActor
struct EPGFillTimeMeasureHostedTests {
    nonisolated private static let environment = ProcessInfo.processInfo.environment
    nonisolated private static func value(_ key: String) -> String? {
        for candidate in [key, "TEST_RUNNER_\(key)"] {
            if let value = environment[candidate], !value.isEmpty { return value }
        }
        return nil
    }
    private static let channels = 500
    private static let reps = 5

    private struct Seeded {
        let container: ModelContainer
        let sourceID: UUID
        let lookups: [LiveProgrammeLayout.ChannelLookup]
    }

    /// 500 Sender, je 48 Sendungen à 30 Minuten von −12 h bis +12 h um `now`, über den Produktionsschreibweg.
    private func seed(now: Date) async throws -> Seeded {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        let context = ModelContext(container)
        let source = Source(kind: .m3uURL, displayName: "Füllzeit")
        source.id = sourceID
        context.insert(source)
        try context.save()
        let anchor = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 1_800).rounded(.down) * 1_800)
        var programmes: [CachedProgrammeDTO] = []
        for channel in 0..<Self.channels {
            for slot in -24..<24 {
                let start = anchor.addingTimeInterval(Double(slot) * 1_800)
                programmes.append(CachedProgrammeDTO(
                    channelTvgID: "fill\(channel).de", title: "Sendung \(slot) auf \(channel)",
                    start: start, stop: start.addingTimeInterval(1_800)
                ))
            }
        }
        try await ChannelCacheRepository.make(modelContainer: container).replaceProgrammes(sourceID: sourceID, programmes)
        let lookups = try (0..<Self.channels).map { channel in
            try #require(LiveProgrammeLayout.channelLookup(tvgID: "fill\(channel).de", name: "Sender \(channel)", shiftSeconds: nil))
        }
        return Seeded(container: container, sourceID: sourceID, lookups: lookups)
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let span = start.duration(to: .now)
        return Double(span.components.seconds) * 1000 + Double(span.components.attoseconds) / 1e15
    }

    /// Tastet jede Millisekunde ab, höchstens 10 s.
    private func until(_ done: () -> Bool) async -> Bool {
        for _ in 0..<10_000 {
            if done() { return true }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return done()
    }

    private static func stats(_ values: [Double]) -> String {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return "keine Werte" }
        let median = sorted[sorted.count / 2]
        return String(format: "Median %.1f [%.1f–%.1f] (%@)", median, sorted.first!, sorted.last!,
                      values.map { String(format: "%.1f", $0) }.joined(separator: ", "))
    }

    @Test(.enabled(if: value("B905_MESS_FILL") == "1"))
    func fillTimeOfListAndGrid() async throws {
        let gate = EPGSourcesReleaseGate.isOfferedInThisBuild
        let now = Date.now
        let data = try await seed(now: now)
        var lines = ["B-905 Messpaket — Füllzeit Hosted, Schalter \(gate ? "offen" : "zu"), Wächter erzwungen "
            + "\(EPGConsumerGuard.current.isEnforced), \(Self.channels) Sender × 48 Sendungen, Median aus \(Self.reps), ms"]

        // Ende = die erwarteten Programmdaten sind da: Eine Zeile zählt erst mit ihrer laufenden
        // Sendung („Sendung 0 auf <Sender>"), eine Spur erst mit Sendungen und eben dieser darunter. Ein leerer
        // Eintrag oder eine leere Spur beendet die Zeit nicht; eine unvollständige Wiederholung geht nicht in den
        // Median ein und lässt den Test scheitern.
        var listInvalid = 0
        for size in [12, 64] {
            var fresh: [Double] = []
            for rep in 0..<Self.reps {
                // Jede Wiederholung eine andere Seite: kein Treffer im Speicher des Vorgängers.
                let offset = (rep * 70) % (Self.channels - size)
                let rows = Array(offset..<(offset + size))
                let store = NowNextViewStore(container: data.container, sourceID: data.sourceID)
                let start = ContinuousClock.now
                for row in rows { Task { await store.rowAppeared(data.lookups[row], at: now) } }
                let filled = await until {
                    rows.allSatisfy { store.entry(for: data.lookups[$0])?.now?.title == Self.runningTitle($0) }
                }
                let elapsed = Self.milliseconds(since: start)
                if filled { fresh.append(elapsed) } else { listInvalid += 1 }
            }
            lines.append("LISTE \(size) Zeilen | \(Self.stats(fresh)) | gültig \(fresh.count)/\(Self.reps)")
        }

        var grid: [Double] = []
        for rep in 0..<Self.reps {
            let offset = (rep * 70) % (Self.channels - 32)
            let lanes = Array(offset..<(offset + 32))
            let store = EPGGridViewStore(container: data.container, sourceID: data.sourceID)
            let start = ContinuousClock.now
            for lane in lanes { store.laneAppeared(data.lookups[lane]) }
            let filled = await until {
                lanes.allSatisfy { lane in
                    guard case .loaded(let laneData) = store.box(for: data.lookups[lane]).state else { return false }
                    return laneData.segments.contains { $0.programme?.title == Self.runningTitle(lane) }
                }
            }
            let elapsed = Self.milliseconds(since: start)
            if filled { grid.append(elapsed) }
        }
        lines.append("RASTER 32 Spuren | \(Self.stats(grid)) | gültig \(grid.count)/\(Self.reps)")

        let directory = URL(fileURLWithPath: Self.value("B905_MESS_OUTPUT") ?? URL.temporaryDirectory.path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "fill-hosted-\(gate ? "offen" : "zu").txt")
        try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        print("B905-MESS \(file.path)\n" + lines.joined(separator: "\n"))
        #expect(listInvalid == 0, "Liste: Wiederholungen ohne erwartete Programmdaten")
        #expect(grid.count == Self.reps, "Raster: Wiederholungen ohne erwartete Programmdaten")
    }

    /// Die laufende Sendung eines Senders im Bestand von `seed` (Halbstunde 0 um den Anker).
    private static func runningTitle(_ channel: Int) -> String { "Sendung 0 auf \(channel)" }
}

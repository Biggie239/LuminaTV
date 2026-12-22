import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
import IPTVEPG
import IPTVModels
import IPTVPresentation
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-898 R8b-1 (Hosted): Die Restzeit einer laufenden Zelle bleibt im **sichtbaren Ausschnitt**
/// vollständig, wenn die Zelle so weit hinter die Senderspalte gescrollt ist, dass nur noch die Haftreserve ihrer
/// Textstufe von ihr zu sehen ist — bei Standardschrift und den größten Schriftstufen.
///
/// Gemessen wird die echte Zelle in einem waagerechten Scrollbereich: der gemeldete Rahmen der Restzeit enthält den Haftversatz
/// der Zelle (`visualEffect`) bereits. Textstufe und Reserve kommen aus einer Breitenentscheidung mit dem Schriftfaktor der
/// Zeilenschrift.
@Suite @MainActor struct EPGGridStickyHostedTests {
    private final class Sink {
        var frames: [String: CGRect] = [:]
    }

    private struct Setup {
        let level: ProgrammeGridMetrics.RemainingTimeLevel
        let reserve: CGFloat
        let visible: CGFloat
        let column: CGFloat
    }

    private struct Measured {
        let text: CGRect
        let ideal: CGFloat
        let visible: ClosedRange<CGFloat>
        let level: ProgrammeGridMetrics.RemainingTimeLevel
        let pixel: CGFloat
        let detail: String
    }

    /// Eine laufende Zelle der Breite `width` in einem waagerechten Scrollbereich, so weit gescrollt, dass von ihr
    /// **Reserve + 2 pt** sichtbar bleiben. Die Schriftfaktoren kommen wie im Raster aus `@ScaledMetric`.
    private struct ScrolledCell: View {
        let width: CGFloat
        let report: (Setup) -> Void

        @Environment(\.dynamicTypeSize) private var dynamicTypeSize
        @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1
        @ScaledMetric(relativeTo: .caption) private var labelScale: CGFloat = 1
        @State private var position = ScrollPosition(x: 0)

        var body: some View {
            let metrics = EPGGridMetrics.make(
                availableWidth: 393, textScale: textScale, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize,
                labelScale: labelScale
            )
            let grid = metrics.programme
            let level = grid.remainingTimeLevel(cellWidth: width, textScale: labelScale)
            let reserve = grid.stickyLabelReserve(level: level, textScale: labelScale)
            let visible = min(width, reserve + 2)
            let now = Date.now
            let programme = GridProgramme(
                title: "Film", start: now.addingTimeInterval(-10 * 60), stop: now.addingTimeInterval(25 * 60)
            )
            let segment = EPGGridLayout.Segment.programme(programme, range: programme.start..<programme.stop)
            let presentation = EPGGridCellPresentation.make(segment: segment, laneHasProgrammes: true, at: now)
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    Color.clear.frame(width: metrics.columnWidth, height: metrics.laneHeight)
                    EPGGridCell(
                        segment: segment, laneHasProgrammes: true, kind: presentation.kind, state: presentation.state,
                        width: width, metrics: metrics
                    )
                    .designMeasured("epg-cell")
                }
            }
            .scrollPosition($position)
            .overlay(alignment: .topLeading) {
                // Ideale Breite der Restzeit in der gewählten Form, ohne Kürzung: Vergleichsmaß gegen die Rahmenbreite.
                Group {
                    if level == .shortRemaining {
                        Text("\(String(25)) Min")
                    } else {
                        Text("noch \(String(25)) Min.")
                    }
                }
                .font(TextRole.small.font)
                .fontWeight(.semibold)
                .monospacedDigit()
                .fixedSize()
                .opacity(0)
                .designMeasured("epg-ideal")
            }
            .frame(width: metrics.columnWidth + visible, height: metrics.laneHeight, alignment: .topLeading)
            .onAppear {
                position.scrollTo(x: width - visible)
                report(Setup(level: level, reserve: reserve, visible: visible, column: metrics.columnWidth))
            }
        }
    }

    private func measure(width: CGFloat, size: DynamicTypeSize) async throws -> Measured? {
        let sink = Sink()
        var setup: Setup?
        let root = ScrolledCell(width: width) { setup = $0 }
            .environment(\.dynamicTypeSize, size)
            .coordinateSpace(.named(DesignMeasure.space))
            .onPreferenceChange(DesignMeasureKey.self) { sink.frames = $0 }
            .ignoresSafeArea()
        let host = UIHostingController(rootView: root)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 900, height: 600)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        var stable = 0
        var previous: [String: CGRect]?
        for _ in 0..<125 {
            try? await Task.sleep(for: .milliseconds(40))
            host.view.layoutIfNeeded()
            let current = sink.frames
            if let used = setup, used.level == .none, current["epg-cell"] != nil { break }
            let ready = current["epg-remaining-frame"] != nil && current["epg-cell"] != nil && current["epg-ideal"] != nil
            stable = (ready && current == previous) ? stable + 1 : 0
            previous = current
            if stable >= 4 { break }
        }
        window.isHidden = true
        let used = try #require(setup, "Zelle nicht gebaut")
        let cell = try #require(sink.frames["epg-cell"], "Zelle nicht gemessen")
        guard used.level != .none else { return nil } // nichts passt: keine Restzeit, nichts zu messen
        let text = try #require(sink.frames["epg-remaining-frame"], "Restzeit nicht gemessen (Stufe \(used.level))")
        let ideal = try #require(sink.frames["epg-ideal"], "Idealbreite nicht gemessen").width
        // Der gemeldete Rahmen enthält den Haftversatz der Zelle (`visualEffect`) bereits: Er ist der sichtbare Rahmen.
        return Measured(
            text: text, ideal: ideal, visible: used.column...(used.column + used.visible),
            level: used.level, pixel: 1 / max(host.traitCollection.displayScale, 1),
            detail: "Rahmen \(text), Zelle \(cell), Spalte \(used.column), Reserve \(used.reserve)"
        )
    }

    /// Bleibt von einer laufenden Zelle genau die Reserve ihrer Stufe sichtbar, steht die Restzeit **vollständig** im
    /// sichtbaren Ausschnitt: nicht gekürzt (Rahmen so breit wie der ungekürzte Text) und zwischen Senderspalte und Zellende.
    @Test(arguments: [100, 130, 200, 400, 520] as [CGFloat], [DynamicTypeSize.large, .accessibility3, .accessibility5])
    func theRemainingTimeStaysCompleteWhenTheReserveIsVisible(width: CGFloat, size: DynamicTypeSize) async throws {
        guard let result = try await measure(width: width, size: size) else { return }
        let label = "Breite \(width), \(size), Stufe \(result.level) [\(result.detail)]"
        #expect(result.text.width >= result.ideal - result.pixel, "\(label): Restzeit gekürzt (\(result.text.width) von \(result.ideal))")
        #expect(result.text.minX >= result.visible.lowerBound - result.pixel, "\(label): beginnt hinter der Senderspalte (\(result.text.minX))")
        #expect(result.text.maxX <= result.visible.upperBound + result.pixel, "\(label): ragt über das Zellende (\(result.text.maxX))")
    }
}
#endif

// MARK: - Einzelweg: geschlossen und mit Beschreibung (B-905 PR 5d)

/// B-905 PR 5d: Geschlossen liest die Liste jede Zeile einzeln und ignoriert Epoche und Fassung (V-01, V-02); der
/// Beschreibungs-Speicher des Players bleibt auch offen bei der Einzellesung, prüft aber Epoche und Fassung (V-12).
/// (Gleiche Datei wie die übrigen Verbraucher-Tests: Hosted-Dateien stehen einzeln im pbxproj.)
@Suite("NowNextViewStore · Einzellesung")
@MainActor
struct NowNextViewStoreSingleReadHostedTests {
    typealias Lookup = NowNextViewStore.Lookup

    final class EpochBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: UInt64 = 100
        var current: UInt64 { lock.withLock { value } }
        func bump() { lock.withLock { value += 1 } }
    }

    nonisolated static let versionOne = EPGReadVersion(stores: [EPGReadStore(storeID: UUID(), access: .ownLegacy(generation: nil))])
    nonisolated static let versionTwo = EPGReadVersion(stores: [EPGReadStore(storeID: UUID(), access: .ownLegacy(generation: UUID()))])

    /// Einzelleser mit Fassung (Beschreibungs-Speicher, V-12) und Zähler; der Titel kommt vom `PageScript`.
    actor SingleScript: NowNextReading {
        private(set) var calls = 0
        private var version = NowNextViewStoreSingleReadHostedTests.versionOne
        private var title = "Einzeln"
        private var holdNext = false
        private var holdBeforeNext = false
        private var beforeGate: CheckedContinuation<Void, Never>?
        private var held: [CheckedContinuation<Void, Never>] = []

        func set(title: String? = nil, version: EPGReadVersion? = nil) {
            if let title { self.title = title }
            if let version { self.version = version }
        }
        func holdTheNextRead() { holdNext = true }
        /// Die nächste Lesung wartet **vor** dem Lesen (Titel und Fassung stehen erst danach fest).
        func holdTheNextReadBeforeReading() { holdBeforeNext = true }
        var isHoldingBefore: Bool { beforeGate != nil }
        func releaseBefore() {
            beforeGate?.resume()
            beforeGate = nil
        }
        var holding: Int { held.count }
        func release() {
            let all = held
            held.removeAll()
            for continuation in all { continuation.resume() }
        }

        nonisolated func nowNext(_ lookup: Lookup, sourceID: UUID, at: Date) async throws -> NowNext {
            try await nowNextRead(lookup, sourceID: sourceID, at: at).nowNext
        }

        func nowNextRead(_ lookup: Lookup, sourceID: UUID, at: Date) async throws -> NowNextReadResult {
            calls += 1
            if holdBeforeNext {
                holdBeforeNext = false
                await withCheckedContinuation { beforeGate = $0 }
            }
            let answerTitle = title
            let answerVersion = version
            if holdNext {
                holdNext = false
                await withCheckedContinuation { held.append($0) }
            }
            let programme = NowNext(
                now: ProgrammeInfo(title: answerTitle, start: at.addingTimeInterval(-600), stop: at.addingTimeInterval(3600)),
                next: nil
            )
            return NowNextReadResult(nowNext: programme, version: answerVersion)
        }
    }

    func lookup(_ id: String) throws -> Lookup {
        try #require(LiveProgrammeLayout.channelLookup(tvgID: id, name: "Sender \(id)", shiftSeconds: nil))
    }

    func waitUntil(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<400 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await condition()
    }

    @Test func closedGateListReadsEveryRowSingly() async throws {
        let epoch = EpochBox()
        let single = SingleScript()
        let page = NowNextPageReader(window: .milliseconds(10)) { _, _ in throw URLError(.cannotOpenFile) }
        let store = NowNextViewStore(
            reader: single, sourceID: UUID(), pageReader: page,
            consumerGuard: EPGConsumerGuard(isEnforced: false, epochSource: { epoch.current })
        )
        let lookups = try ["a", "b", "c"].map(lookup)
        let loads = lookups.map { lookup in Task { await store.rowAppeared(lookup, at: .now) } }
        for load in loads { await load.value }
        #expect(await single.calls == 3, "jede Zeile liest einzeln")
        #expect(page.readCount == 0, "der Seitenleser wird nie benutzt")
        #expect(lookups.allSatisfy { store.entry(for: $0)?.now?.title == "Einzeln" })
    }

    @Test func closedGateListIgnoresEpochAndVersion() async throws {
        let epoch = EpochBox()
        let single = SingleScript()
        let store = NowNextViewStore(
            reader: single, sourceID: UUID(), pageReader: nil,
            consumerGuard: EPGConsumerGuard(isEnforced: false, epochSource: { epoch.current })
        )
        let lookup = try lookup("a")
        let now = Date.now
        await store.rowAppeared(lookup, at: now)
        epoch.bump()
        #expect(!store.tick(lookup, at: now.addingTimeInterval(30)), "geschlossen veraltet kein Eintrag durch eine Epoche")
        await store.loadIfNeeded(lookup, at: now.addingTimeInterval(30))
        #expect(await single.calls == 1)
        await single.set(version: Self.versionTwo)
        await store.loadIfNeeded(lookup, at: now.addingTimeInterval(4000))
        #expect(await single.calls == 2)
    }

    // MARK: V-12

    /// V-23, Listen-Seite des Einzelwegs: Eine verspätete Lesung mit älterer Fassung veraltet
    /// weder die Einträge der neueren noch gilt sie als Wechsel.
    @Test func aLateSingleReadOfAnOlderVersionNeverOutdatesANewerEntry() async throws {
        let epoch = EpochBox()
        let single = SingleScript()
        let store = NowNextViewStore(
            reader: single, sourceID: UUID(), pageReader: nil,
            consumerGuard: EPGConsumerGuard(isEnforced: true, epochSource: { epoch.current })
        )
        let (one, two) = try (lookup("a"), lookup("b"))
        let now = Date.now
        await single.set(title: "A alt", version: Self.versionOne)
        await single.holdTheNextRead()
        let late = Task { await store.rowAppeared(one, at: now) }
        #expect(await waitUntil { await single.holding == 1 })
        await single.set(title: "B", version: Self.versionTwo)
        await store.rowAppeared(two, at: now)
        await single.release()
        await late.value
        #expect(!store.tick(two, at: now), "der Eintrag der neueren Fassung bleibt gültig")
        #expect(store.entry(for: two)?.now?.title == "B")
        #expect(store.entry(for: one)?.now?.title == "B", "die verspätete Lesung wurde verworfen und neu gefragt")
        #expect(await single.calls == 3)
    }

    /// Einzelweg der Liste: Die Fassungsordnung hängt nicht an der Startreihenfolge.
    @Test func theSingleReadVersionOrderDoesNotDependOnTheStartOrder() async throws {
        let epoch = EpochBox()
        let single = SingleScript()
        let store = NowNextViewStore(
            reader: single, sourceID: UUID(), pageReader: nil,
            consumerGuard: EPGConsumerGuard(isEnforced: true, epochSource: { epoch.current })
        )
        let (one, two) = try (lookup("a"), lookup("b"))
        let now = Date.now
        await single.holdTheNextReadBeforeReading()
        let first = Task { await store.rowAppeared(one, at: now) } // startet zuerst, liest später
        #expect(await waitUntil { await single.isHoldingBefore })
        await single.set(title: "A", version: Self.versionOne)
        await single.holdTheNextRead() // Lesung 2 liest A und hält ihre Antwort
        let second = Task { await store.rowAppeared(two, at: now) }
        #expect(await waitUntil { await single.holding == 1 })
        await single.set(title: "B", version: Self.versionTwo) // der Bestand wechselt; Lesung 1 liest B
        await single.releaseBefore()
        await first.value
        #expect(store.entry(for: one)?.now?.title == "B")
        await single.release() // Antwort 2 (A) trifft danach ein
        await second.value
        #expect(store.entry(for: one)?.now?.title == "B")
        #expect(!store.tick(one, at: now), "B bleibt gültig")
        #expect(store.entry(for: two)?.now?.title == "B", "die ältere Antwort wurde verworfen und neu gefragt")
    }

    /// Einzelweg: Ein abgebrochener Aufrufer übernimmt auch den erfolgreichen Rücklauf nicht.
    @Test func aCancelledSingleReadWritesAndOutdatesNothing() async throws {
        let epoch = EpochBox()
        let single = SingleScript()
        let store = NowNextViewStore(
            reader: single, sourceID: UUID(), pageReader: nil,
            consumerGuard: EPGConsumerGuard(isEnforced: true, epochSource: { epoch.current })
        )
        let (one, two) = try (lookup("a"), lookup("b"))
        let now = Date.now
        await store.rowAppeared(one, at: now)
        await single.set(title: "Anders", version: Self.versionTwo)
        await single.holdTheNextRead()
        let task = Task { await store.rowAppeared(two, at: now) }
        #expect(await waitUntil { await single.holding == 1 })
        store.rowDisappeared(two) // die Zeile ist verschwunden: niemand braucht den Sender mehr
        task.cancel()
        await single.release()
        await task.value
        #expect(store.entry(for: two) == nil)
        #expect(!store.tick(one, at: now))
    }

    @Test func theDescriptionStoreStaysSingleReadButChecksEpochAndVersion() async throws {
        let epoch = EpochBox()
        let single = SingleScript()
        let store = NowNextViewStore(
            reader: single, sourceID: UUID(), pageReader: nil,
            consumerGuard: EPGConsumerGuard(isEnforced: true, epochSource: { epoch.current })
        )
        let (one, two) = try (lookup("a"), lookup("b"))
        await single.set(title: "Alt")
        await single.holdTheNextRead()
        let load = Task { await store.rowAppeared(one, at: .now) }
        #expect(await waitUntil { await single.holding == 1 })
        await single.set(title: "Neu")
        epoch.bump()
        await single.release()
        await load.value
        #expect(store.entry(for: one)?.now?.title == "Neu", "die Antwort über das Ereignis hinweg wurde verworfen")
        #expect(await single.calls == 2, "jede Zeile liest einzeln, auch offen")

        // Andere Fassung: der übrige Eintrag veraltet.
        await single.set(version: Self.versionTwo)
        await store.rowAppeared(two, at: .now)
        #expect(store.tick(one, at: .now))
    }
}

// MARK: - Rückweg Freigabeschalter: die Senderliste (B-905 PR 5d)

/// **Rückweg Freigabeschalter** (Plan §22, §23.11): Die Senderliste liest bei geschlossenem Schalter jede Zeile einzeln.
/// **Diese Suite nutzt nur API, die es auch auf der Basis gibt** (`NowNextViewStore(reader:sourceID:)`, `rowAppeared`,
/// `tick`, `suspend`/`resume`); ihre Erwartungen wurden einmal auf `origin/release/2.0` @ `e8e89519e` gemessen und
/// gelten unverändert auf dem Zweig (Messprotokoll im PR).
@Suite("NowNextViewStore · Schalter zu (Basis-API)")
@MainActor
struct NowNextListClosedGateHostedTests {
    private actor Counting: NowNextReading {
        private(set) var calls: [NowNextViewStore.Lookup] = []
        private var failNext = false
        private var title = "Eins"

        func set(title: String) { self.title = title }
        func failTheNextRead() { failNext = true }

        func nowNext(_ lookup: NowNextViewStore.Lookup, sourceID: UUID, at: Date) async throws -> NowNext {
            calls.append(lookup)
            if failNext {
                failNext = false
                throw URLError(.cannotOpenFile)
            }
            return NowNext(
                now: ProgrammeInfo(title: title, start: at.addingTimeInterval(-60), stop: at.addingTimeInterval(60)), next: nil
            )
        }
    }

    private func lookup(_ id: String) throws -> NowNextViewStore.Lookup {
        try #require(LiveProgrammeLayout.channelLookup(tvgID: id, name: "Sender \(id)", shiftSeconds: nil))
    }

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<400 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    @Test func everyRowReadsSinglyAndDuplicatesShareOneRead() async throws {
        let reader = Counting()
        let store = NowNextViewStore(
            reader: reader, sourceID: UUID(), consumerGuard: EPGConsumerGuard(isEnforced: false)
        )
        let (a, b) = try (lookup("a"), lookup("b"))
        let loads = [a, b, a].map { lookup in Task { await store.rowAppeared(lookup, at: .now) } }
        for load in loads { await load.value }
        let calls = await reader.calls
        #expect(calls.count == 2)
        #expect(Set(calls) == [a, b])
        #expect(store.entry(for: a)?.now?.title == "Eins")
    }

    @Test func anEntryExpiresAfterItsProgrammeAndIsReplacedOnReload() async throws {
        let reader = Counting()
        let store = NowNextViewStore(
            reader: reader, sourceID: UUID(), consumerGuard: EPGConsumerGuard(isEnforced: false)
        )
        let a = try lookup("a")
        let now = Date.now
        await store.rowAppeared(a, at: now)
        #expect(!store.tick(a, at: now.addingTimeInterval(30)))
        #expect(store.tick(a, at: now.addingTimeInterval(90)))
        #expect(store.entry(for: a)?.now?.title == "Eins", "der abgelaufene Eintrag bleibt bis zum Ersatz")
        await reader.set(title: "Zwei")
        await store.loadIfNeeded(a, at: now.addingTimeInterval(90))
        #expect(store.entry(for: a)?.now?.title == "Zwei")
        #expect(await reader.calls.count == 2)
    }

    @Test func aFailedReloadClearsAnExpiredEntryOnly() async throws {
        let reader = Counting()
        let store = NowNextViewStore(
            reader: reader, sourceID: UUID(), consumerGuard: EPGConsumerGuard(isEnforced: false)
        )
        let (expiring, fresh) = try (lookup("a"), lookup("b"))
        let now = Date.now
        await store.rowAppeared(expiring, at: now)
        await store.rowAppeared(fresh, at: now.addingTimeInterval(80))
        await reader.failTheNextRead()
        await store.loadIfNeeded(expiring, at: now.addingTimeInterval(90))
        #expect(store.entry(for: expiring) == nil)
        #expect(store.entry(for: fresh)?.now?.title == "Eins")
    }

    @Test func resumeReplaysEveryVisibleRowWithoutBundling() async throws {
        let reader = Counting()
        let store = NowNextViewStore(
            reader: reader, sourceID: UUID(), consumerGuard: EPGConsumerGuard(isEnforced: false)
        )
        let (a, b) = try (lookup("a"), lookup("b"))
        store.suspend()
        await store.rowAppeared(a, at: .now)
        await store.rowAppeared(b, at: .now)
        #expect(await reader.calls.isEmpty)
        store.resume()
        #expect(await waitUntil { store.entry(for: a) != nil && store.entry(for: b) != nil })
        #expect(await reader.calls.count == 2)
    }
}

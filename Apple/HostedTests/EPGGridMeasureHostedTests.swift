import SwiftData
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
/// B-898 R8b-1 (Hosted, Fassung 2 F4): Die Senderspalte und die Zeitleiste des Programm-Rasters an der
/// Schwelle 700 pt der Rasterbreite (699 und 700) bei Standardschrift und größten Schriftstufen.
///
/// Gemessen werden die echten Bausteine (`EPGChannelCell`, `EPGTimeHeader`) mit den Maßen aus
/// `EPGGridMetrics.make` — genau so, wie `EPGGridView` sie baut (`@ScaledMetric(relativeTo: .body)`,
/// `dynamicTypeSize`). Soll: Das Logofeld hat die Größe seiner Klasse (699 schmal 60 × 40, 700 breit 72 × 48) und
/// liegt in der Spalte; der Sendername (bei großer Schrift zweizeilig) bleibt in Spalte und Spur; jede
/// Zeitbeschriftung liegt in der Höhe der Zeitleiste, und zwei Beschriftungen berühren sich nie.
/// Eigene Daten, kein Zustand aus dem Host.
@Suite @MainActor struct EPGGridMeasureHostedTests {
    private final class Sink {
        var frames: [String: CGRect] = [:]
    }

    /// Baut die Maße wie `EPGGridView` und stellt Zeitleiste und Senderzelle untereinander.
    private struct Probe: View {
        let width: CGFloat
        let name: String
        let window: Range<Date>
        let report: (EPGGridMetrics) -> Void

        @Environment(\.dynamicTypeSize) private var dynamicTypeSize
        @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1

        var body: some View {
            let metrics = EPGGridMetrics.make(
                availableWidth: width, textScale: textScale, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
            )
            VStack(alignment: .leading, spacing: 0) {
                EPGTimeHeader(window: window, metrics: metrics)
                EPGChannelCell(
                    channel: CachedChannelSnapshot(streamID: "m1", name: name, kind: .live, sourceID: nil),
                    metrics: metrics, isFavorite: false,
                    onStart: {}, onScrollToNow: {}, onToggleFavorite: {}
                )
            }
            .onAppear { report(metrics) }
        }
    }

    /// Festes Zeitfenster: 36 Stunden ab einem festen Zeitpunkt. Es enthält in jeder Zeitzone mindestens
    /// eine Ortszeit-Mitternacht, deren Beschriftung der Test ausdrücklich einfordert.
    private static let fixedWindow: Range<Date> = {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        return start..<start.addingTimeInterval(36 * 3600)
    }()

    private static func tickID(_ date: Date) -> String { "epg-tick-\(Int(date.timeIntervalSince1970))" }

    private struct Result {
        let frames: [String: CGRect]
        let metrics: EPGGridMetrics
        let pixel: CGFloat
    }

    private func render(
        width: CGFloat, size: DynamicTypeSize, name: String, scheme: ColorScheme = .light
    ) async throws -> Result {
        let sink = Sink()
        var captured: EPGGridMetrics?
        let window = Self.fixedWindow
        let root = Probe(width: width, name: name, window: window) { captured = $0 }
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, scheme)
            .frame(width: width, height: 1200, alignment: .topLeading)
            .coordinateSpace(.named(DesignMeasure.space))
            .onPreferenceChange(DesignMeasureKey.self) { sink.frames = $0 }
            .ignoresSafeArea()
        let host = UIHostingController(rootView: root)
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "keine Fenster-Szene im Test-Host"
        )
        let window2 = UIWindow(windowScene: scene)
        window2.frame = CGRect(x: 0, y: 0, width: width, height: 1200)
        window2.rootViewController = host
        window2.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        var stable = 0
        var previous: [String: CGRect]?
        for _ in 0..<125 {
            try? await Task.sleep(for: .milliseconds(40))
            host.view.layoutIfNeeded()
            let current = sink.frames
            // Bereit erst, wenn Logo, Name und **alle** erwarteten Zeitmarken (samt Mitternacht) gemeldet sind.
            var ready = current["epg-logo"] != nil && current["epg-name"] != nil
            if ready, let metrics = captured {
                ready = EPGGridLayout.tickDates(in: window, step: metrics.tickStep)
                    .allSatisfy { current[Self.tickID($0)] != nil }
            } else {
                ready = false
            }
            stable = (ready && current == previous) ? stable + 1 : 0
            previous = current
            if stable >= 3 { break }
        }
        window2.isHidden = true
        return Result(
            frames: sink.frames, metrics: try #require(captured, "Maße nicht gebaut"),
            pixel: 1 / max(host.traitCollection.displayScale, 1)
        )
    }

    nonisolated static let sizes: [DynamicTypeSize] = [.large, .accessibility3, .accessibility5]
    private static let longName = "Deutschland Sportkanal Extra HD"

    @Test(arguments: [699, 700] as [CGFloat], EPGGridMeasureHostedTests.sizes)
    func theLogoFieldHasTheSizeOfItsClassAndSitsInTheColumn(width: CGFloat, size: DynamicTypeSize) async throws {
        let result = try await render(width: width, size: size, name: Self.longName)
        let logo = try #require(result.frames["epg-logo"], "Logo nicht gemessen")
        let expected = LogoFieldMetrics.field(role: .compact, class: width < 700 ? .small : .regular)
        #expect(result.metrics.logoClass == (width < 700 ? .small : .regular))
        #expect(abs(logo.width - expected.width) <= result.pixel, "Breite \(logo.width), Soll \(expected.width)")
        #expect(abs(logo.height - expected.height) <= result.pixel, "Höhe \(logo.height), Soll \(expected.height)")
        #expect(logo.minX >= -result.pixel && logo.maxX <= result.metrics.columnWidth + result.pixel)
        #expect(logo.minY >= -result.pixel)
    }

    @Test(arguments: [699, 700] as [CGFloat], EPGGridMeasureHostedTests.sizes)
    func theChannelNameStaysInColumnAndLane(width: CGFloat, size: DynamicTypeSize) async throws {
        let result = try await render(width: width, size: size, name: Self.longName)
        let logo = try #require(result.frames["epg-logo"])
        let name = try #require(result.frames["epg-name"], "Name nicht gemessen")
        let column = result.metrics.columnWidth
        let lane = result.metrics.laneHeight
        // Der Rahmen der Zeitleiste liegt über der Zelle; die Zelle beginnt darunter.
        let top = result.metrics.headerHeight
        #expect(name.minX >= -result.pixel && name.maxX <= column + result.pixel, "Name \(name) in Spalte \(column)")
        #expect(name.minY >= logo.maxY - result.pixel, "Name liegt unter dem Logo")
        #expect(name.maxY <= top + lane + result.pixel, "Name \(name.maxY) in Spur bis \(top + lane)")
    }

    /// Bei Bedienungshilfe-Schrift steht der lange Name in **zwei** Zeilen (nicht in einer abgeschnittenen, nicht in
    /// dreien): Die Höhe liegt bei zwei Zeilen der Schriftrolle Mini, verkleinert um den Schrumpffaktor 0,85
    /// (gemessen 1,71 Zeilenhöhen).
    @Test(arguments: [699, 700] as [CGFloat])
    func aLongNameWrapsToTwoLinesAtAccessibilitySizes(width: CGFloat) async throws {
        let result = try await render(width: width, size: .accessibility5, name: Self.longName)
        let name = try #require(result.frames["epg-name"])
        let traits = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        let line = UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: traits).lineHeight
        #expect(name.height >= line * 1.5, "Name \(name.height) hoch, eine Zeile \(line): nur eine Zeile?")
        #expect(name.height <= line * 2.2, "Name \(name.height) hoch, eine Zeile \(line): mehr als zwei Zeilen?")
    }

    @Test(arguments: [699, 700] as [CGFloat], EPGGridMeasureHostedTests.sizes)
    func timeLabelsFitTheHeaderAndNeverTouch(width: CGFloat, size: DynamicTypeSize) async throws {
        // Hell und dunkel: Das Farbschema wird dem Aufbau ausdrücklich übergeben, nicht aus der Umgebung gelesen.
        for scheme in [ColorScheme.light, .dark] {
            try await checkTimeLabels(width: width, size: size, scheme: scheme)
        }
    }

    private func checkTimeLabels(width: CGFloat, size: DynamicTypeSize, scheme: ColorScheme) async throws {
        let result = try await render(width: width, size: size, name: "Eins", scheme: scheme)
        let window = Self.fixedWindow
        // Erwartete Zeitmarken des festen Fensters, einschließlich der Mitternacht — jede fehlende Messung ist rot.
        let expected = EPGGridLayout.tickDates(in: window, step: result.metrics.tickStep)
        let midnights = EPGGridLayout.midnightMarkers(in: window)
        #expect(!midnights.isEmpty, "das feste Fenster enthält keine Mitternacht")
        #expect(expected.count >= 24, "zu wenige erwartete Zeitmarken: \(expected.count)")
        for tick in midnights {
            #expect(expected.contains(tick), "Mitternacht \(tick) ist keine erwartete Zeitmarke")
        }
        var ticks: [CGRect] = []
        for date in expected {
            let frame = try #require(result.frames[Self.tickID(date)], "Zeitmarke \(date) nicht gemessen")
            ticks.append(frame)
        }
        ticks.sort { $0.minX < $1.minX }
        let header = result.metrics.headerHeight
        for tick in ticks {
            #expect(tick.minY >= -result.pixel, "Beschriftung \(tick) über der Zeitleiste (Höhe \(header))")
            #expect(tick.maxY <= header + result.pixel, "Beschriftung \(tick) unter der Zeitleiste (Höhe \(header))")
        }
        for (first, second) in zip(ticks, ticks.dropFirst()) {
            #expect(second.minX >= first.maxX - result.pixel, "Beschriftungen berühren sich: \(first) / \(second)")
        }
    }

    // MARK: - Restzeit der laufenden Zelle

    /// Rendert eine laufende Zelle der Breite `width` und liefert, was sie als Restzeit und Zeitspanne zeichnet.
    private func runningCell(width: CGFloat, size: DynamicTypeSize) async throws -> (remaining: String?, range: String?) {
        let now = Date.now
        let programme = GridProgramme(
            title: "Film", start: now.addingTimeInterval(-10 * 60), stop: now.addingTimeInterval(25 * 60)
        )
        let segment = EPGGridLayout.Segment.programme(programme, range: programme.start..<programme.stop)
        let presentation = EPGGridCellPresentation.make(segment: segment, laneHasProgrammes: true, at: now)
        let metrics = EPGGridMetrics.make(
            availableWidth: 393, textScale: size.isAccessibilitySize ? 3 : 1, isAccessibilitySize: size.isAccessibilitySize
        )
        let sink = TextSink()
        let root = EPGGridCell(
            segment: segment, laneHasProgrammes: true, kind: presentation.kind, state: presentation.state,
            width: width, metrics: metrics
        )
        .environment(\.dynamicTypeSize, size)
        .frame(width: width, height: metrics.laneHeight, alignment: .topLeading)
        .onPreferenceChange(DesignTextKey.self) { sink.texts = $0 }
        let host = UIHostingController(rootView: root)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: metrics.laneHeight)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(300))
        host.view.layoutIfNeeded()
        window.isHidden = true
        return (sink.texts["epg-remaining"], sink.texts["epg-range"])
    }

    private final class TextSink {
        var texts: [String: String] = [:]
    }

    /// Unter wie über der alten Grenze 150 pt steht die Restzeit; die Zeitspanne erst ab 180 pt, nie ohne Restzeit.
    @Test(arguments: [80, 104, 120, 149, 151, 179, 181, 300] as [CGFloat])
    func aRunningCellShowsItsRemainingTimeBeforeItsRange(width: CGFloat) async throws {
        let cell = try await runningCell(width: width, size: .large)
        let remaining = try #require(cell.remaining, "Breite \(width): keine Restzeit")
        #expect(remaining == "25" || remaining == "26", "Restzeit \(remaining)")
        if width >= 180 {
            #expect(cell.range != nil, "Breite \(width): Zeitspanne fehlt")
        } else {
            #expect(cell.range == nil, "Breite \(width): Zeitspanne vor der Restzeit gekürzt, nicht entfallen")
        }
    }

    /// Eine Zelle, in der nichts mehr passt (30 pt), zeigt keine Zeile — und keine Zeitspanne allein.
    @Test func aCellTooNarrowForTextShowsNoTimeLine() async throws {
        let cell = try await runningCell(width: 30, size: .large)
        #expect(cell.remaining == nil && cell.range == nil)
    }
}
#endif

// MARK: - Offener Weg (B-905 PR 5d) — Raster-Speicher; gleiche Datei wie die Messsuite: Hosted-Dateien stehen einzeln im pbxproj

/// B-905 PR 5d, Plan §23.6: Das Raster prüft offen Epoche und Lesefassung (V-13 bis V-15, Rasterfehler, Wiederholung).
/// Der Wächter ist injiziert; „Ereignis gesendet“ ist das Hochzählen des Zählers ohne Zustellung. Zeitdeckel überall.
@Suite("EPGGridViewStore · Offener Weg")
@MainActor
struct EPGGridViewStoreCheckedReadHostedTests {
    final class EpochBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: UInt64 = 300
        var current: UInt64 { lock.withLock { value } }
        func bump() { lock.withLock { value += 1 } }
    }

    static let otherVersion = EPGReadVersion(stores: [EPGReadStore(storeID: UUID(), access: .ownLegacy(generation: UUID()))])

    struct Fixture {
        let store: EPGGridViewStore
        let reader: ScriptedGridReader
        let epoch: EpochBox
        let now: Date
    }

    /// Eine verstellbare Uhr für Ankerwechsel.
    @MainActor final class GridTestClock {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    func makeFixture(
        clock: GridTestClock? = nil, enforced: Bool, retryDelay: Duration = .milliseconds(30),
        batchDelay: Duration = .milliseconds(5)
    ) throws -> Fixture {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        let now = clock?.now ?? Date.now
        let context = ModelContext(container)
        for (id, title) in [("doku.one", "Laufend"), ("doku.two", "Zweiter")] {
            context.insert(CachedProgramme(
                channelTvgID: id, title: title, desc: id == "doku.one" ? "Läuft gerade" : nil,
                start: now.addingTimeInterval(-1800), stop: now.addingTimeInterval(1800), sourceID: sourceID
            ))
        }
        try context.save()
        let reader = ScriptedGridReader(store: ProgrammeStore.make(modelContainer: container))
        let epoch = EpochBox()
        let store = EPGGridViewStore(
            reader: reader, sourceID: sourceID, clock: { clock?.now ?? Date.now },
            batchDelay: batchDelay, retryDelay: retryDelay,
            consumerGuard: EPGConsumerGuard(isEnforced: enforced, epochSource: { epoch.current })
        )
        return Fixture(store: store, reader: reader, epoch: epoch, now: now)
    }

    func lookup(_ id: String = "doku.one") throws -> EPGGridViewStore.Lookup {
        try #require(LiveProgrammeLayout.channelLookup(tvgID: id, name: "Sender \(id)", shiftSeconds: nil))
    }

    func isLoaded(_ state: EPGGridLaneState) -> Bool {
        if case .loaded = state { true } else { false }
    }

    func waitUntil(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<500 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await condition()
    }

    func programme(_ fx: Fixture) -> GridProgramme {
        GridProgramme(title: "Laufend", start: fx.now.addingTimeInterval(-1800), stop: fx.now.addingTimeInterval(1800))
    }

    @Test func closedGateGridIgnoresEpochAndVersion() async throws {
        let fx = try makeFixture(enforced: false)
        let lane = try lookup()
        fx.store.laneAppeared(lane)
        #expect(await waitUntil { isLoaded(fx.store.box(for: lane).state) })
        fx.store.suspend()
        fx.epoch.bump()
        await fx.reader.overrideVersion(Self.otherVersion)
        let epochBefore = fx.store.epoch
        fx.store.resume()
        try? await Task.sleep(for: .milliseconds(40))
        #expect(fx.store.epoch == epochBefore, "geschlossen löst weder ein Ereignis noch eine Fassung etwas aus")
        #expect(await fx.reader.calls.count == 1)
    }

    @Test func b9AChangedVersionInvalidatesTheGrid() async throws {
        let fx = try makeFixture(enforced: true)
        let (first, second) = try (lookup(), lookup("doku.two"))
        fx.store.laneAppeared(first)
        #expect(await waitUntil { isLoaded(fx.store.box(for: first).state) })
        // Dieselbe Generation, andere Lesefassung (Reihenfolge der Bestände geändert).
        await fx.reader.overrideVersion(Self.otherVersion)
        let epochBefore = fx.store.epoch
        fx.store.laneAppeared(second)
        #expect(await waitUntil { fx.store.epoch > epochBefore }, "die neue Fassung hat alles verworfen")
        #expect(await waitUntil { isLoaded(fx.store.box(for: first).state) && isLoaded(fx.store.box(for: second).state) })
    }

    @Test func b9AnAnswerAcrossAnEventIsDiscarded() async throws {
        let fx = try makeFixture(enforced: true)
        let lane = try lookup()
        await fx.reader.holdNextAnswer()
        fx.store.laneAppeared(lane)
        #expect(await waitUntil { await fx.reader.isHolding })
        let epochBefore = fx.store.epoch
        fx.epoch.bump() // Ereignis gesendet, nicht zugestellt
        await fx.reader.release()
        #expect(await waitUntil { fx.store.epoch > epochBefore }, "die überquerte Antwort wurde verworfen")
        #expect(await waitUntil { isLoaded(fx.store.box(for: lane).state) })
        #expect(await fx.reader.calls.count == 2, "danach wurde neu gelesen")
    }

    @Test func b9ResumeAfterAnEventReloadsEverything() async throws {
        let fx = try makeFixture(enforced: true)
        let lane = try lookup()
        fx.store.laneAppeared(lane)
        #expect(await waitUntil { isLoaded(fx.store.box(for: lane).state) })
        fx.store.suspend()
        fx.epoch.bump()
        let epochBefore = fx.store.epoch
        fx.store.resume()
        #expect(fx.store.epoch > epochBefore)
        #expect(await waitUntil { await fx.reader.calls.count == 2 && isLoaded(fx.store.box(for: lane).state) })
    }

    @Test func anErrorAcrossAnEventDoesNotSetFailed() async throws {
        let fx = try makeFixture(enforced: true)
        let lane = try lookup()
        await fx.reader.holdTheNextAnswerThenFail()
        fx.store.laneAppeared(lane)
        #expect(await waitUntil { await fx.reader.isHolding })
        fx.epoch.bump()
        await fx.reader.release()
        #expect(await waitUntil { isLoaded(fx.store.box(for: lane).state) }, "neu gelesen statt `.failed`")
        #expect(fx.store.box(for: lane).state != .failed)
    }

    @Test func aDelayedRetryFromBeforeAnEventReadsEverythingAgain() async throws {
        let fx = try makeFixture(enforced: true, retryDelay: .milliseconds(80))
        let lane = try lookup()
        await fx.reader.failNext(1)
        fx.store.laneAppeared(lane)
        #expect(await waitUntil { fx.store.box(for: lane).state == .failed })
        let epochBefore = fx.store.epoch
        fx.epoch.bump() // Ereignis, bevor der Wiederholungsauftrag läuft
        #expect(await waitUntil { fx.store.epoch > epochBefore }, "der Wiederholungsauftrag erkennt die überholte Epoche")
        #expect(await waitUntil { isLoaded(fx.store.box(for: lane).state) })
    }

    @Test func b10ALateDescriptionOfAnOldEpochIsDropped() async throws {
        let fx = try makeFixture(enforced: true)
        let lane = try lookup()
        fx.store.laneAppeared(lane)
        #expect(await waitUntil { isLoaded(fx.store.box(for: lane).state) })
        await fx.reader.holdTheNextDescription()
        let request = Task { await fx.store.programmeDescription(for: lane, programme: programme(fx)) }
        #expect(await waitUntil { await fx.reader.isHoldingDescription })
        fx.store.invalidateAll() // Stand ersetzt, während die Beschreibung unterwegs ist
        await fx.reader.release()
        let result = await request.value
        #expect(result.outcome == .discarded, "verworfen ist nicht „keine Beschreibung“")
        #expect(!fx.store.accepts(result))
    }

    @Test func aSupersededDescriptionRequestIsNotAssigned() async throws {
        let fx = try makeFixture(enforced: true)
        let lane = try lookup()
        fx.store.laneAppeared(lane)
        #expect(await waitUntil { isLoaded(fx.store.box(for: lane).state) })
        await fx.reader.holdTheNextDescription()
        let older = Task { await fx.store.programmeDescription(for: lane, programme: programme(fx)) }
        #expect(await waitUntil { await fx.reader.isHoldingDescription })
        let newer = await fx.store.programmeDescription(for: lane, programme: programme(fx))
        await fx.reader.release()
        let olderResult = await older.value
        #expect(fx.store.accepts(newer))
        #expect(!fx.store.accepts(olderResult), "nur die jüngste Anfrage darf zuweisen")
    }

    @Test func closedGateDescriptionIsReturnedAsBefore() async throws {
        let fx = try makeFixture(enforced: false)
        let lane = try lookup()
        fx.store.laneAppeared(lane)
        #expect(await waitUntil { isLoaded(fx.store.box(for: lane).state) })
        await fx.reader.holdTheNextDescription()
        let request = Task { await fx.store.programmeDescription(for: lane, programme: programme(fx)) }
        #expect(await waitUntil { await fx.reader.isHoldingDescription })
        fx.store.invalidateAll()
        await fx.reader.release()
        let result = await request.value
        #expect(result.outcome == .text("Läuft gerade"))
        #expect(fx.store.accepts(result))
        // Eine geleerte Spur kennt ihren Sender nicht mehr: wie bisher „keine Beschreibung“, nie „verworfen“.
        let afterwards = await fx.store.programmeDescription(for: lane, programme: programme(fx))
        #expect(afterwards.outcome == .text(nil))
    }
}

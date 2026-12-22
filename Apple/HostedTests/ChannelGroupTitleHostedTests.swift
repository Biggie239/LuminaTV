import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-898 R8a-2 (Hosted): Der Gruppenname der **Live-Senderliste** — Lage, Rand nach Fensterbreite, Logofeld aus derselben
/// Messung, und derselbe Titel an derselben Stelle im Lade- und im Leerzustand (Plan 6.1). Die echte Ansicht wird in
/// festen Fensterbreiten gerendert (Size Class ausdrücklich kompakt, auch bei 626 pt und mehr). Der Gruppenname im
/// echten Navigationsstapel (Sperrtest) steht in `PosterGridNavigationTitleHostedTests` für alle drei Rasterarten.
///
/// **Deterministisch:** eigener Speicher im Arbeitsspeicher, eigene `UserDefaults`, kein Jugendschutz, keine Quelle mit
/// Programmdaten (die Liste zeigt die kompakte Zeile).
@Suite @MainActor struct ChannelGroupTitleHostedTests {
    private typealias Harness = PosterGridMeasureHarness

    private final class Sink {
        var frames: [String: CGRect] = [:]
    }

    /// Setzt die Ansicht in ein eigenes Fenster der Test-Szene (Muster der übrigen Messtests).
    private func present<Root: View>(
        _ root: Root, size: CGSize
    ) throws -> (UIHostingController<Root>, UIWindow) {
        let host = UIHostingController(rootView: root)
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "keine Fenster-Szene im Test-Host"
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = host
        window.makeKeyAndVisible()
        return (host, window)
    }

    private func insertProgramme(into context: ModelContext, sourceID: UUID) {
        context.insert(CachedProgramme(
            channelTvgID: "probe", title: "Probe", start: .now.addingTimeInterval(-600),
            stop: .now.addingTimeInterval(3_000), sourceID: sourceID
        ))
    }

    /// Legt die gewählte Ansicht (Altwert-Schlüssel) und „Programm anzeigen“ (neuer Schlüssel) im Testspeicher ab.
    private func storeChoice(layout: LiveCategoryLayout?, programmeRaw: String?, in defaults: UserDefaults) {
        defaults.set(layout?.rawValue, forKey: LiveCategoryLayout.storageKey)
        defaults.set(programmeRaw, forKey: LiveCategoryChoice.programmeStorageKey)
    }

    private struct Reading {
        let frames: [String: CGRect]
        let firstFrames: [String: CGRect]
    }

    private func render(
        width: CGFloat, channelCount: Int, type: DynamicTypeSize = .large, screen: Harness.Screen = .live,
        layout: LiveCategoryLayout? = nil, programmeRaw: String? = nil
    ) async throws -> Reading {
        let sourceID = UUID()
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = container.mainContext
        let source = Source(kind: .xtream, displayName: "Probe")
        source.id = sourceID
        context.insert(source)
        for index in 0..<channelCount {
            context.insert(CachedChannel(
                streamID: "\(index)", name: "Sender \(String(format: "%03d", index))",
                groupTitle: Harness.groupTitle, kind: screen.channelKind, sourceID: sourceID
            ))
        }
        // Mit gewählter Ansicht: Programmdaten der Quelle, damit „Raster“ angeboten und gespeichert gilt.
        if layout != nil || programmeRaw != nil { insertProgramme(into: context, sourceID: sourceID) }
        try context.save()
        let model = try await Harness.makeModel(.none, sourceID: sourceID, screen: screen)
        let (defaults, suiteName) = try Harness.isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        storeChoice(layout: layout, programmeRaw: programmeRaw, in: defaults)
        let sink = Sink()
        let height: CGFloat = 1_200
        let root = Harness.screenView(screen, sourceID: sourceID, channelCount: nil)
            .environment(model)
            .environment(ImportFlowController())
            .environment(ArtworkLoaderProvider(container: container))
            .environment(\.horizontalSizeClass, .compact)
            .environment(\.dynamicTypeSize, type)
            .defaultAppStorage(defaults)
            .modelContainer(container)
            .frame(width: width, height: height, alignment: .topLeading)
            .coordinateSpace(.named(DesignMeasure.space))
            .onPreferenceChange(DesignMeasureKey.self) { sink.frames = $0 }
            .ignoresSafeArea()
        let (host, window) = try present(root, size: CGSize(width: width, height: height))
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        // Erstes Bild: Die Ansicht lädt noch (Ladezustand), bevor die erste Antwort da ist.
        let first = sink.frames

        var stable = 0
        var previous: [String: CGRect] = [:]
        for step in 0..<200 {
            try? await Task.sleep(for: .milliseconds(40))
            host.view.layoutIfNeeded()
            let frames = sink.frames
            // Leerzustand: keine Zeile als Marke; er gilt erst nach einer Wartezeit als geladen (Zahl der Läufe).
            let loaded = channelCount == 0 || layout == .grid
                ? frames[LeinwandPageTitle.measureID] != nil && step >= 30
                : frames[ChannelRowLogoMetrics.logoMeasureID] != nil
            stable = (loaded && frames == previous) ? stable + 1 : 0
            previous = frames
            if stable >= 5 { break }
        }
        return Reading(frames: sink.frames, firstFrames: first)
    }

    @Test(arguments: [393.0, 626.0, 820.0, 1_180.0] as [CGFloat])
    func theNameIsTheFirstRowOnTheMarginAndTheLogoFieldFollowsTheWidth(width: CGFloat) async throws {
        let reading = try await render(width: width, channelCount: 12)
        let metrics = PageTitleMetrics(windowWidth: width, kind: .pushed)
        let title = try #require(reading.frames[LeinwandPageTitle.measureID], "Titel nicht gemessen bei \(width)")
        let logo = try #require(reading.frames[ChannelRowLogoMetrics.logoMeasureID], "Logofeld nicht gemessen")
        #expect(abs(title.minX - metrics.horizontalMargin) <= 0.5, "Titel bei \(title.minX), Soll \(metrics.horizontalMargin)")
        #expect(abs(logo.minX - metrics.horizontalMargin) <= 0.5, "Logofeld bei \(logo.minX), Soll \(metrics.horizontalMargin)")
        #expect(title.maxY <= logo.minY, "Titel steht nicht über der ersten Zeile")
        let expected = LogoFieldMetrics.field(role: .row, class: LogoFieldClass(windowWidth: width))
        #expect(logo.width == expected.width && logo.height == expected.height, "Logofeld \(logo.size) bei \(width) pt")
    }

    /// Lade- und Leerzustand: derselbe Titel an derselben Stelle wie in der gefüllten Liste (`CategoryTitledState`).
    @Test(arguments: [393.0, 820.0] as [CGFloat])
    func loadingAndEmptyStatesKeepTheTitleWhereTheListHasIt(width: CGFloat) async throws {
        let list = try await render(width: width, channelCount: 12)
        let empty = try await render(width: width, channelCount: 0)
        let listTitle = try #require(list.frames[LeinwandPageTitle.measureID], "Titel der Liste fehlt")
        let emptyTitle = try #require(empty.frames[LeinwandPageTitle.measureID], "Titel im Leerzustand fehlt")
        #expect(abs(listTitle.minX - emptyTitle.minX) <= 0.5 && abs(listTitle.minY - emptyTitle.minY) <= 0.5,
                "Leerzustand: \(emptyTitle), Liste: \(listTitle)")
        let loading = try #require(
            empty.firstFrames[LeinwandPageTitle.measureID] ?? list.firstFrames[LeinwandPageTitle.measureID],
            "Ladezustand: Titel im ersten Bild nicht gemessen"
        )
        #expect(abs(loading.minX - listTitle.minX) <= 0.5 && abs(loading.minY - listTitle.minY) <= 0.5,
                "Ladezustand: \(loading), Liste: \(listTitle)")
    }

    /// A8: Film- und Seriengruppen der Quellenverwaltung (`ChannelGroupScreen` mit Art Film) bekommen denselben Titel
    /// als erste Zeile, ohne Umschalter.
    @Test(arguments: [393.0, 820.0] as [CGFloat])
    func aMovieGroupOfTheSourceListGetsTheSameTitleRow(width: CGFloat) async throws {
        let reading = try await render(width: width, channelCount: 12, screen: .sourceGroup)
        let title = try #require(reading.frames[LeinwandPageTitle.measureID], "Titel nicht gemessen bei \(width)")
        let logo = try #require(reading.frames[ChannelRowLogoMetrics.logoMeasureID], "erste Zeile nicht gemessen")
        // Die Kartenliste trägt ihren Rand selbst: Der Titel steht auf dem Systemrand (nicht doppelt eingerückt) und
        // links von der Zeile, deren Logo zusätzlich im Kartenrand sitzt.
        let margin = PageTitleMetrics(windowWidth: width, kind: .pushed).horizontalMargin
        #expect(title.minX > 0 && title.minX < margin, "Titel bei \(title.minX) (Randlinie \(margin) wäre doppelt eingerückt)")
        #expect(title.minX < logo.minX, "Titel steht nicht links der Zeile")
        #expect(title.maxY <= logo.minY, "Titel steht nicht über der ersten Zeile")
    }

    /// N6 (Plan 6.1): Titel **und Umschalter** stehen in Liste, „EPG aus“ und Raster an derselben Stelle — Abstand
    /// Titel → Umschalter und Lage des Titels sind gleich, bei Standardschrift und AX3.
    @Test(arguments: [DynamicTypeSize.large, .accessibility3])
    func titleAndSwitcherSitWhereverTheViewIs(type: DynamicTypeSize) async throws {
        struct Placed { let layout: LiveCategoryLayout; let title: CGRect; let picker: CGRect }
        var readings: [Placed] = []
        for layout in [LiveCategoryLayout.list, .plain, .grid] {
            let reading = try await render(width: 393, channelCount: 12, type: type, layout: layout)
            let title = try #require(reading.frames[LeinwandPageTitle.measureID], "Titel fehlt (\(layout))")
            let picker = try #require(reading.frames[LiveLayoutPickerRow.measureID], "Umschalter fehlt (\(layout))")
            readings.append(Placed(layout: layout, title: title, picker: picker))
        }
        let reference = try #require(readings.first)
        for placed in readings.dropFirst() {
            let (layout, title, picker) = (placed.layout, placed.title, placed.picker)
            #expect(abs(title.minY - reference.title.minY) <= 0.5, "Titel \(layout): \(title.minY), Liste: \(reference.title.minY)")
            #expect(
                abs(picker.minY - reference.picker.minY) <= 0.5,
                "Umschalter \(layout): \(picker.minY), Liste: \(reference.picker.minY) bei \(type)"
            )
            #expect(abs(picker.minX - reference.picker.minX) <= 0.5, "Umschalter-Rand \(layout) bei \(type)")
        }
    }
    /// R8b-2 (N4 = b): Hat die Quelle keine Programmdaten, entfällt der Umschalter samt Zeile; der Titel bleibt erste Zeile.
    @Test(arguments: [DynamicTypeSize.large, .accessibility3])
    func theSwitcherIsGoneWithoutProgrammeData(type: DynamicTypeSize) async throws {
        let reading = try await render(width: 393, channelCount: 12, type: type)
        #expect(reading.frames[LeinwandPageTitle.measureID] != nil, "Titel fehlt")
        #expect(reading.frames[LiveLayoutPickerRow.measureID] == nil, "Umschalter steht ohne Programmdaten")
    }
}

// Quellsignal-Wechsel am echten Bildschirm (R8b-2)

private typealias Harness = PosterGridMeasureHarness

/// Die Antwort der Quellabfrage, vom Test gesteuert: bis `set` hält sie die Abfrage zurück (Signal „unbekannt“), danach
/// liefert jede Abfrage den zuletzt gesetzten Wert.
private actor SignalSource {
    var current: Result<Bool, any Error>?
    var waiters: [CheckedContinuation<Void, Never>] = []

    func set(_ result: Result<Bool, any Error>) {
        current = result
        waiters.forEach { $0.resume() }
        waiters = []
    }

    func read() async throws -> Bool {
        if current == nil { await withCheckedContinuation { waiters.append($0) } }
        return try (current ?? .success(false)).get()
    }
}

private struct ReadFailed: Error {}

enum Signal: String, CaseIterable, Sendable {
    case available, absent, unreadable

    var result: Result<Bool, any Error> {
        switch self {
        case .available: .success(true)
        case .absent: .success(false)
        case .unreadable: .failure(ReadFailed())
        }
    }
}

private enum Variant: Equatable { case loading, block, compact, grid }

private struct Observed: Equatable {
    var variant: Variant
    var nowNextActive: Bool?
    var gridActive: Bool?
    var textHeight: CGFloat?
}

/// Die Referenzhöhen ändern sich im Lauf nicht: einmal messen, dann wiederverwenden.
@MainActor private enum HeightCache { static var value: (block: CGFloat, compact: CGFloat)? }

private final class Sink { var frames: [String: CGRect] = [:] }

/// Alles, was einen Aufbau übersteht (der „Neuaufbau“ nutzt dieselben Daten und denselben Speicher der Einstellungen).
private struct Fixture {
    let container: ModelContainer
    let sourceID: UUID
    let defaults: UserDefaults
    let suiteName: String
    let model: ParentalControlModel
}

@MainActor private func makeFixture(viewRaw: String?, programmeRaw: String?) async throws -> Fixture {
    let sourceID = UUID()
    let container = try ModelContainerFactory.makeInMemoryContainer()
    let context = container.mainContext
    let source = Source(kind: .xtream, displayName: "Probe")
    source.id = sourceID
    context.insert(source)
    // Zwölf Sender genügen (gemessen wird die Zeilenart, nicht die Menge) und halten den Aufbau kurz.
    for index in 0..<12 {
        context.insert(CachedChannel(
            streamID: "\(index)", name: "Sender \(index)", groupTitle: Harness.groupTitle, kind: .live, sourceID: sourceID
        ))
    }
    try context.save()
    let model = try await Harness.makeModel(.none, sourceID: sourceID, screen: .live)
    let (defaults, suiteName) = try Harness.isolatedDefaults()
    if let viewRaw { defaults.set(viewRaw, forKey: LiveCategoryLayout.storageKey) }
    if let programmeRaw { defaults.set(programmeRaw, forKey: LiveCategoryChoice.programmeStorageKey) }
    return Fixture(container: container, sourceID: sourceID, defaults: defaults, suiteName: suiteName, model: model)
}

@MainActor private final class Rig {
    let source = SignalSource()
    let importFlow = ImportFlowController()
    let probe = ChannelGroupStoreProbe()
    let sink = Sink()
    let host: UIHostingController<AnyView>
    let window: UIWindow

    init(_ fixture: Fixture) throws {
        let source = self.source
        let sink = self.sink
        let root = AnyView(
            ChannelGroupScreen(sourceID: fixture.sourceID, groupTitle: Harness.groupTitle, kind: .live)
                .environment(fixture.model)
                .environment(importFlow)
                .environment(ArtworkLoaderProvider(container: fixture.container))
                .environment(\.horizontalSizeClass, .compact)
                .environment(\.dynamicTypeSize, .large)
                .environment(\.sourceSignalReadOverride, SourceSignalReadOverride { try await source.read() })
                .environment(\.channelGroupStoreProbe, probe)
                .defaultAppStorage(fixture.defaults)
                .modelContainer(fixture.container)
                .frame(width: 393, height: 1_200, alignment: .topLeading)
                .coordinateSpace(.named(DesignMeasure.space))
                .onPreferenceChange(DesignMeasureKey.self) { sink.frames = $0 }
                .ignoresSafeArea()
        )
        host = UIHostingController(rootView: root)
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "keine Fenster-Szene im Test-Host"
        )
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 1_200)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
    }

    deinit { MainActor.assumeIsolated { window.isHidden = true } }

    func close() { window.isHidden = true }

    /// Zustand eines Speichers per Spiegelung (das Feld ist `private`; die Speicher bleiben unberührt).
    private func isActive(_ store: AnyObject?) -> Bool? {
        guard let store else { return nil }
        return Mirror(reflecting: store).children.first { $0.label == "isActive" }?.value as? Bool
    }

    func observe() -> Observed {
        let frames = sink.frames
        let text = frames[ChannelRowLogoMetrics.textMeasureID]?.height
        let isGrid = frames.keys.contains { $0.hasPrefix("epg-") }
        let variant: Variant = isGrid ? .grid : (text == nil ? .loading : .block)
        return Observed(
            variant: variant, nowNextActive: isActive(probe.nowNext), gridActive: isActive(probe.grid),
            textHeight: isGrid ? nil : text
        )
    }

    /// Wartet auf den Zustand, nicht auf Zeit: bis die Beobachtung vier Takte (je 10 ms) unverändert bleibt.
    func settle() async {
        var last = observe()
        var stable = 0
        for _ in 0..<300 {
            try? await Task.sleep(for: .milliseconds(10))
            host.view.layoutIfNeeded()
            let now = observe()
            stable = now == last ? stable + 1 : 0
            last = now
            if stable >= 4 { return }
        }
    }

    /// Pollt die Bedingung im 10-ms-Takt (Sicherheitsgrenze zehn Sekunden).
    func waitUntil(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<1_000 {
            host.view.layoutIfNeeded()
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    /// Ein neuer Lauf des Lebenszyklusauftrags (Import-Ende): liest das Quellsignal neu — der produktive Weg.
    func rereadSource() async {
        importFlow.isPresented = true
        try? await Task.sleep(for: .milliseconds(30))
        importFlow.isPresented = false
    }

    /// Der Umschalter „Liste · Raster“ (`UISegmentedControl` des Pickers) — der produktive Setter.
    func selectSegment(_ index: Int) -> Bool {
        func find(in view: UIView) -> UISegmentedControl? {
            if let control = view as? UISegmentedControl { return control }
            for sub in view.subviews { if let found = find(in: sub) { return found } }
            return nil
        }
        guard let control = find(in: host.view), index < control.numberOfSegments else { return false }
        control.selectedSegmentIndex = index
        control.sendActions(for: .valueChanged)
        return true
    }
}

/// B-898 R8b-2 (Hosted, Fassung 2 F3): Der **tatsächliche Bildschirm** (`ChannelGroupScreen`, produktive
/// Verdrahtung samt Lebenszyklusauftrag, `applyProgrammeLoading` und Umschalter) bei jedem Quellsignal-Wechsel — je Schritt die
@Suite @MainActor struct ChannelGroupSourceSignalHostedTests {

    private struct Heights { let block: CGFloat; let compact: CGFloat }

    /// Textblock-Höhe der Senderzeile mit Programmblock (Liste, Programm an, Quelle mit Programm) und kompakt (Programm aus).
    private func referenceHeights() async throws -> Heights {
        if let cached = HeightCache.value { return Heights(block: cached.block, compact: cached.compact) }
        var found: [String: CGFloat] = [:]
        for (name, programme) in [("block", "on"), ("compact", "off")] {
            let fixture = try await makeFixture(viewRaw: "list", programmeRaw: programme)
            defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
            let rig = try Rig(fixture)
            await rig.source.set(.success(true))
            #expect(await rig.waitUntil { rig.observe().variant != .loading }, "Referenz \(name): Liste steht nicht")
            await rig.settle()
            found[name] = rig.observe().textHeight
            rig.close()
        }
        let block = try #require(found["block"], "Referenz Programmblock fehlt")
        let compact = try #require(found["compact"], "Referenz kompakt fehlt")
        #expect(block > compact + 0.5, "Programmblock \(block) ist nicht höher als kompakt \(compact)")
        HeightCache.value = (block, compact)
        return Heights(block: block, compact: compact)
    }

    /// Die Erwartung eines Schritts: sichtbare Variante, Zustand beider Speicher.
    private struct Expected {
        let variant: Variant
        let nowNext: Bool
        let grid: Bool
    }

    private func expectObserved(_ seen: Observed, _ want: Expected, heights: Heights, _ context: String) {
        #expect(seen.variant == want.variant, "\(context): sichtbar \(seen.variant), erwartet \(want.variant)")
        #expect(
            seen.nowNextActive == want.nowNext,
            "\(context): Jetzt/Gleich aktiv \(String(describing: seen.nowNextActive)), erwartet \(want.nowNext)"
        )
        #expect(
            (seen.gridActive ?? false) == want.grid,
            "\(context): Raster-Speicher aktiv \(String(describing: seen.gridActive)), erwartet \(want.grid)"
        )
        let height = seen.textHeight ?? -1
        switch want.variant {
        case .block: #expect(abs(height - heights.block) < 0.5, "\(context): Höhe \(height), erwartet \(heights.block)")
        case .compact: #expect(abs(height - heights.compact) < 0.5, "\(context): Höhe \(height), erwartet \(heights.compact)")
        case .grid, .loading: break
        }
    }

    /// Die Liste meldet ihre Höhe als Zahl; „kompakt“ und „Block“ unterscheiden die gemessenen Referenzen.
    private func classified(_ seen: Observed, _ heights: Heights) -> Observed {
        var result = seen
        if seen.variant == .block, let height = seen.textHeight, abs(height - heights.compact) < 0.5 { result.variant = .compact }
        return result
    }

    /// Wartet auf die ERWARTETE Variante statt auf „nicht Laden“ (sofort wahr beim alten Stand; B-945), dann ruhen lassen.
    private func waitForVariant(_ rig: Rig, _ variant: Variant, heights: Heights, _ message: String) async {
        #expect(await rig.waitUntil { classified(rig.observe(), heights).variant == variant }, "\(message)")
        await rig.settle()
    }
    // MARK: Tabelle: unbekannt → X, je Wahl

    struct Case: Sendable, CustomTestStringConvertible {
        let view: String
        let programme: String
        let signal: Signal
        let isGrid: Bool
        let compact: Bool
        let nowNext: Bool
        var testDescription: String { "\(view)/\(programme) → \(signal.rawValue)" }
    }

    /// Ausdrückliche Erwartungen. `compact` gilt für die Liste (Textblock kompakt, sonst Programmblock).
    private nonisolated static let cases: [Case] = [
        // Quelle mit Programm: Raster nur bei Rasterwahl; sonst Liste, Programm an/aus.
        Case(view: "list", programme: "on", signal: .available, isGrid: false, compact: false, nowNext: true),
        Case(view: "list", programme: "off", signal: .available, isGrid: false, compact: true, nowNext: false),
        Case(view: "grid", programme: "on", signal: .available, isGrid: true, compact: false, nowNext: false),
        Case(view: "grid", programme: "off", signal: .available, isGrid: true, compact: false, nowNext: false),
        // Nachweislich kein Programm: nie Raster; Speicher läuft bei „an“, die Zeile bleibt kompakt.
        Case(view: "list", programme: "on", signal: .absent, isGrid: false, compact: true, nowNext: true),
        Case(view: "list", programme: "off", signal: .absent, isGrid: false, compact: true, nowNext: false),
        Case(view: "grid", programme: "on", signal: .absent, isGrid: false, compact: true, nowNext: true),
        Case(view: "grid", programme: "off", signal: .absent, isGrid: false, compact: true, nowNext: false),
        // Abfrage fehlgeschlagen: nie Raster; Speicher läuft bei „an“, die Zeile reserviert den Programmblock.
        Case(view: "list", programme: "on", signal: .unreadable, isGrid: false, compact: false, nowNext: true),
        Case(view: "list", programme: "off", signal: .unreadable, isGrid: false, compact: true, nowNext: false),
        Case(view: "grid", programme: "on", signal: .unreadable, isGrid: false, compact: false, nowNext: true),
        Case(view: "grid", programme: "off", signal: .unreadable, isGrid: false, compact: true, nowNext: false)
    ]

    @Test(arguments: cases)
    func unknownBecomesTheSignal(_ item: Case) async throws {
        let heights = try await referenceHeights()
        let fixture = try await makeFixture(viewRaw: item.view, programmeRaw: item.programme)
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let rig = try Rig(fixture)
        defer { rig.close() }
        // Signal unbekannt: Die Abfrage ist zurückgehalten; sichtbar steht der Ladezustand, Jetzt/Gleich ist bei „an“ aktiv.
        #expect(await rig.waitUntil { rig.probe.nowNext != nil }, "Jetzt/Gleich-Speicher entsteht nicht")
        await rig.settle()
        let loading = Expected(variant: .loading, nowNext: item.programme == "on", grid: false)
        expectObserved(rig.observe(), loading, heights: heights, "unbekannt")
        // … und die Antwort trifft ein.
        await rig.source.set(item.signal.result)
        let variant: Variant = item.isGrid ? .grid : (item.compact ? .compact : .block)
        await waitForVariant(rig, variant, heights: heights, "\(item.testDescription): Inhalt steht nicht (erwartet \(variant))")
        let want = Expected(variant: variant, nowNext: item.nowNext, grid: item.isGrid)
        expectObserved(classified(rig.observe(), heights), want, heights: heights, item.testDescription)
        // Die gespeicherte Wahl bleibt unberührt (Lesen des Signals schreibt nie in die Einstellungen).
        #expect(fixture.defaults.string(forKey: LiveCategoryLayout.storageKey) == item.view)
        #expect(fixture.defaults.string(forKey: LiveCategoryChoice.programmeStorageKey) == item.programme)
    }

    private nonisolated static let gridOnly = Expected(variant: .grid, nowNext: false, grid: true)

    /// Vorhanden → unbekannt (Neuaufbau): Ein neuer Bildschirm mit derselben gespeicherten Wahl zeigt bis zur Antwort den
    /// Ladezustand und danach wieder das Raster; die Wahl überlebt.
    @Test func availableThenRebuildKeepsTheChoiceAndComesBackAsGrid() async throws {
        let heights = try await referenceHeights()
        let fixture = try await makeFixture(viewRaw: "grid", programmeRaw: "off")
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let first = try Rig(fixture)
        await first.source.set(.success(true))
        #expect(await first.waitUntil { first.observe().variant == .grid }, "erster Aufbau: Raster steht nicht")
        await first.settle()
        expectObserved(first.observe(), Self.gridOnly, heights: heights, "vorhanden")
        first.close()
        let second = try Rig(fixture)
        defer { second.close() }
        #expect(await second.waitUntil { second.probe.nowNext != nil })
        await second.settle()
        let loading = Expected(variant: .loading, nowNext: false, grid: false)
        expectObserved(second.observe(), loading, heights: heights, "Neuaufbau, unbekannt")
        #expect(fixture.defaults.string(forKey: LiveCategoryLayout.storageKey) == "grid")
        #expect(fixture.defaults.string(forKey: LiveCategoryChoice.programmeStorageKey) == "off")
        await second.source.set(.success(true))
        #expect(await second.waitUntil { second.observe().variant == .grid }, "Neuaufbau: Raster kehrt nicht zurück")
        await second.settle()
        expectObserved(second.observe(), Self.gridOnly, heights: heights, "Neuaufbau, vorhanden")
    }

    /// Das Signal wechselt am **offenen** Bildschirm (Import-Ende liest neu): Raster → Liste kompakt → Liste mit Block →
    /// Raster, mit „Programm an“. Je Schritt beide Speicher.
    @Test func theSignalChangesOnTheOpenScreen() async throws {
        let heights = try await referenceHeights()
        let fixture = try await makeFixture(viewRaw: "grid", programmeRaw: "on")
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let rig = try Rig(fixture)
        defer { rig.close() }
        await rig.source.set(.success(true))
        #expect(await rig.waitUntil { rig.observe().variant == .grid }, "Raster steht nicht")
        await rig.settle()
        expectObserved(rig.observe(), Self.gridOnly, heights: heights, "vorhanden")
        let steps: [(Signal, Expected)] = [
            (.absent, Expected(variant: .compact, nowNext: true, grid: false)),
            (.unreadable, Expected(variant: .block, nowNext: true, grid: false)),
            (.available, Self.gridOnly)
        ]
        for (signal, want) in steps {
            await rig.source.set(signal.result)
            await rig.rereadSource()
            await waitForVariant(rig, want.variant, heights: heights, "\(signal): erwartete Variante \(want.variant) steht nicht")
            expectObserved(classified(rig.observe(), heights), want, heights: heights, "offen → \(signal.rawValue)")
        }
    }

    /// „Raster mit Programm aus → kompakte Liste → Raster“ über den echten Umschalter (der produktive Setter): Jetzt/Gleich
    /// bleibt durchgehend pausiert, nur der Raster-Speicher wechselt; die Einstellungen halten beide Werte.
    @Test func gridWithProgrammeOffToCompactListAndBack() async throws {
        let heights = try await referenceHeights()
        let fixture = try await makeFixture(viewRaw: "grid", programmeRaw: "off")
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let rig = try Rig(fixture)
        defer { rig.close() }
        await rig.source.set(.success(true))
        #expect(await rig.waitUntil { rig.observe().variant == .grid }, "Raster steht nicht")
        await rig.settle()
        expectObserved(rig.observe(), Self.gridOnly, heights: heights, "Raster, Programm aus")
        #expect(rig.selectSegment(0), "Umschalter nicht gefunden")
        await waitForVariant(rig, .compact, heights: heights, "Liste steht nicht (erwartet kompakt)")
        let compact = Expected(variant: .compact, nowNext: false, grid: false)
        expectObserved(classified(rig.observe(), heights), compact, heights: heights, "kompakte Liste")
        #expect(fixture.defaults.string(forKey: LiveCategoryLayout.storageKey) == "list")
        #expect(fixture.defaults.string(forKey: LiveCategoryChoice.programmeStorageKey) == "off")
        #expect(rig.selectSegment(1), "Umschalter nicht gefunden")
        #expect(await rig.waitUntil { rig.observe().variant == .grid }, "Raster kehrt nicht zurück")
        await rig.settle()
        expectObserved(rig.observe(), Self.gridOnly, heights: heights, "Raster zurück")
        #expect(fixture.defaults.string(forKey: LiveCategoryChoice.programmeStorageKey) == "off")
    }

    /// Altwert „EPG aus“ (`plain`, zweiter Schlüssel fehlt) über den produktiven Setter: Start kompakt, ins Raster und zurück —
    /// die Programmeinstellung bleibt „aus“, beide Schlüssel stehen danach in den Einstellungen.
    @Test func legacyPlainSurvivesTheSetterAndStaysCompact() async throws {
        let heights = try await referenceHeights()
        let fixture = try await makeFixture(viewRaw: "plain", programmeRaw: nil)
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let rig = try Rig(fixture)
        defer { rig.close() }
        let compact = Expected(variant: .compact, nowNext: false, grid: false)
        await rig.source.set(.success(true))
        await waitForVariant(rig, .compact, heights: heights, "Liste steht nicht (erwartet kompakt)")
        expectObserved(classified(rig.observe(), heights), compact, heights: heights, "Altwert plain")
        #expect(rig.selectSegment(1))
        #expect(await rig.waitUntil { rig.observe().variant == .grid }, "Raster steht nicht")
        await rig.settle()
        expectObserved(rig.observe(), Self.gridOnly, heights: heights, "Altwert → Raster")
        #expect(fixture.defaults.string(forKey: LiveCategoryLayout.storageKey) == "grid")
        #expect(fixture.defaults.string(forKey: LiveCategoryChoice.programmeStorageKey) == "off")
        #expect(rig.selectSegment(0))
        await waitForVariant(rig, .compact, heights: heights, "Liste steht nicht (erwartet kompakt)")
        expectObserved(classified(rig.observe(), heights), compact, heights: heights, "Altwert → Raster → Liste")
    }
}
#endif

import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVMetadata
@testable import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// Der gehostete Favoriten-Tab (`FavoritesContent`) mit der Umgebung der App, einem kleinen Katalog und Favoriten (erfundene
/// Titel) und der Prüfnaht `FavoritesProbe` — gemeinsame Bühne der Tests des Tabs (B-908 P6-3b). Je Bühne eine eigene Quelle
/// und eine **gesteuerte** Tick-Quelle: Kein fremdes Speichern im Prozess startet einen Lauf. Jede Aussage hängt an
/// Quittungen, Haltern und Zählern, nie an Fristen.
@MainActor
final class FavoritesBed {
    let sourceID = UUID()
    /// Der Importzustand der Umgebung des Tabs (die Tests schalten ihn).
    let importController = ImportFlowController()
    let container: ModelContainer
    let parental: ParentalControlModel
    private var window: UIWindow!
    private var host: UIHostingController<AnyView>!
    private var gateBefore: Bool?
    private var switchBefore: Bool?
    private let tickContinuation: AsyncStream<Void>.Continuation

    private(set) var loaded: [FavoritesProbe.Loaded] = []
    private(set) var loadStarts = 0
    private(set) var listenings = 0
    private(set) var baseReads = 0
    private(set) var readerCalls: [GroupedEntryCandidates] = []
    private(set) var tapsEnded = 0
    /// Wie oft der Ladeschlüssel im `body` ausgewertet wurde, und der Stand dieses Zählers bei jeder Quittung eines Laufs.
    private(set) var keyEvaluations = 0
    private var keyEvaluationsAtLoad: [Int] = []
    private(set) var removed: [FavoritesRemoveResult] = []
    /// B-908 P6-7c-1b: Der Stand des Schreib-Tors, den der Tab über die Prüfnaht liest (ab Werk zu, wie der Build).
    var writeGate = TitleGroupingReleaseGate.Snapshot(isOpen: false, generation: 0)
    let kind: ChannelKind
    private var readerResult: GroupedEntryResult?
    private var holdRead: Int?
    private var holdFallback = false
    /// Läuft **synchron** in der Prüfnaht nach der Lesung (vor jeder Prüfung der Übernahme, ohne Suspendierung): Ein Test ändert dort etwas,
    /// das SwiftUI nicht mehr abbrechen kann, bevor die Übernahme prüft. Läuft bei jedem Lauf; der Test setzt es selbst zurück.
    var duringRead: (() -> Void)?
    private var reads = 0
    let events: AsyncStream<Void>
    private let eventContinuation: AsyncStream<Void>.Continuation
    private let held: AsyncStream<Void>
    private let heldContinuation: AsyncStream<Void>.Continuation
    private let release: AsyncStream<Void>
    private let releaseContinuation: AsyncStream<Void>.Continuation
    private let readerEvents: AsyncStream<Void>
    private let readerContinuation: AsyncStream<Void>.Continuation
    private let readerGo: AsyncStream<Void>
    private let readerGoContinuation: AsyncStream<Void>.Continuation
    /// Notbremse: Nach 20 s wacht jedes Warten auf, und der Test scheitert, statt den Lauf am Wächter zu verlieren.
    var expired = false
    private var brake: Task<Void, Never>?

    /// Katalog: „Moonlit Platform“ in zwei Fassungen (a Frei, b Movies EN; gleiche Kennung `t:1`), dazu „Quiet Orbit“ (c).
    /// Favoriten: c (300), a (200), b (100) — b ist der früheste Stern des Titels.
    ///
    /// Mit `series` steht statt der Filme ein Titel „Testserie“ in **beiden** Formen: die Xtream-Serie `x` (Stern 100) und die
    /// M3U-Serie `m` der Gruppe „G“ (Stern 200), gleiche Kennung `t:7`. `hidden` blendet Kategorien vor dem ersten Laden aus.
    init(
        gateOpen: Bool, pin: Bool = false, series: Bool = false, hidden: [String] = [],
        size: CGSize = CGSize(width: 393, height: 852), gone: Bool = false, writeGateOpen: Bool = false
    ) async throws {
        kind = series ? .series : .vod
        container = try ModelContainerFactory.makeInMemoryContainer()
        if series { try Self.seedSeries(container, sourceID: sourceID) } else { try Self.seed(container, sourceID: sourceID) }
        if gone { try Self.seedGone(container, sourceID: sourceID, series: series) }
        writeGate = TitleGroupingReleaseGate.Snapshot(isOpen: writeGateOpen, generation: 0)
        for group in hidden { container.mainContext.insert(HiddenGroup(sourceID: sourceID, kind: .vod, groupTitle: group)) }
        try container.mainContext.save()
        parental = ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: pin)
        await parental.load()
        if pin { _ = await parental.setUpPINForVersionTests("1234") }
        gateBefore = UserDefaults.standard.object(forKey: TitleGroupingReadGate.debugKey) as? Bool
        switchBefore = UserDefaults.standard.object(forKey: TitleGroupingUserSetting.key) as? Bool
        TitleGroupingReadGate.setDebugOverride(gateOpen)
        TitleGroupingUserSetting.reset()
        (events, eventContinuation) = AsyncStream.makeStream(of: Void.self)
        (held, heldContinuation) = AsyncStream.makeStream(of: Void.self)
        (release, releaseContinuation) = AsyncStream.makeStream(of: Void.self)
        (readerEvents, readerContinuation) = AsyncStream.makeStream(of: Void.self)
        (readerGo, readerGoContinuation) = AsyncStream.makeStream(of: Void.self)
        let (ticks, tickContinuation) = AsyncStream.makeStream(of: Void.self)
        self.tickContinuation = tickContinuation
        installHooks() // vor dem Aufbau des Tabs: Seine erste Aufgabe fragt die Prüfnaht schon
        let root = NavigationStack { FavoritesContent(kind: series ? .series : .vod, activeSourceID: sourceID) }
            .environment(parental)
            .environment(importController)
            .environment(AppRouter())
            .environment(SourceSwitchCoordinator.shared)
            .environment(ArtworkLoaderProvider(container: container))
            .environment(\.modelSaveTicks, ModelSaveTickSource { _ in ticks })
            .modelContainer(container)
        host = UIHostingController(rootView: AnyView(root))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        brake = Task { [self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            expired = true
            Issue.record("Notbremse: ein Warten des Tests wurde nie bedient")
            for continuation in [eventContinuation, heldContinuation, readerContinuation] { continuation.yield() }
            readerGoContinuation.yield()
        }
    }

    private static func seed(_ container: ModelContainer, sourceID: UUID) throws {
        let generation = UUID()
        let source = Source(kind: .xtream, displayName: "Test", credentialRef: UUID())
        source.id = sourceID
        container.mainContext.insert(source)
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .vod)
        container.mainContext.insert(meta)
        for (group, count) in [("Frei", 2), ("Movies EN", 1)] {
            container.mainContext.insert(CachedChannelGroup(
                sourceID: sourceID, kind: .vod, groupTitle: group, channelCount: count, generation: generation
            ))
        }
        for (id, name, group, key, order) in [("a", "Moonlit Platform", "Frei", "t:1", 0), ("b", "Moonlit Platform", "Movies EN", "t:1", 1),
                                              ("c", "Quiet Orbit", "Frei", "t:2", 2)] {
            container.mainContext.insert(CachedChannel(
                streamID: id, name: name, groupTitle: group, kind: .vod, sourceID: sourceID,
                importOrder: order, generation: generation, titleKey: key
            ))
        }
        for (id, seconds) in [("c", 300.0), ("a", 200.0), ("b", 100.0)] {
            let favorite = FavoriteChannel(channelStreamID: id, sourceID: sourceID, kind: .vod)
            favorite.addedAt = Date(timeIntervalSince1970: seconds)
            container.mainContext.insert(favorite)
        }
        try container.mainContext.save()
    }

    private static func seedSeries(_ container: ModelContainer, sourceID: UUID) throws {
        let generation = UUID()
        let source = Source(kind: .xtream, displayName: "Test", credentialRef: UUID())
        source.id = sourceID
        container.mainContext.insert(source)
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .vod)
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .series)
        meta.seriesDirectoryTitleKeyVersion = TitleIdentity.ruleVersion
        container.mainContext.insert(meta)
        // Ohne Ableitungsstempel hält der Katalog das Verzeichnis für heilungsbedürftig und baut es beim Laden neu.
        container.mainContext.insert(CachedSeriesDerivation(sourceID: sourceID, version: SeriesGrouping.derivationVersion))
        container.mainContext.insert(CachedChannelGroup(
            sourceID: sourceID, kind: .series, groupTitle: "Serien", channelCount: 1, generation: generation
        ))
        container.mainContext.insert(CachedChannel(
            streamID: "x", name: "Testserie", groupTitle: "Serien", kind: .series, sourceID: sourceID,
            importOrder: 0, generation: generation, titleKey: "t:7"
        ))
        container.mainContext.insert(CachedSeries(
            sourceID: sourceID, groupTitle: "G", seriesKey: "m", displayTitle: "Testserie",
            importOrder: 0, generation: generation, titleKey: "t:7"
        ))
        let stream = FavoriteChannel(channelStreamID: "x", sourceID: sourceID, kind: .series)
        // Die Xtream-Quelle kann nur den Stream nachstempeln. Seine Kennung steht schon fest,
        // damit kein paralleles Speichern die erste Lesung der gemeinsamen Karte verwirft.
        stream.titleKey = "t:7"
        stream.addedAt = Date(timeIntervalSince1970: 100)
        let directory = FavoriteChannel(channelStreamID: "", sourceID: sourceID, kind: .series, seriesKey: "m", seriesGroupTitle: "G")
        directory.addedAt = Date(timeIntervalSince1970: 200)
        container.mainContext.insert(stream)
        container.mainContext.insert(directory)
        try container.mainContext.save()
    }

    /// Entfernte Fassungen (B-908 P6-7c-1b): Favoritenzeilen mit gesetzter Titelkennung, deren Anker keine Katalogzeile führt.
    /// Film: `z` (Kennung `t:3`, Stern 400) gehört zum Titel „Orbit Gate“, dessen einzige vorhandene Fassung `y` nicht favorisiert
    /// ist (die Karte „nur entfernt“); `zc` (Kennung `t:2`, Stern 50) hängt an „Quiet Orbit“ (`c` hat eine eigene Zeile).
    /// Serie: `xg` (Kennung `t:7`, Stern 50) ist eine entfernte Stream-Fassung des Titels „Testserie“.
    private static func seedGone(_ container: ModelContainer, sourceID: UUID, series: Bool) throws {
        func gone(_ id: String, _ key: String, _ seconds: Double, kind: ChannelKind) {
            let row = FavoriteChannel(channelStreamID: id, sourceID: sourceID, kind: kind)
            row.addedAt = Date(timeIntervalSince1970: seconds)
            row.titleKey = key
            container.mainContext.insert(row)
        }
        if series {
            gone("xg", "t:7", 50, kind: .series)
        } else {
            let meta = try #require(try container.mainContext.fetch(FetchDescriptor<CachedSourceMeta>()).first)
            let generation = try #require(meta.activeChannelGeneration(for: .vod))
            container.mainContext.insert(CachedChannel(
                streamID: "y", name: "Orbit Gate", groupTitle: "Frei", kind: .vod, sourceID: sourceID,
                importOrder: 3, generation: generation, titleKey: "t:3"
            ))
            gone("z", "t:3", 400, kind: .vod)
            gone("zc", "t:2", 50, kind: .vod)
        }
        try container.mainContext.save()
    }

    private func installHooks() {
        var hooks = FavoritesProbe.Hooks()
        hooks.writeGate = { [self] in writeGate }
        hooks.loaded = { [self] in
            loaded.append($0)
            keyEvaluationsAtLoad.append(keyEvaluations)
            eventContinuation.yield()
        }
        hooks.keyEvaluated = { [self] in keyEvaluations += 1; eventContinuation.yield() }
        hooks.loadStarted = { [self] in loadStarts += 1; eventContinuation.yield() }
        hooks.listening = { [self] in listenings += 1; eventContinuation.yield() }
        hooks.baseRead = { [self] in baseReads += 1 }
        hooks.tapEnded = { [self] in tapsEnded += 1; eventContinuation.yield() }
        hooks.suppressDestinations = true
        hooks.removeEnded = { [self] in removed.append($0); eventContinuation.yield() }
        hooks.afterRead = { [self] in
            reads += 1
            duringRead?()
            guard reads == holdRead else { return }
            holdRead = nil
            await hold()
        }
        hooks.afterFallback = { [self] in
            guard holdFallback else { return }
            holdFallback = false
            await hold()
        }
        FavoritesProbe.hooks[sourceID] = hooks
    }

    private func hold() async {
        heldContinuation.yield()
        for await _ in release { break }
    }

    func tearDown() {
        brake?.cancel()
        // Die Prüfnaht bleibt als leerer Eintrag mit `suppressDestinations` stehen: Zeichnet sich der Tab beim Abbau noch
        // einmal, würde er sonst das gesetzte Ziel als Detailseite pushen (die Umgebung der App fehlt im Test).
        var inert = FavoritesProbe.Hooks()
        inert.suppressDestinations = true
        FavoritesProbe.hooks[sourceID] = inert
        window.isHidden = true
        window.rootViewController = nil
        host = nil
        TitleGroupingReadGate.setDebugOverride(gateBefore)
        if let switchBefore { TitleGroupingUserSetting.setEnabled(switchBefore) } else {
            TitleGroupingUserSetting.reset()
        }
    }

    // MARK: Warten auf Quittungen

    func waitLoaded(_ count: Int) async {
        while loaded.count < count, !expired { for await _ in events { break } }
    }

    /// Wartet, bis der Tab sich nach der Quittung Nummer `count` neu gezeichnet hat (der Ladeschlüssel wurde danach erneut
    /// ausgewertet). Eine Übernahme ändert Zustand, also folgt zwingend eine Auswertung; erst danach zählt ein Wecker allein.
    func waitRedraw(afterLoad count: Int) async {
        guard count >= 1, keyEvaluationsAtLoad.count >= count else { return }
        while keyEvaluations <= keyEvaluationsAtLoad[count - 1], !expired { for await _ in events { break } }
    }

    func waitTapsEnded(_ count: Int) async {
        while tapsEnded < count, !expired { for await _ in events { break } }
    }

    /// Die Lesung des `n`-ten Laufs ab jetzt wird nach ihrem Rücklauf angehalten, bis `releaseHeld()` kommt.
    func holdNextRead() { holdRead = reads + 1 }
    /// Der nächste zusätzliche Basislauf wird nach seinem Rücklauf angehalten.
    func holdNextFallback() { holdFallback = true }
    func waitUntilHeld() async { if !expired { for await _ in held { break } } }
    func releaseHeld() { releaseContinuation.yield() }

    /// Der Speicher-Tick des Nachlaufs auf Ausblendungen.
    func tick() { tickContinuation.yield() }

    /// Erzwingt ein Neuzeichnen und lässt die danach gestarteten Aufgaben anlaufen.
    func settle() async {
        for _ in 0..<10 {
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            await Task.yield()
        }
    }

    // MARK: Eingriffe

    // MARK: Leser des gruppierten Einstiegs

    func holdReader(result: GroupedEntryResult?) {
        readerResult = result
        FavoritesProbe.hooks[sourceID]?.reader = { [self] candidates in
            readerCalls.append(candidates)
            readerContinuation.yield()
            for await _ in readerGo { break }
            return readerResult
        }
    }

    func waitForReader() async {
        while readerCalls.isEmpty, !expired { for await _ in readerEvents { break } }
    }

    func releaseReader() { readerGoContinuation.yield() }
}

extension FavoritesBed {
    /// Wartet, bis der jüngste Lauf übernommen ist (die Notbremse beendet das Warten und macht den Test rot).
    func waitAdopted() async {
        while loaded.last?.outcome != .adopted, !expired { for await _ in events { break } }
    }

    /// Ändert die Fensterbreite: Der Tab zeichnet sich neu (gemessene Breite), **ohne** dass sich ein Teil des Ladeschlüssels
    /// außer dem Gemessenen ändert. Wartet auf die erneute Auswertung des Schlüssels (Quittung, keine Frist).
    func redrawWithoutNewTrigger() async {
        let evaluations = keyEvaluations
        window.frame.size.width += 7
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        while keyEvaluations <= evaluations, !expired { for await _ in events { break } }
    }
}
#endif

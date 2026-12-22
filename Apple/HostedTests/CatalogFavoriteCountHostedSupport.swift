import SwiftData
import SwiftUI
import Testing
import UIKit
@testable import IPTVModels
import IPTVMetadata
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P6-7c-2a (Plan §30.r.5.1 „Zähler“, VZ1 bis VZ4, GZ1 bis GZ4): Die Zahl an der Zeile „Favoriten“ am echten Tab
/// (`CatalogGroupContent`) mit der Prüfnaht `CatalogCountProbe`. Katalog (erfunden): „Moonlit Platform“ in zwei Fassungen (a, b; Kennung
/// `t:1`), dazu die entfernten Favoriten `x` (`t:1`) und `y` (`t:2`, ohne freie Fassung). Jede Aussage hängt an Quittungen, nie an Fristen.
@MainActor func seedCountCatalog(
    container: ModelContainer, sourceID: UUID, stars: [String], staleStamp: Bool = false
) throws -> [UUID] {
    let generation = UUID()
    let context = container.mainContext
    let source = Source(kind: .xtream, displayName: "Test", credentialRef: UUID())
    source.id = sourceID
    context.insert(source)
    let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date())
    for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
    // Ein Bestand von vor B-908 (`staleStamp`): ohne gültigen Stempel liest die Gruppenlesung ungebündelt, bis die Reparatur ihn schreibt.
    if !staleStamp { meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .vod) }
    context.insert(meta)
    // Die Serien-Ableitung steht aktuell: Sonst hebt die Reparatur vorher die Serien-Revision (ein früherer, fremder Auslöser).
    if staleStamp { context.insert(CachedSeriesDerivation(sourceID: sourceID, version: SeriesGrouping.derivationVersion)) }
    context.insert(CachedChannelGroup(sourceID: sourceID, kind: .vod, groupTitle: "Frei", channelCount: 2, generation: generation))
    for (id, order) in [("a", 0), ("b", 1)] {
        context.insert(CachedChannel(
            streamID: id, name: staleStamp ? "Moonlit Platform (2020)" : "Moonlit Platform", groupTitle: "Frei", kind: .vod,
            sourceID: sourceID, importOrder: order, generation: generation, titleKey: staleStamp ? "" : "t:1"
        ))
    }
    var ids: [UUID] = []
    for (index, id) in stars.enumerated() {
        let row = FavoriteChannel(channelStreamID: id, sourceID: sourceID, kind: .vod)
        row.addedAt = Date(timeIntervalSince1970: Double(100 + index))
        if id == "x" { row.titleKey = "t:1" }
        if id == "y" { row.titleKey = "t:2" }
        context.insert(row)
        ids.append(row.id)
    }
    try context.save()
    return ids
}

struct CountFailure: Error {}

/// Eine vorbereitete Zahl (Quellwechsel), **echt** vom Vorbereiter gelesen: die Betriebsart, unter der sie entsteht, die Quelle (`other`: eine
/// fremde Quelle) und was zwischen Vorbereitung und Aufbau der Ansicht geschieht.
struct CountPrepared {
    let grouping: Bool
    let gateOpen: Bool
    var other = false
    /// Zwischen Vorbereitung und Aufbau der Ansicht schließt die Titelkennungs-Reparatur ab (die echte Kette des Betriebs).
    var healBetween = false
    var between: (@MainActor (ModelContainer, UUID) throws -> Void)?
    init(_ grouping: Bool, _ gateOpen: Bool) { (self.grouping, self.gateOpen) = (grouping, gateOpen) }
}

@MainActor final class CountBed {
    let sourceID = UUID()
    let container: ModelContainer
    let parental: ParentalControlModel
    var started = 0
    var kept = 0
    var outcomes: [CatalogCountOutcome] = []
    /// Was die Zeile als Zahl zeigte, in der Reihenfolge (`nil`: nichts gilt).
    var shown: [Int?] = []
    var writeGate: TitleGroupingReleaseGate.Snapshot
    private(set) var favoriteIDs: [UUID] = []
    /// Anhaltepunkte nach der Lesung bzw. dem Rückfall (einmalig).
    var afterRead: (() async -> Void)?
    var afterFallback: (() async -> Void)?
    var markRead: ((ModelContext, Set<UUID>) throws -> Set<HiddenGroupKey>)?
    /// Die nächsten `failures` Gruppenlesungen werfen (die Basislesung ist eine Lesung wie jede andere).
    var failures = 0
    private(set) var requests: [TitleFavoriteGroupRequest] = []
    let events: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation
    private var window: UIWindow!
    private var host: UIHostingController<AnyView>!
    private var readBefore: Bool?
    private var switchBefore: Bool?
    private var expired = false
    private var wide = false
    private var brake: Task<Void, Never>?

    init(
        writeGate open: Bool, stars: [String], pin: Bool = false, staleStamp: Bool = false, prepared: CountPrepared? = nil,
        markRead: ((ModelContext, Set<UUID>) throws -> Set<HiddenGroupKey>)? = nil
    ) async throws {
        self.markRead = markRead
        container = try ModelContainerFactory.makeInMemoryContainer()
        parental = ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: pin)
        await parental.load()
        if pin { _ = await parental.setUpPINForVersionTests("1234") }
        (events, continuation) = AsyncStream.makeStream(of: Void.self)
        favoriteIDs = try seedCountCatalog(container: container, sourceID: sourceID, stars: stars, staleStamp: staleStamp)
        readBefore = UserDefaults.standard.object(forKey: TitleGroupingReadGate.debugKey) as? Bool
        switchBefore = UserDefaults.standard.object(forKey: TitleGroupingUserSetting.key) as? Bool
        TitleGroupingReadGate.setDebugOverride(true)
        TitleGroupingUserSetting.reset()
        writeGate = TitleGroupingReleaseGate.Snapshot(isOpen: open, generation: 0)
        installHooks()
        var ready: PreparedCatalogCategory?
        if let prepared {
            let gate = TitleGroupingReleaseGate.Snapshot(isOpen: prepared.gateOpen, generation: 0)
            let star = prepared.grouping ? TitleStarMode(mode: TitleListMode.current, writeGate: gate) : .base(gate)
            let categories = try await SourceSwitchPreparation.categories(
                sourceID: prepared.other ? UUID() : sourceID, container: container, epoch: parental.lockEpoch, star: star
            )
            ready = categories.films
            try prepared.between?(container, sourceID)
            if prepared.healBetween { await TitleKeyRehealHosted.complete(container: container, sourceID: sourceID) }
        }
        let root = NavigationStack { CatalogGroupContent(kind: .vod, title: "Filme", activeSourceID: sourceID, prepared: ready) }
            .environment(parental)
            .environment(ImportFlowController())
            .environment(\.modelSaveTicks, ModelSaveTickSource.quiet)
            .environment(Self.heroStore(container))
            .environment(AppRouter())
            .environment(SourceSwitchCoordinator.shared)
            .environment(ArtworkLoaderProvider(container: container))
            .modelContainer(container)
        host = UIHostingController(rootView: AnyView(root))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        brake = Task { [self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            expired = true
            Issue.record("Notbremse: ein Warten des Tests wurde nie bedient (Läufe \(started), \(outcomes), Anzeige \(shown))")
            continuation.yield()
        }
    }

    private func installHooks() {
        var hooks = CatalogCountProbe.Hooks()
        hooks.started = { [self] in started += 1; continuation.yield() }
        hooks.kept = { [self] in kept += 1; continuation.yield() }
        hooks.finished = { [self] in outcomes.append($0); continuation.yield() }
        hooks.shown = { [self] in shown.append($0); continuation.yield() }
        hooks.writeGate = { [self] in self.writeGate }
        hooks.markRead = { [self] context, ids in
            if let read = markRead { return try read(context, ids) }
            return try TitleListHiddenMark.read(in: context, sourceIDs: ids)
        }
        hooks.groupRead = { [self] request in
            requests.append(request)
            if failures > 0 { failures -= 1; throw CountFailure() }
            return nil
        }
        hooks.afterRead = { [self] in
            guard let action = afterRead else { return }
            afterRead = nil
            await action()
        }
        hooks.afterFallback = { [self] in
            guard let action = afterFallback else { return }
            afterFallback = nil
            await action()
        }
        CatalogCountProbe.hooks[sourceID] = hooks
    }

    private static func heroStore(_ container: ModelContainer) -> CatalogHeroStore {
        CatalogHeroStore(
            container: container,
            artwork: RailArtworkStore(
                loader: ArtworkLoaderProvider(container: container).loader,
                policy: { EnrichmentPolicy(enrichmentEnabled: false) }
            ),
            trending: TrendingRailHostedFixture.leererStore(container: container),
            fileStore: CatalogHeroFileStore(
                directoryURL: FileManager.default.temporaryDirectory
                    .appending(path: "catalog-count-\(UUID().uuidString)", directoryHint: .isDirectory)
            ),
            policy: { EnrichmentPolicy(enrichmentEnabled: false) }
        )
    }

    func wait(_ condition: () -> Bool) async {
        while !condition(), !expired { for await _ in events { break } }
    }

    func waitOutcomes(_ count: Int) async { await wait { outcomes.count >= count } }
    /// Wartet, bis die Zeile zuletzt `value` zeigt. Die Änderungsmeldung (`onChange`) einer nicht sichtbaren Ansicht kommt erst mit dem nächsten
    /// Layoutdurchgang; jeder Wartedurchlauf stößt ihn deshalb an.
    func waitShown(_ value: Int?) async {
        while shown.last != .some(value), !expired {
            await redraw()
            if shown.last == .some(value) { break }
            for await _ in events { break }
        }
    }

    /// Ein Neuzeichnen **ohne** Wechsel von Betriebsart, Zähler oder Favoriten (die Fensterbreite ändert nur `windowWidth`).
    func redraw() async {
        wide.toggle()
        window.frame = CGRect(x: 0, y: 0, width: wide ? 394 : 393, height: 852)
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        for _ in 0..<10 { await Task.yield() }
    }

    private var pokes = 0

    /// Ein echter Auslöser ohne Einfluss auf die Zahl: eine neue Favoriten-Kategorie (steht im Ladeschlüssel).
    func poke() {
        pokes += 1
        container.mainContext.insert(FavoriteGroup(sourceID: sourceID, kind: .vod, groupTitle: "Poke \(pokes)"))
        try? container.mainContext.save()
    }

    func lockGroup() async throws {
        #expect(await parental.verify(try #require(ParentalPIN("1234"))) == .verified)
        #expect(await parental.closeLock(group: HiddenGroupKey(sourceID: sourceID, kind: .vod, groupTitle: "Frei"), isRecognized: false))
        parental.relock()
    }

    func tearDown() {
        brake?.cancel()
        CatalogCountProbe.hooks[sourceID] = nil
        window.isHidden = true
        window.rootViewController = nil
        host = nil
        TitleGroupingReadGate.setDebugOverride(readBefore)
        if let switchBefore { TitleGroupingUserSetting.setEnabled(switchBefore) } else {
            TitleGroupingUserSetting.reset()
        }
    }
}

typealias Bed = CountBed
#endif

import SwiftData
import SwiftUI
import Testing
import UIKit
@testable import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// Die gehostete Startseite (`HomeContent`) mit der Umgebung der App, einem kleinen Katalog und Favoriten (erfundene
/// Titel) und der Prüfnaht `HomeTitleListProbe` — gemeinsame Bühne der Tests der Favoriten-Reihe (B-908 P6-3c). Jede
/// Aussage hängt an Quittungen (Reihenbau veröffentlicht oder verworfen, Start des Aufbaus), nie an Wartezeiten. Der Aufbau
/// wird nach seinem ersten Durchgang angehalten (`HomeRebuildProbe.onMidRebuild`), damit Bilderkette und Netz ruhen.
@MainActor
final class HomeBed {
    let sourceID = UUID()
    /// Die aktive Quelle der gehosteten Startseite (ein Test darf sie wechseln).
    let activeSource: ActiveSourceBox
    let sceneID = UUID()
    let container: ModelContainer
    let parental: ParentalControlModel
    private var window: UIWindow!
    private var gateBefore: Bool?
    private var switchBefore: Bool?
    private(set) var rebuilds: [HomeTitleListProbe.Rebuild] = []
    private(set) var overviews: [[String]] = []
    private(set) var anchorCalls: [HomeTitleListProbe.AnchorCall] = []
    private(set) var selected: [(String, HomeTitleListProbe.Targets)] = []
    private let events: AsyncStream<Void>
    private let eventContinuation: AsyncStream<Void>.Continuation
    private var expired = false
    private var brake: Task<Void, Never>?
    /// Hält jeden **folgenden** Aufbau an seinem Start an (er kann dann nichts veröffentlichen): Die Seite zeigt, was der
    /// letzte veröffentlichte Aufbau hinterlassen hat, während sich der Zustand darunter ändert.
    var holdStarts = false
    /// Hält die **ersten** Aufbauten an ihrem Start, bis `unpark()` sie freigibt: Ein Test installiert so seine Prüfnaht, bevor irgendein Aufbau liest.
    private var parked: Bool
    private var parkedStarts: [CheckedContinuation<Void, Never>] = []
    /// B-908 P6-7c-2b: Der Stand des Schreib-Tors, den die Startseite über die Prüfnaht liest (ab Werk zu, wie der Build).
    var writeGate = TitleGroupingReleaseGate.Snapshot(isOpen: false, generation: 0)
    /// Die Gruppenlesungen der Startseite (jeder Aufruf der Prüfnaht, in Reihenfolge) und ein Ersatz dafür (`nil` = die echte Lesung).
    private(set) var groupReads: [TitleFavoriteGroupRequest] = []
    var groupRead: ((TitleFavoriteGroupRequest) async throws -> TitleFavoriteGroupReading?)?
    /// Prüfnähte an den Wirkstellen des Aufbaus (B-908 P6-7c-2b): `atSite` läuft vor der Prüfung der Stelle, `afterBackground` vor der ersten
    /// Gruppenabfrage; `sitesSeen` und `wrote` zählen, welche Stellen erreicht wurden und welche geschrieben haben.
    var atSite: ((String) async -> Void)?
    var afterBackground: (() async -> Void)?
    private(set) var sitesSeen: [String] = []
    private(set) var wrote: [String] = []
    /// Lässt den Aufbau nach seinem ersten Durchgang weiterlaufen (statt ihn dort anzuhalten); nur für Tests, die die Bilderkette erreichen
    /// wollen und sie an der ersten Wirkstelle selbst beenden.
    var passMid = false

    /// Katalog: „Moonlit Platform“ in zwei Fassungen (a Frei, b Movies EN; gleiche Kennung `t:1`), dazu „Quiet Orbit“ (c).
    /// Favoriten: c (300), a (200), b (100) — b ist der früheste Stern des Titels.
    init(
        gateOpen: Bool, stack: Bool = false, pin: Bool = false, size: CGSize = CGSize(width: 393, height: 852),
        gone: Bool = false, writeGateOpen: Bool = false, deadRows: Int = 0, parkStarts: Bool = false, ownVersion: Bool = false
    ) async throws {
        parked = parkStarts
        container = try ModelContainerFactory.makeInMemoryContainer()
        try Self.seed(container, sourceID: sourceID)
        if gone { try Self.seedGone(container, sourceID: sourceID, deadRows: deadRows, ownVersion: ownVersion) }
        writeGate = TitleGroupingReleaseGate.Snapshot(isOpen: writeGateOpen, generation: 0)
        activeSource = ActiveSourceBox(sourceID)
        parental = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: pin
        )
        await parental.load()
        if pin { _ = await parental.setUpPINForVersionTests("1234") }
        gateBefore = UserDefaults.standard.object(forKey: TitleGroupingReadGate.debugKey) as? Bool
        switchBefore = UserDefaults.standard.object(forKey: TitleGroupingUserSetting.key) as? Bool
        TitleGroupingReadGate.setDebugOverride(gateOpen)
        TitleGroupingUserSetting.reset()
        (events, eventContinuation) = AsyncStream.makeStream(of: Void.self)
        installHooks()
        let root = Harness(
            source: activeSource, sceneID: sceneID, model: parental, artwork: ArtworkLoaderProvider(container: container),
            trending: TrendingRailStore(container: container), stack: stack
        )
            .modelContainer(container)
        let host = UIHostingController(rootView: root)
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
            eventContinuation.yield()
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
        // Auch die leeren Serienbestände sind aktuell. Sonst startet Entdecken eine echte
        // Reparatur, die Revision und Reparaturstand mitten im Test ändern kann.
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .series)
        meta.seriesDirectoryTitleKeyVersion = TitleIdentity.ruleVersion
        container.mainContext.insert(CachedSeriesDerivation(sourceID: sourceID, version: SeriesGrouping.derivationVersion))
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

    /// Die echte Gruppenlesung auf einem Hintergrund-Repository (für Tests, die sie verändern oder begleiten).
    func realRead(_ request: TitleFavoriteGroupRequest) async throws -> TitleFavoriteGroupReading {
        let cache = await ChannelCacheRepository.makeBackground(modelContainer: container)
        return try await cache.titleFavoriteGroup(request)
    }

    private func installHooks() {
        var hooks = HomeTitleListProbe.Hooks()
        hooks.writeGate = { [self] in writeGate }
        hooks.atSite = { [self] site in
            sitesSeen.append(site)
            await atSite?(site)
        }
        hooks.afterBackground = { [self] in await afterBackground?() }
        hooks.wrote = { [self] in wrote.append($0) }
        hooks.groupRead = { [self] request in
            groupReads.append(request)
            return try await groupRead?(request)
        }
        hooks.rebuilt = { [self] in rebuilds.append($0); eventContinuation.yield() }
        hooks.overview = { [self] in overviews.append($0); eventContinuation.yield() }
        hooks.anchorCall = { [self] in anchorCalls.append($0) }
        hooks.selected = { [self] in selected.append(($0, $1)) }
        HomeTitleListProbe.hooks[sceneID] = hooks
        // Hält jeden Aufbau nach seinem ersten Durchgang an (bis zum Abbruch): keine Bilderkette, kein Netz.
        HomeRebuildProbe.onMidRebuild[sceneID] = { [self] in
            if passMid { return }
            let (stream, _) = AsyncStream.makeStream(of: Void.self)
            for await _ in stream { break }
        }
        HomeRebuildProbe.onStart[sceneID] = { [self] in
            eventContinuation.yield()
            if parked { await withCheckedContinuation { parkedStarts.append($0) } }
            guard holdStarts else { return }
            let (stream, _) = AsyncStream.makeStream(of: Void.self)
            for await _ in stream { break }
        }
    }

    /// Friert die Menge der begonnenen Aufbauten ein. Bis zur Freigabe kann nur
    /// ein Aufbau aus dieser Menge quittieren, jeder davon genau einmal.
    func parkFollowingStarts() -> Range<Int> {
        parked = true
        return rebuilds.count..<(HomeRebuildProbe.startedIdentities[sceneID]?.count ?? 0)
    }

    /// Die Aufbauten, die beim Ersetzen schon begonnen hatten und noch nicht quittiert haben (`replaceRun`).
    private var replacedRuns: Range<Int>?

    /// Gibt die angehaltenen Starts frei (`parkStarts`), **sobald der Entdecken-Lauf der Seite durch ist**: Danach ändert sich die Kennung des
    /// Aufbaus nicht mehr, und der letzte angehaltene Start wird nicht von einem Nachfolger abgebrochen.
    func unpark() async {
        await waitForDiscover()
        releaseStarts()
    }

    private func releaseStarts() {
        parked = false
        parkedStarts.forEach { $0.resume() }
        parkedStarts = []
    }

    func tearDown() {
        releaseStarts()
        brake?.cancel()
        HomeTitleListProbe.hooks[sceneID] = nil
        HomeRebuildProbe.onMidRebuild[sceneID] = nil
        HomeRebuildProbe.onStart[sceneID] = nil
        HomeRebuildProbe.startedIdentities[sceneID] = nil
        window.isHidden = true
        window.rootViewController = nil
        TitleGroupingReadGate.setDebugOverride(gateBefore)
        if let switchBefore { TitleGroupingUserSetting.setEnabled(switchBefore) } else {
            TitleGroupingUserSetting.reset()
        }
    }

    // MARK: Warten auf Quittungen

    /// Wartet, bis ein Reihenbau veröffentlicht wurde, nachdem `after` Quittungen vorlagen; liefert die neue Quittung.
    func waitPublished(after count: Int = 0) async -> HomeTitleListProbe.Rebuild? {
        while !expired {
            if let found = rebuilds.dropFirst(count).first(where: \.published) { return found }
            for await _ in events { break }
        }
        return nil
    }

    /// Wartet auf die erste Quittung eines Reihenbaus nach `count` Quittungen, **veröffentlicht oder verworfen**.
    func waitRebuilt(after count: Int = 0) async -> HomeTitleListProbe.Rebuild? {
        while !expired {
            if let found = rebuilds.dropFirst(count).first { return found }
            for await _ in events { break }
        }
        return nil
    }

    /// Wartet, bis **jeder** gestartete Aufbau quittiert hat (veröffentlicht oder verworfen), und liefert die zuletzt eingegangene Quittung.
    /// **Das ist nicht zwingend die des letzten Starts:** Ein ersetzter Lauf kann nach seinem Nachfolger quittieren (dafür `waitReplacedRuns`).
    func waitAllRebuilt() async -> HomeTitleListProbe.Rebuild? {
        while !expired {
            let starts = HomeRebuildProbe.startedIdentities[sceneID]?.count ?? 0
            if starts > 0, rebuilds.count >= starts { return rebuilds.last }
            for await _ in events { break }
        }
        return nil
    }

    /// Wartet, bis ein Reihenbau veröffentlicht wurde, dessen Übersicht unter dem Sperrzähler `revision` gefaltet wurde (er
    /// entstand also nach der Änderung des Zählers; ein Aufbau mit älterem Zähler zählt nicht). Ohne Frist.
    func waitPublished(foldedUnderRevision revision: Int) async -> HomeTitleListProbe.Rebuild? {
        while !expired {
            if let found = rebuilds.first(where: { $0.published && $0.stampRevision == revision }) { return found }
            for await _ in events { break }
        }
        return nil
    }

    /// Wartet, bis die Startseite nach dem Start **ruhig** steht: Das Laden der Entdecken-Sektionen ist durch (ihr Aufbau ist
    /// gestartet), jeder gestartete Aufbau hat quittiert (veröffentlicht oder verworfen), und der letzte hat veröffentlicht.
    /// Ohne das kann ein später Aufbau (Serien-Heilung, Entdecken) einen Test überholen — und mit offener Übersicht (die Startseite
    /// verschwindet beim Push, SwiftUI bricht ihren `.task` ab) bekäme er keinen Nachfolger mehr. Ereignisbasiert, ohne Frist.
    func waitQuiet() async {
        await waitForDiscover()
        while !expired {
            let starts = HomeRebuildProbe.startedIdentities[sceneID]?.count ?? 0
            if rebuilds.count == starts, rebuilds.last?.published == true {
                await settle()
                // Noch derselbe Stand nach dem Auslaufen der Hauptschleife? Dann ist nichts mehr unterwegs.
                if (HomeRebuildProbe.startedIdentities[sceneID]?.count ?? 0) == starts, rebuilds.count == starts { return }
                continue
            }
            for await _ in events { break }
        }
    }

    /// SwiftUI kann mehrere Abschlüsse in einem Aufbau zusammenfassen und die 1 überspringen.
    private func waitForDiscover() async {
        while !expired {
            let starts = HomeRebuildProbe.startedIdentities[sceneID] ?? []
            if starts.contains(where: { $0.range(of: #"discoverCompletedRuns: [1-9]"#, options: .regularExpression) != nil }) { return }
            for await _ in events { break }
        }
    }

    /// Wartet, bis die Kennung eines gestarteten Aufbaus `text` enthält (die Kennung zeigt, was sich geändert hat).
    func waitStart(containing text: String) async {
        while !expired {
            if (HomeRebuildProbe.startedIdentities[sceneID] ?? []).contains(where: { $0.contains(text) }) { return }
            for await _ in events { break }
        }
    }

    /// Wartet, bis mindestens `count` Aufbauten gestartet sind.
    func waitStarts(_ count: Int) async {
        while (HomeRebuildProbe.startedIdentities[sceneID] ?? []).count < count, !expired { for await _ in events { break } }
    }

    func waitOverview(count: Int) async {
        while overviews.count < count, !expired { for await _ in events { break } }
    }

    /// Wartet, bis die zuletzt ausgewertete Übersicht genau diese Karten zeigt (Ereignis je Auswertung, keine Frist).
    func waitOverviewShows(_ ids: [String]) async {
        while overviewIDs != ids, !expired { for await _ in events { break } }
    }

    /// Die Kennungen (Stream-Kennung) der Karten der zuletzt ausgewerteten Übersicht.
    var overviewIDs: [String] {
        (overviews.last ?? []).map { String($0.split(separator: "|").last ?? "") }
    }

    /// Führt `change` aus, wartet auf die nächste Auswertung der Übersicht und lässt die Hauptschleife auslaufen; liefert die
    /// Karten der letzten Auswertung. Aussage ohne Frist: Ohne Auswertung greift nur die Notbremse des Tests.
    func overviewAfter(_ change: () async -> Void) async -> [String] {
        let count = overviews.count
        await change()
        await waitOverview(count: count + 1)
        await settle()
        return overviewIDs
    }

    /// Ein Neuzeichnen **ohne** Wechsel von Betriebsart, Zähler oder Favoriten: Die Fensterbreite ändert nur `@State` der Seite.
    func redraw() async {
        window.frame = CGRect(x: 0, y: 0, width: window.frame.width + 1, height: window.frame.height)
        window.rootViewController?.view.setNeedsLayout()
        window.rootViewController?.view.layoutIfNeeded()
        await settle()
    }

    /// Lässt die Hauptschleife mehrfach laufen (und zeichnet neu) — für „es geschieht nichts mehr“ ohne Frist.
    func settle() async {
        for _ in 0..<10 {
            window.rootViewController?.view.setNeedsLayout()
            window.rootViewController?.view.layoutIfNeeded()
            await Task.yield()
        }
    }
}

// MARK: Ersetzte Aufbauten (B-984)

extension HomeBed {
    /// Ersetzt den laufenden Auftrag aus einer Prüfnaht heraus (nur beim ersten gültigen Lauf) und hält die Nachfolger an. Sonst kann ein
    /// Nachfolger schon veröffentlichen, bevor der ersetzte Lauf quittiert (B-984: 4 bis 7 von 600), und ein Test, der erst danach zählt,
    /// wartet auf einen Aufbau, den es nicht mehr gibt.
    func replaceRun(_ change: () -> Void) {
        guard replacedRuns == nil, !Task.isCancelled else { return }
        replacedRuns = parkFollowingStarts()
        change()
        eventContinuation.yield()
    }

    /// Die Quittungen aller mit `replaceRun` ersetzten Aufbauten; die Nachfolger bleiben bis `unpark()` angehalten.
    func waitReplacedRuns() async -> [HomeTitleListProbe.Rebuild]? {
        while replacedRuns == nil, !expired { for await _ in events { break } }
        guard let replacedRuns, !replacedRuns.isEmpty else { return nil }
        for index in replacedRuns where await waitRebuilt(after: index) == nil { return nil }
        return Array(rebuilds[replacedRuns])
    }
}

extension HomeBed {
    /// Entfernte Fassungen (B-908 P6-7c-2b): `z` (Kennung `t:3`, Stern 400) gehört zum Titel „Orbit Gate“, dessen einzige vorhandene
    /// Fassung `y` nicht favorisiert ist (Karte „nur entfernt“); `zc` (Kennung `t:2`, Stern 50) hängt an „Quiet Orbit“ (`c` zeigt).
    /// `deadRows` fügt so viele tote Sterne hinzu (neuer als alle, ohne Katalogzeile und ohne gespeicherte Kennung).
    static func seedGone(_ container: ModelContainer, sourceID: UUID, deadRows: Int, ownVersion: Bool) throws {
        let meta = try #require(try container.mainContext.fetch(FetchDescriptor<CachedSourceMeta>()).first)
        let generation = try #require(meta.activeChannelGeneration(for: .vod))
        container.mainContext.insert(CachedChannel(
            streamID: "y", name: "Orbit Gate", groupTitle: "Frei", kind: .vod, sourceID: sourceID,
            importOrder: 3, generation: generation, titleKey: "t:3"
        ))
        for (id, key, seconds) in [("z", "t:3", 400.0), ("zc", "t:2", 50.0)] {
            let row = FavoriteChannel(channelStreamID: id, sourceID: sourceID, kind: .vod)
            row.addedAt = Date(timeIntervalSince1970: seconds)
            row.titleKey = key
            container.mainContext.insert(row)
        }
        if ownVersion {
            // Eine eigene Zeile auf der ersten freien Fassung `y` mit fremder gespeicherter Kennung (K1): eigene Karte, keine Mitgliedschaft.
            let row = FavoriteChannel(channelStreamID: "y", sourceID: sourceID, kind: .vod)
            row.addedAt = Date(timeIntervalSince1970: 200)
            row.titleKey = "t:fremd"
            container.mainContext.insert(row)
        }
        for index in 0..<deadRows {
            let row = FavoriteChannel(channelStreamID: "dead\(index)", sourceID: sourceID, kind: .vod)
            row.addedAt = Date(timeIntervalSince1970: 1_000 + Double(index))
            container.mainContext.insert(row)
        }
        try container.mainContext.save()
    }
}

/// Die echte Startseite mit der Umgebung der App; optional in einem `NavigationStack` (für die Übersicht).
private struct Harness: View {
    let source: ActiveSourceBox
    let sceneID: UUID
    let model: ParentalControlModel
    let artwork: ArtworkLoaderProvider
    let trending: TrendingRailStore
    let stack: Bool
    @State private var router = AppRouter()
    @State private var importer = ImportFlowController()
    @State private var seed = HeroSessionSeedStore(seed: 7)

    var body: some View {
        // Die Umgebung steht **außerhalb** des `NavigationStack`: Gepushte Ziele erben sie nur von dort.
        Group {
            if stack { NavigationStack { page } } else { page }
        }
        .environment(router)
        .environment(importer)
        .environment(seed)
        .environment(SourceSwitchCoordinator.shared)
        .environment(model)
        .environment(artwork)
        .environment(trending)
    }

    private var page: some View { HomeContent(activeSourceID: source.id, sceneID: sceneID) }
}

/// Die aktive Quelle als beobachtbarer Wert, damit ein Test sie bei offener Seite wechseln kann.
@MainActor @Observable
final class ActiveSourceBox {
    var id: UUID
    init(_ id: UUID) { self.id = id }
}
#endif

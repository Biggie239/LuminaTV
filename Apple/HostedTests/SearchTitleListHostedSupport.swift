import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// Die gehostete Suchseite mit der Umgebung der App, einem kleinen Katalog (erfundene Titel) und der Prüfnaht
/// `SearchProbe` — gemeinsame Bühne der Tests der Titel-Listen-Suche (B-908 P6-2). Je Bühne eine eigene Quelle, eigene
/// `UserDefaults` für Verlauf und Bereiche und eine **gesteuerte** Tick-Quelle: Kein fremdes Speichern im Prozess
/// startet einen Lauf, und der Nachlauf „Speicher-Tick“ wird vom Test ausgelöst.
@MainActor
final class SearchBed {
    let sourceID: UUID
    let container: ModelContainer
    let parental: ParentalControlModel
    private var window: UIWindow!
    private var host: UIHostingController<AnyView>!
    private let defaultsName = "SearchBed.\(UUID().uuidString)"
    private let tickContinuation: AsyncStream<Void>.Continuation
    private var gateBefore: Bool?
    private var switchBefore: Bool?

    private(set) var searched: [TitleListMode?] = []
    private(set) var shown: [SearchProbe.Shown] = []
    private(set) var clearedCount = 0
    private let events: AsyncStream<Void>
    private let eventContinuation: AsyncStream<Void>.Continuation
    private let held: AsyncStream<Void>
    private let heldContinuation: AsyncStream<Void>.Continuation
    private let release: AsyncStream<Void>
    private let releaseContinuation: AsyncStream<Void>.Continuation
    /// Welcher Aufruf des Suchers (gezählt ab dem ersten) nach seinem Rücklauf angehalten wird.
    private var searchCalls = 0
    private var holdAtCall: Int?
    /// Schlüsselaufgabe der Seite gestartet (jeder Schlüsselwechsel, Zähler und Ereignis).
    private(set) var keyStarts = 0
    /// Wie oft die Schlüsselaufgabe gestartet war, als die jeweilige Zuweisung geschah: Alles danach ist ein weiterer Start.
    private(set) var keyStartsAtShown: [Int] = []
    private let keyEvents: AsyncStream<Void>
    private let keyContinuation: AsyncStream<Void>.Continuation
    /// Der Leser des gruppierten Einstiegs: Aufrufe (Kandidaten), Quittung beim Eintritt, Freigabe, Ende des Tipps.
    private(set) var readerCalls: [GroupedEntryCandidates] = []
    private(set) var tapsEnded = 0
    private var readerResult: GroupedEntryResult?
    private let readerEvents: AsyncStream<Void>
    private let readerContinuation: AsyncStream<Void>.Continuation
    private let readerGo: AsyncStream<Void>
    private let readerGoContinuation: AsyncStream<Void>.Continuation
    private var setQuery: ((String) -> Void)?
    /// Notbremse: Nach 20 s wacht jedes Warten auf, und der Test scheitert, statt den Lauf am Wächter zu verlieren.
    private var expired = false
    private var brake: Task<Void, Never>?
    private let queryEvents: AsyncStream<Void>
    private let queryContinuation: AsyncStream<Void>.Continuation

    /// Katalog: „Moonlit Platform“ in zwei Fassungen (a, b; gleiche Kennung), dazu „Quiet Orbit“ (c).
    init(
        gateOpen: Bool, pin: Bool = false, lockEverything: Bool = false, interfaceStyle: UIUserInterfaceStyle = .unspecified,
        size: CGSize = CGSize(width: 393, height: 852), dynamicType: DynamicTypeSize = .large
    ) async throws {
        let sourceID = UUID()
        self.sourceID = sourceID
        container = try ModelContainerFactory.makeInMemoryContainer()
        try Self.seed(container, sourceID: sourceID)

        parental = ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: pin || lockEverything)
        // „Alles gesperrt“ ohne PIN-Sitzung: ein Modell mit Angebot, das nie geladen wurde (`lockSnapshot == .lockEverything`).
        if !lockEverything { await parental.load() }
        if pin { _ = await parental.setUpPINForVersionTests("1234") }
        gateBefore = UserDefaults.standard.object(forKey: TitleGroupingReadGate.debugKey) as? Bool
        switchBefore = UserDefaults.standard.object(forKey: TitleGroupingUserSetting.key) as? Bool
        TitleGroupingReadGate.setDebugOverride(gateOpen)
        TitleGroupingUserSetting.reset()

        (events, eventContinuation) = AsyncStream.makeStream(of: Void.self)
        (queryEvents, queryContinuation) = AsyncStream.makeStream(of: Void.self)
        (held, heldContinuation) = AsyncStream.makeStream(of: Void.self)
        (keyEvents, keyContinuation) = AsyncStream.makeStream(of: Void.self)
        (readerEvents, readerContinuation) = AsyncStream.makeStream(of: Void.self)
        (readerGo, readerGoContinuation) = AsyncStream.makeStream(of: Void.self)
        (release, releaseContinuation) = AsyncStream.makeStream(of: Void.self)
        let (ticks, tickContinuation) = AsyncStream.makeStream(of: Void.self)
        self.tickContinuation = tickContinuation
        let defaults = try #require(UserDefaults(suiteName: defaultsName))
        installHooks() // vor dem Aufbau der Seite: Ihre erste Aufgabe fragt die Prüfnaht schon

        let root = NavigationStack { SearchContent(activeSourceID: sourceID) }
            .environment(parental)
            .environment(ImportFlowController())
            .environment(AppRouter())
            .environment(SourceSwitchCoordinator.shared)
            .environment(ArtworkLoaderProvider(container: container))
            .environment(\.modelSaveTicks, ModelSaveTickSource { _ in ticks })
            .environment(\.appDefaults, defaults)
            .environment(\.horizontalSizeClass, size.width < 600 ? .compact : .regular)
            .environment(\.dynamicTypeSize, dynamicType)
            .modelContainer(container)
        host = UIHostingController(rootView: AnyView(root))
        host.overrideUserInterfaceStyle = interfaceStyle
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        armBrake()
    }

    private func armBrake() {
        brake = Task { [self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            expired = true
            Issue.record("Notbremse: ein Warten des Tests wurde nie bedient")
            for continuation in [eventContinuation, queryContinuation, heldContinuation, keyContinuation, readerContinuation] {
                continuation.yield()
            }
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
        try container.mainContext.save()

    }

    private func installHooks() {
        var hooks = SearchProbe.Hooks()
        hooks.searched = { [self] in searched.append($0) }
        hooks.shown = { [self] in shown.append($0); keyStartsAtShown.append(keyStarts); eventContinuation.yield() }
        hooks.cleared = { [self] in clearedCount += 1; eventContinuation.yield() }
        hooks.suppressDestinations = true
        hooks.queryReady = { [self] in setQuery = $0; queryContinuation.yield() }
        hooks.keyTaskStarted = { [self] in keyStarts += 1; keyContinuation.yield() }
        hooks.tapEnded = { [self] in tapsEnded += 1; eventContinuation.yield() }
        hooks.afterSearch = { [self] in
            searchCalls += 1
            guard searchCalls == holdAtCall else { return }
            holdAtCall = nil
            heldContinuation.yield()
            for await _ in release { break }
        }
        SearchProbe.hooks[sourceID] = hooks
    }

    func tearDown() {
        brake?.cancel()
        // Die Prüfnaht bleibt als leerer Eintrag mit `suppressDestinations` stehen: Zeichnet sich die Seite beim Abbau noch
        // einmal, würde sie sonst das gesetzte Ziel als Detailseite pushen (die Umgebung der App fehlt im Test).
        var inert = SearchProbe.Hooks()
        inert.suppressDestinations = true
        SearchProbe.hooks[sourceID] = inert
        window.isHidden = true
        window.rootViewController = nil
        host = nil
        TitleGroupingReadGate.setDebugOverride(gateBefore)
        if let switchBefore { TitleGroupingUserSetting.setEnabled(switchBefore) } else {
            TitleGroupingUserSetting.reset()
        }
        UserDefaults.standard.removePersistentDomain(forName: defaultsName)
    }

    // MARK: Bedienung

    /// Gibt den Suchtext ein — über den Setter, den die Seite beim Erscheinen reicht (das Systemfeld der Leiste ist im
    /// Host nicht bedienbar). Die Eingabe löst die normale Entprellung und den Lauf aus.
    func type(_ text: String) async throws {
        while setQuery == nil, !expired { for await _ in queryEvents { break } }
        let set = try #require(setQuery)
        set(text)
    }

    /// Wartet, bis mindestens `count` Zuweisungen der Treffer stattfanden.
    func waitShown(_ count: Int) async {
        while shown.count < count, !expired { for await _ in events { break } }
    }

    func waitCleared(_ count: Int) async {
        while clearedCount < count, !expired { for await _ in events { break } }
    }

    /// Der nächste Aufruf des Suchers wird nach seinem Rücklauf angehalten, bis `releaseHeld()` kommt.
    func holdNextRun() { holdNthCall(1) }
    /// Der `n`-te Aufruf des Suchers ab jetzt (2 = der Rückfall Q5 des nächsten Laufs ohne lesbare Marke).
    func holdNthCall(_ n: Int) { holdAtCall = searchCalls + n }
    func waitUntilHeld() async { if !expired { for await _ in held { break } } }
    func releaseHeld() { releaseContinuation.yield() }

    /// Der Speicher-Tick des Nachlaufs (die Seite wartet danach 500 ms und sucht).
    func tick() { tickContinuation.yield() }

    /// Erzwingt ein Neuzeichnen der Seite und lässt die danach gestarteten Aufgaben anlaufen — für „es startet nichts
    /// mehr“ gilt dann das Ereignis `keyStarts`, nicht die Zahl der Takte.
    func renderPass() async {
        for _ in 0..<3 {
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            CATransaction.flush()
            await settle()
        }
    }

    /// Wartet, bis die Schlüsselaufgabe `count`-mal gestartet ist.
    func waitKeyStarts(_ count: Int) async {
        while keyStarts < count, !expired { for await _ in keyEvents { break } }
    }

    /// Der Leser des gruppierten Einstiegs wird angehalten (Quittung `waitForReader`) und liefert `result`, sobald
    /// `releaseReader()` kommt. `nil` ist ein Lesefehler.
    func holdReader(result: GroupedEntryResult?) {
        readerResult = result
        SearchProbe.hooks[sourceID]?.reader = { [self] candidates in
            readerCalls.append(candidates)
            readerContinuation.yield()
            for await _ in readerGo { break }
            return readerResult
        }
    }
    func waitForReader(calls: Int = 1) async {
        while readerCalls.count < calls, !expired { for await _ in readerEvents { break } }
    }
    func releaseReader() { readerGoContinuation.yield() }
    func waitTapsEnded(_ count: Int) async {
        while tapsEnded < count, !expired { for await _ in events { break } }
    }

    /// Das Deck des Titels „Moonlit Platform“ (Fassungen a und b) mit gemerkter Fassung `remembered`.
    func deck(remembered: String) -> GroupedEntryResult {
        func version(_ id: String, _ group: String) -> CachedChannelSnapshot {
            CachedChannelSnapshot(streamID: id, name: "Moonlit Platform", groupTitle: group, kind: .vod, sourceID: sourceID, titleKey: "t:1")
        }
        return .channels(
            TitleVersionDeck(
                entry: .film(sourceID: sourceID, streamID: "a"), scope: .init(sourceID: sourceID, kind: .vod, titleKey: "t:1"),
                generation: nil, versions: [version("a", "Frei"), version("b", "Movies EN")]
            ),
            remembered: remembered, downloaded: []
        )
    }

    /// Lässt die Hauptschleife mehrfach laufen — für „es geschieht nichts mehr“ ohne Frist.
    func settle() async { for _ in 0..<20 { await Task.yield() } }

    func image() -> UIImage {
        host.view.layoutIfNeeded()
        return UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
    }
}
#endif

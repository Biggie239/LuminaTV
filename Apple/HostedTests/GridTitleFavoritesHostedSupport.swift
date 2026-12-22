import SwiftData
import SwiftUI
import Testing
import UIKit
@testable import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// Die gehosteten Poster-Raster (`CatalogGroupGridScreen` für Filme, `SeriesGroupGridScreen` für M3U-Serien) mit der Umgebung der App,
/// einem kleinen Katalog (erfundene Titel) und der Prüfnaht `GridTitleFavoritesProbe` — gemeinsame Bühne der Tests der Raster-Abzeichen
/// (B-908 P6-8a-2). Jede Aussage hängt an Quittungen (Beginn und Ende eines Laufs, gezeigte Abzeichen), nie an Wartezeiten.
@MainActor
// Eine Bühne für alle Raster-Tests (Abzeichen und Kartenmenü): Haken, Warte- und Eingriffsfunktionen gehören zusammen.
// swiftlint:disable:next type_body_length
final class GridBed {
    /// Filme (Stream-Form, vod), Xtream-Serien (Stream-Form, Art Serie, Favorit über die Stream-ID) und M3U-Serien (Verzeichnisform).
    enum Screen { case movies, xtreamSeries, m3uSeries }
    private var isStreamForm: Bool { screen != .m3uSeries }
    private var channelKind: ChannelKind { screen == .movies ? .vod : .series }

    let sourceID: UUID
    let container: ModelContainer
    let parental: ParentalControlModel
    let screen: Screen
    private var window: UIWindow!
    private var host: UIHostingController<AnyView>!
    private var readBefore: Bool?
    private var switchBefore: Bool?
    private let sortKey: String
    private var sortBefore: Any?
    private var settingsRestored = false
    private var detached = false

    /// Die Anfragen der Abrufe (Beginn, vor jedem Abruf) und die Quittungen der Läufe.
    private(set) var started: [TitleFavoriteGroupRequest] = []
    private(set) var ran: [GridTitleFavorites.Finished] = []
    private(set) var shown: [String: Bool] = [:]
    private(set) var shownCount = 0
    /// Die gemessene Breite des zuletzt gemeldeten Rasteraufbaus.
    private(set) var builtWidth: CGFloat = 0
    /// Was das Kartenmenü je Karte zeigt (`true`: „Aus Favoriten entfernen“), und die Zahl der Favoriten-Abrufe eines Laufs.
    private(set) var menu: [String: Bool] = [:]
    /// Die Menüaktion je Karte (die des Menüknopfs im letzten Aufbau) und die Quittungen der Menü-Tipps.
    private(set) var taps: [String: GridMenuTap] = [:]
    private(set) var menuOutcomes: [GridTitleFavorites.MenuOutcome] = []
    /// Je Ablehnung `.state` die Prüfung und die abweichenden Felder (Diagnose für die Fehlermeldung eines Tests).
    private(set) var stateRejections: [String] = []
    /// Ersetzt die Deck-Lesung eines Menü-Tipps (`nil`: die echte); der Haken zählt jeden Beginn.
    var deckScript: ((GridCard) async -> Result<TitleFavoriteDeck?, any Error>?)?
    private(set) var deckStarts = 0
    private var heldDecks: [CheckedContinuation<Void, Never>] = []
    private var holdDecksFlag = false
    private(set) var fetches = 0
    private let ticks: AsyncStream<Void>
    private let tickContinuation: AsyncStream<Void>.Continuation
    /// Das Schreib-Tor, das das Raster über die Prüfnaht liest (ab Werk zu, wie der Build).
    var writeGate = TitleGroupingReleaseGate.Snapshot(isOpen: false, generation: 0)
    private let events: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation
    private var expired = false
    private var brake: Task<Void, Never>?
    private var holdRead = false
    private var holdContinuation: CheckedContinuation<Void, Never>?
    var isHolding: Bool { holdContinuation != nil || !heldDecks.isEmpty }
    /// Prüfnaht: Das nächste `save()` der Bühne scheitert (ein Speicherfehler mitten im Test).
    var failNextSave = false
    /// Ersetzt die Lesung der Ausblendungsmarke (`nil`: die echte); der letzte Eintrag gilt weiter.
    var markScript: [() throws -> Set<HiddenGroupKey>] = []
    struct Failure: Error {}

    static let group = "G"
    /// Die M3U-Serienzeilen (Serienschlüssel, Titel, Titelkennung): eine Quelle für Katalog und gestempelte Favoriten.
    private static let directoryRows = [("d1", "Testserie", "t:7"), ("d2", "Testserie", "t:7"), ("d3", "Andere Serie", "t:8")]
    /// Gruppe der Fassung „a“ (für die gesperrte Fassung eines Titels in einer anderen Gruppe).
    private let aGroup: String

    /// Film-Raster: „Moonlit Platform“ in zwei Fassungen (a, b; Kennung `t:1`) und „Quiet Orbit“ (c; `t:2`), alle in Gruppe „G“.
    /// M3U-Raster: die Serie „Testserie“ in zwei Verzeichniszeilen (d1, d2; Kennung `t:7`) und „Andere Serie“ (d3; `t:8`).
    /// `stars` sind die eigenen Favoriten (Stream-Kennung bzw. Serienschlüssel); `gone` entfernte Fassungen (Anker, Kennung).
    /// `stampedStars` (nur M3U): die Favoriten tragen ihre Titelkennung schon (B-990). Ohne sie trägt das Nachstempeln, das das Serienraster
    /// beim Laden anstößt, die Kennung irgendwann während des Tests nach; die geänderte Favoriten-Signatur startet dann einen zweiten Lauf.
    init(
        screen: Screen = .movies, readGate: Bool = true, writeGateOpen: Bool = false, stars: [String] = [],
        gone: [(String, String)] = [], pin: Bool = false, userSwitch: Bool? = nil, size: CGSize = CGSize(width: 393, height: 852), sourceID: UUID = UUID(),
        marks: [() throws -> Set<HiddenGroupKey>] = [], aGroup: String = GridBed.group, stampedStars: Bool = false
    ) async throws {
        self.aGroup = aGroup
        self.sourceID = sourceID
        markScript = marks
        self.screen = screen
        sortKey = screen == .movies ? "sortOrder.\(ChannelKind.vod.rawValue)" : "sortOrder.series"
        (ticks, tickContinuation) = AsyncStream.makeStream(of: Void.self)
        // Alles, was werfen kann, steht vor den ersten Nebenwirkungen (Voreinstellungen, Prüfnaht): Ein Fehlschlag hinterlässt nichts.
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        container = try ModelContainerFactory.makeInMemoryContainer()
        parental = ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: pin)
        await parental.load()
        if pin { _ = await parental.setUpPINForVersionTests("1234") }
        (events, continuation) = AsyncStream.makeStream(of: Void.self)
        try seed(stars: stars, gone: gone, stampedStars: stampedStars)
        readBefore = UserDefaults.standard.object(forKey: TitleGroupingReadGate.debugKey) as? Bool
        switchBefore = UserDefaults.standard.object(forKey: TitleGroupingUserSetting.key) as? Bool
        sortBefore = UserDefaults.standard.object(forKey: sortKey)
        UserDefaults.standard.set(CatalogSortOrder.nameAsc.rawValue, forKey: sortKey)
        TitleGroupingReadGate.setDebugOverride(readGate)
        if let userSwitch { TitleGroupingUserSetting.setEnabled(userSwitch) } else {
            TitleGroupingUserSetting.reset()
        }
        writeGate = TitleGroupingReleaseGate.Snapshot(isOpen: writeGateOpen, generation: 0)
        installHooks()
        let content: AnyView = isStreamForm
            ? AnyView(CatalogGroupGridScreen(sourceID: sourceID, groupTitle: Self.group, kind: channelKind, channelCount: nil))
            : AnyView(SeriesGroupGridScreen(sourceID: sourceID, groupTitle: Self.group, channelCount: nil))
        let root = NavigationStack { content }
            .environment(parental)
            .environment(ImportFlowController())
            .environment(ArtworkLoaderProvider(container: container))
            .environment(\.modelSaveTicks, ModelSaveTickSource { [ticks] _ in ticks })
            .modelContainer(container)
        host = UIHostingController(rootView: AnyView(root))
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        brake = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, let self else { return }
            expired = true
            Issue.record("Notbremse: ein Warten des Tests wurde nie bedient")
            continuation.yield()
            release()
        }
    }

    private func seed(stars: [String], gone: [(String, String)], stampedStars: Bool) throws {
        let generation = UUID()
        let context = container.mainContext
        let source = Source(kind: isStreamForm ? .xtream : .m3uURL, displayName: "Test")
        source.id = sourceID
        context.insert(source)
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .vod)
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .series)
        meta.seriesDirectoryTitleKeyVersion = TitleIdentity.ruleVersion
        context.insert(meta)
        context.insert(CachedSeriesDerivation(sourceID: sourceID, version: SeriesGrouping.derivationVersion))
        if isStreamForm {
            context.insert(CachedChannelGroup(sourceID: sourceID, kind: channelKind, groupTitle: Self.group, channelCount: 3, generation: generation))
            if aGroup != Self.group {
                context.insert(CachedChannelGroup(sourceID: sourceID, kind: channelKind, groupTitle: aGroup, channelCount: 1, generation: generation))
            }
            for (index, (id, name, key)) in [("a", "Moonlit Platform", "t:1"), ("b", "Moonlit Platform", "t:1"), ("c", "Quiet Orbit", "t:2")].enumerated() {
                context.insert(CachedChannel(
                    streamID: id, name: name, groupTitle: id == "a" ? aGroup : Self.group, kind: channelKind, sourceID: sourceID,
                    importOrder: index, generation: generation, titleKey: key
                ))
            }
        } else {
            for (index, (key, name, title)) in Self.directoryRows.enumerated() {
                context.insert(CachedSeries(
                    sourceID: sourceID, groupTitle: Self.group, seriesKey: key, displayTitle: name,
                    importOrder: index, generation: generation, titleKey: title
                ))
            }
        }
        for (index, id) in stars.enumerated() {
            let row = favorite(id, at: Double(100 + index))
            if stampedStars, !isStreamForm { row.titleKey = Self.directoryRows.first { $0.0 == id }?.2 }
            context.insert(row)
        }
        for (id, key) in gone {
            let row = favorite(id, at: 50)
            row.titleKey = key
            context.insert(row)
        }
        try context.save()
    }

    func favorite(_ id: String, at seconds: Double) -> FavoriteChannel {
        let row = isStreamForm
            ? FavoriteChannel(channelStreamID: id, sourceID: sourceID, kind: channelKind)
            : FavoriteChannel(channelStreamID: "", sourceID: sourceID, kind: .series, seriesKey: id, seriesGroupTitle: Self.group)
        row.addedAt = Date(timeIntervalSince1970: seconds)
        return row
    }

    /// Die Haken halten die Bühne **schwach**: Die statische Tabelle hält sonst jede Bühne über ihre Closures fest.
    private func installHooks() {
        var hooks = GridTitleFavoritesProbe.Hooks()
        hooks.started = { [weak self] in self?.started.append($0); self?.continuation.yield() }
        hooks.ran = { [weak self] in self?.ran.append($0); self?.continuation.yield() }
        hooks.shown = { [weak self] in self?.shown = $0; self?.shownCount += 1; self?.continuation.yield() }
        hooks.built = { [weak self] in self?.builtWidth = $0; self?.continuation.yield() }
        hooks.menu = { [weak self] in self?.menu = $0; self?.continuation.yield() }
        hooks.taps = { [weak self] in self?.taps = $0; self?.continuation.yield() }
        hooks.menuDone = { [weak self] in self?.menuOutcomes.append($0); self?.continuation.yield() }
        hooks.menuStateRejected = { [weak self] stage, fields in
            self?.stateRejections.append("\(stage.rawValue): \(fields.joined(separator: ", "))")
        }
        hooks.visitEnded = { [weak self] in self?.visitEnds += 1; self?.continuation.yield() }
        hooks.baseRead = { [weak self] in
            guard let self else { return }
            baseReads += 1
            continuation.yield()
            if holdBaseFlag { await withCheckedContinuation { baseWaiters.append($0) } }
        }
        hooks.deckRead = { [weak self] card in
            guard let self else { return nil }
            deckStarts += 1
            continuation.yield()
            if holdDecksFlag { await withCheckedContinuation { heldDecks.append($0) } }
            return await deckScript?(card)
        }
        hooks.fetched = { [weak self] in self?.fetches += 1 }
        hooks.writeGate = { [weak self] in self?.writeGate ?? TitleGroupingReleaseGate.Snapshot(isOpen: false, generation: 0) }
        // Hält die Lesung des nächsten Abrufs an, bis `release()` kommt, und lässt sie dann mit einem Fehler enden.
        hooks.groupRead = { [weak self] _ in
            guard let self, holdRead else { return nil }
            holdRead = false
            await withCheckedContinuation { holdContinuation = $0 }
            throw Failure()
        }
        hooks.markRead = { [weak self] context, ids in
            if let self, markScript.count > 1 { return try markScript.removeFirst()() }
            if let only = self?.markScript.first { return try only() }
            return try TitleListHiddenMark.read(in: context, sourceIDs: ids)
        }
        GridTitleFavoritesProbe.hooks[sourceID] = hooks
    }

    // MARK: Warten und Eingriffe

    enum Receipt: Equatable { case adopted, basis, retry, discarded }
    /// Die Ausgänge der Läufe in der Reihenfolge ihrer Quittungen.
    var receipts: [Receipt] {
        ran.map { finished in
            switch finished.outcome {
            case .adopted: .adopted
            case .basis: .basis
            case .retry: .retry
            case .discarded: .discarded
            }
        }
    }

    func waitRan(_ count: Int) async { while ran.count < count, !expired { for await _ in events { break } } }
    func waitStarted(_ count: Int) async { while started.count < count, !expired { for await _ in events { break } } }
    func waitShown(_ condition: ([String: Bool]) -> Bool) async { while !condition(shown), !expired { for await _ in events { break } } }

    func waitMenu(_ count: Int) async { while menuOutcomes.count < count, !expired { for await _ in events { break } } }
    func waitDeckStarts(_ count: Int) async { while deckStarts < count, !expired { for await _ in events { break } } }

    /// Hält jede Deck-Lesung eines Menü-Tipps an, bis `releaseDecks()` kommt (danach liest sie echt oder nach `deckScript`).
    func holdDecks() { holdDecksFlag = true }
    func releaseDecks() {
        holdDecksFlag = false
        let waiting = heldDecks
        heldDecks = []
        waiting.forEach { $0.resume() }
    }

    private var arrivals = 0

    /// Beide Runden müssen vor dem ersten Schreiben am Repository sein. Sonst kann der jüngere Tipp
    /// schon schreiben und der ältere scheitert bereits an der frischen Menüentscheidung.
    func doubleTap(_ id: String) async throws {
        let action = try action(of: id)
        arrivals = 0
        var probe = FavoriteRepository.TitleFavoriteProbe()
        probe.beforeGate = { [weak self] in
            Task { @MainActor in
                self?.arrivals += 1
                self?.continuation.yield()
            }
        }
        try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: .syncedUserData) {
            holdDecks()
            FavoriteRepository.TitleFavoriteProbe.$current.withValue(probe) {
                fire(action)
                fire(action)
            }
            await waitDeckStarts(2)
            releaseDecks()
            while arrivals < 2, !expired { for await _ in events { break } }
        }
        await waitMenu(2)
    }

    /// Tippt den Menüknopf der Karte, **innerhalb** des Schreib-Tors der Prüfnaht (der Task des Tipps erbt die Öffnung).
    func tap(_ id: String) throws { fire(try action(of: id)) }

    /// Die Menüaktion der Karte, **wie der letzte Aufbau sie hielt** (eine gemerkte Aktion bleibt, auch wenn später neu gebaut wird).
    func action(of id: String) throws -> @MainActor () -> Void {
        let tap = try #require(taps[id], "Keine Menüaktion für \(id)")
        try #require(tap.isTitleWide, "Die Menüaktion von \(id) ist der Basisweg")
        return tap.action
    }

    /// Die Menüaktion der Karte im Basisweg oder Titelweg, wie der letzte Aufbau sie hielt (ohne Auskunft über den Weg).
    func rawAction(of id: String) throws -> @MainActor () -> Void { try #require(taps[id], "Keine Menüaktion für \(id)").action }

    /// Wartet, bis der letzte Aufbau für die Karte einen **Besuch** trägt (das Raster ist sichtbar und hat sich neu gebaut).
    func waitVisit(_ id: String, differentFrom old: Int? = nil) async {
        while taps[id]?.visit == nil || taps[id]?.visit == old, !expired { for await _ in events { break } }
    }

    /// Das Raster **verlässt den Bildschirm** (Quellen-, Tab- oder Stackwechsel): Die Ansicht verschwindet, `onDisappear` läuft.
    func leave() async {
        let before = visitEnds
        window.rootViewController = UIViewController()
        host = nil
        while visitEnds == before, !expired { for await _ in events { break } }
    }

    private(set) var visitEnds = 0

    /// Das Raster verschwindet und kommt zurück (ein neuer Besuch). Der Rückweg beginnt erst mit der Quittung des Verschwindens
    /// (`onDisappear`, wie in `leave()`); feste Yield-Schleifen ließen den Tausch zu, bevor SwiftUI das Verschwinden verarbeitet hatte,
    /// und dann gab es nie einen neuen Besuch.
    func reappear() async {
        let controller = host
        let before = visitEnds
        window.rootViewController = UIViewController()
        while visitEnds == before, !expired { for await _ in events { break } }
        window.rootViewController = controller
    }

    /// Hält den Basisweg-Tipp nach der Lesung der eigenen Zeile an, bis `releaseBase()` kommt.
    private var baseWaiters: [CheckedContinuation<Void, Never>] = []
    private var holdBaseFlag = false
    private(set) var baseReads = 0
    func holdBase() { holdBaseFlag = true }
    func releaseBase() {
        holdBaseFlag = false
        let waiting = baseWaiters
        baseWaiters = []
        waiting.forEach { $0.resume() }
    }
    func waitBaseReads(_ count: Int) async { while baseReads < count, !expired { for await _ in events { break } } }

    /// Wartet, bis der letzte Aufbau für die Karte den **Titelweg** hält (nach der Übernahme einer Lesung), nie auf den Basisweg davor.
    func waitTitleWide(_ id: String) async { while taps[id]?.isTitleWide != true, !expired { for await _ in events { break } } }

    func fire(_ action: @MainActor () -> Void) {
        TitleGroupingReleaseGate.$testOverride.withValue(true) { action() }
    }

    /// Die Favoriten (Stream-Kennung bzw. Serienschlüssel) frisch aus dem Speicher.
    func favoriteIDs() throws -> [String] {
        try container.mainContext.fetch(FetchDescriptor<FavoriteChannel>())
            .map { isStreamForm ? $0.channelStreamID : ($0.seriesKey ?? "") }.sorted()
    }

    /// Sperrt die Kategorie über den echten Weg des Modells (Sitzung öffnen, sperren, Sitzung schließen).
    func lockGroup(_ title: String) async throws {
        let pin = try #require(ParentalPIN("1234"))
        #expect(await parental.verify(pin) == .verified)
        #expect(await parental.closeLock(group: HiddenGroupKey(sourceID: sourceID, kind: channelKind, groupTitle: title), isRecognized: false))
        parental.relock()
    }

    /// Sperre A→B→A: Danach ist der Sperrstand wieder derselbe, der Sperrzähler aber ein anderer.
    func lockRoundTrip() async throws {
        let epochA = parental.lockEpoch
        parental.relock()
        _ = await parental.verify(try #require(ParentalPIN("1234")))
        try #require(parental.lockEpoch == epochA, "Voraussetzung: der Sperrstand ist wieder A")
    }

    /// Speichert den Hauptkontext; mit `failNextSave` scheitert dieser Aufruf einmal.
    func save() throws {
        if failNextSave {
            failNextSave = false
            throw Failure()
        }
        try container.mainContext.save()
    }

    /// Wartet, bis ein Lauf (irgendeiner, auch nach einem verworfenen Zwischenlauf) **unter der Sperr-Revision** `revision` übernommen hat (Quittung `.adopted`, Schlüssel der Kennungen).
    func waitAdopted(underRevision revision: Int) async {
        func matches() -> Bool {
            ran.contains { finished in
                guard case .adopted(_, let cards) = finished.outcome else { return false }
                return cards.key.basis.trigger?.lockRevision == revision
            }
        }
        while !matches(), !expired { for await _ in events { break } }
    }

    /// Ein Speicherimpuls auf `HiddenGroup` (der Lauscher des Rasters zählt ihn als Ausblendungs-Tick).
    func feedHiddenTick() { tickContinuation.yield() }

    /// Hält den nächsten Abruf an, bis `release()` kommt; er endet dann mit einem Fehler.
    func holdNextRead() { holdRead = true }
    /// Gibt die wartende Lesung frei **und nimmt einen noch nicht ausgelösten Halt zurück**: Der Halt greift höchstens einmal und nie auf einen
    /// Abruf nach dem Aufruf (sonst bliebe ein späterer Abruf ohne Freigabe stehen).
    func release() {
        holdRead = false
        holdContinuation?.resume()
        holdContinuation = nil
    }

    /// Ein Neuzeichnen ohne Wechsel eines Wertes im Auslöser (die Fensterbreite ändert nur `@State` der Seite).
    func redraw() async {
        let target = window.frame.width + 1
        window.frame = CGRect(x: 0, y: 0, width: target, height: window.frame.height)
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        // Die Quittung ist ein Rasteraufbau mit der tatsächlich gesetzten neuen Breite; ein Aufbau mit der alten Breite gibt nicht frei.
        while builtWidth != target, !expired { for await _ in events { break } }
    }

    /// Der synchrone Ausstieg, den **jeder** Weg nimmt (auch ein Wurf mitten im Test): Notbremse aus, Prüfnaht weg, eine wartende Lesung
    /// frei. Danach rufen keine Haken mehr in die Bühne, und kein Folgetest erbt einen Zeitgeber.
    private func detach() {
        guard !detached else { return }
        detached = true
        brake?.cancel()
        GridTitleFavoritesProbe.hooks[sourceID] = nil
        release()
        releaseDecks()
        releaseBase()
        deckScript = nil
        tickContinuation.finish()
    }

    /// Stellt die Voreinstellungen wieder her (einmal).
    private func restoreSettings() {
        guard !settingsRestored else { return }
        settingsRestored = true
        TitleGroupingReadGate.setDebugOverride(readBefore)
        if let switchBefore { TitleGroupingUserSetting.setEnabled(switchBefore) } else {
            TitleGroupingUserSetting.reset()
        }
        if let sortBefore { UserDefaults.standard.set(sortBefore, forKey: sortKey) } else { UserDefaults.standard.removeObject(forKey: sortKey) }
    }

    /// Für `defer`: Bricht ein Test vorzeitig ab, bleibt der Container gehalten, statt unter dem Fenster freigegeben zu werden; Haken, Zeitgeber
    /// und Voreinstellungen werden trotzdem sofort zurückgenommen.
    func abandonIfOpen() {
        detach()
        host = nil
        HostedWindowTeardown.abandonIfOpen(window, retaining: [container])
        restoreSettings()
    }

    /// Das Ende jedes Tests: Fenster abbauen (`HostedWindowTeardown`), Prüfnaht und Voreinstellungen zurücksetzen.
    func close() async {
        detach()
        // Der eigene Halter des Controllers fällt zuerst weg, sonst bliebe der Hosting-Baum stehen.
        host = nil
        await HostedWindowTeardown.close(window, retaining: [container])
        restoreSettings()
    }
}
#endif

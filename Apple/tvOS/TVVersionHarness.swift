#if DEBUG
import IPTVDesignSystem
import IPTVModels
import IPTVProviders
import IPTVSync
import IPTVTopShelf
import SwiftData
import SwiftUI
import notify

/// Ein Gerätecode ist gesetzt, die Abfrage selbst gibt es nicht (Prüfstand mit Sperren): Die PIN lässt sich einrichten.
private struct TVVersionAuthenticator: DeviceOwnerAuthenticating {
    func isDevicePasscodeSet() async -> Bool { true }
    func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
}

/// Der Prüfstand des Fassungsknopfs (B-908 P4d-2): Beschreibung, Fälle und Steuerung stehen in `TVVersionFixture`. Die Seiten entstehen
/// **ohne** eigene Betriebsart (`visit:`): Es gilt die Vorgabe der Hülle — Lese-Tor (Startargument `-debugTitleGroupingReadGate YES`),
/// Nutzerschalter (ab Werk an) und die Plattform-Naht (ab Werk an). So belegt jeder Lauf auch das Freischalten auf dem Apple TV.
struct TVVersionHarness: View {
    let fixture: TVVersionFixture.Case
    @State private var container: ModelContainer?
    @State private var source: SourceSnapshot
    @State private var data: TVVersionFixtureData
    @State private var world = TVVersionFixtureWorld()
    @State private var tab = TVVersionFixture.requestedCase() == .weiterschauen ? 0 : 1
    @State private var path = [1]
    @State private var parental: ParentalControlModel
    @State private var router = AppRouter()
    @State private var moviesProbe: DetailVersionProbe
    @State private var seriesProbe: SeriesVersionProbe
    @State private var directoryProbe: M3UVersionProbe
    @State private var deckState = "gültig"
    @State private var isReady: Bool
    /// Der echte Player (nur in den Fehlerfällen B-908 P4e-2): Er braucht diese beiden Umgebungsobjekte.
    @State private var pipHolder = PiPPlaybackHolder()
    @State private var engineFactory = AppPlaybackEngineFactory()
    @State private var lastPlay = "keiner"
    @State private var starts = 0
    @State private var staleTap = "nicht ausgeführt"
    /// B-908 P4e-2: die Reihenfolge der Rückrufe des echten Covers, für den UI-Test.
    @State private var closeOrder = "keine"

    init(fixture: TVVersionFixture.Case) {
        self.fixture = fixture
        let made = try? ModelContainerFactory.makeInMemoryContainer()
        let kind: SourceKind = fixture.isXtream ? .xtream : .m3uURL
        let row = Source(kind: kind, displayName: "Prüfstand Fassung")
        made?.mainContext.insert(row)
        if let made { Self.seedFixtureCatalog(fixture, in: made, source: row) }
        try? made?.mainContext.save()
        let recording = DetailVersionProbe()
        recording.recordsOnly = !fixture.usesRealPlayback
        let series = SeriesVersionProbe()
        series.recordsOnly = !fixture.usesRealPlayback
        let directory = M3UVersionProbe()
        directory.recordsOnly = true
        if TVVersionFixture.opensTitleStar() {
            // D9: nur die Auswahl des Sterns; Repository und Trichter prüfen weiter das echte Gate.
            recording.titleStarGate = { true }
            series.favorite.titleStarGate = { true }
            directory.favorite.titleStarGate = { true }
        }
        let locks = TVVersionFixture.usesLocks()
        if TVVersionFixture.usesEpisodeStand() {
            // UT3: fester Leser des Folgenstands; er folgt dem Deck und der Sperre der anderen Fassung (die Welt wird geteilt).
            let shared = TVVersionFixtureWorld()
            _world = State(initialValue: shared)
            directory.stand.reader = Self.episodeStandReader(world: shared, otherID: "kaltenbach-en")
            series.stand.reader = Self.episodeStandReader(world: shared, otherID: "serie-b")
        }
        _parental = State(initialValue: ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: TVVersionAuthenticator(), isOffered: locks
        ))
        _isReady = State(initialValue: !locks)
        _moviesProbe = State(initialValue: recording)
        _seriesProbe = State(initialValue: series)
        _directoryProbe = State(initialValue: directory)
        _container = State(initialValue: made)
        _data = State(initialValue: TVVersionFixtureData(fixture: fixture, sourceID: row.id))
        _source = State(initialValue: SourceSnapshot(
            id: row.id, kind: kind, displayName: row.displayName, credentialRef: nil, createdAt: Date()
        ))
    }

    var body: some View {
        if let container, isReady {
            TabView(selection: $tab) {
                Tab("Start", systemImage: "house.fill", value: 0) { startTab(container) }
                Tab(fixture.isFilm ? "Film" : "Serie", systemImage: fixture.isFilm ? "film" : "tv", value: 1) { stack }
            }
            .environment(parental)
            .environment(pipHolder)
            .environment(engineFactory)
            .environment(router)
            .environment(SourceSwitchCoordinator.shared)
            .environment(\.parentalGateResolveOverride, gateOverride)
            .environment(ArtworkLoaderProvider(container: container))
            .environment(DetailMetadataStore())
            .modelContainer(container)
            .overlay(alignment: .topLeading) { marker("Deck: \(deckState)") }
            .overlay(alignment: .topTrailing) { marker("Wiedergabe: \(lastPlay)") }
            .overlay(alignment: .bottomLeading) { marker("Starts: \(starts)") }
            .overlay(alignment: .bottomTrailing) { marker("Alter Tipp: \(staleTap)") }
            .overlay(alignment: .top) { marker("Reihenfolge: \(closeOrder)") }
            .overlay(alignment: .center) { marker("Link: \(router.pendingTopShelfLink == nil ? "verbraucht" : "wartet")") }
            .task { await observeControls() }
            .task { await refreshMarkers() }
            .task { openTopShelfLinkIfNeeded() }
            .task { if TVVersionFixture.seedsOtherFavorite() { setOtherVersionFavorite(true) } }
        } else if container != nil {
            Color.clear.task { await prepareLocks() }
        }
    }

    @ViewBuilder
    private var stack: some View {
        if fixture.opensViaTopShelf {
            // Der echte Home-Stack-Weg: Der Link kommt über den Router, der Modifier löst Quelle und Katalogzeile auf und baut die Seite.
            NavigationStack { Color.clear.topShelfLinkNavigation() }
        } else {
            NavigationStack(path: $path) {
                Color.clear.navigationDestination(for: Int.self) { _ in page }
            }
        }
    }

    private func marker(_ text: String) -> some View {
        // raster-ausnahme: unsichtbares Prüfelement des DEBUG-Prüfstands, kein Layoutmaß
        Color.clear.frame(width: 1, height: 1).accessibilityElement().accessibilityLabel(Text(verbatim: text))
    }

    // MARK: Sperren (Modell mit PIN) und Seiten-Tor

    /// Die Zielprüfung des Seiten-Tors (nur mit Sperren): gesperrt ist, was die Welt sperrt — das Modell sorgt dafür, dass das Tor
    /// überhaupt prüft (Sitzung gesperrt, Sperrliste greift).
    private var gateOverride: ParentalGateResolveOverride? {
        guard TVVersionFixture.usesLocks() else { return nil }
        let world = world
        return ParentalGateResolveOverride { target, _, _ in
            if case .channel(let key) = target, world.isLocked(key.streamID) { return .locked }
            if case .group = target, world.isLocked("gruppe") { return .locked }
            return .allowed
        }
    }

    private func prepareLocks() async {
        await parental.load()
        if let pin = ParentalPIN("1234"), await parental.beginNewPIN(pin, purpose: .setUp) == .ready {
            _ = await parental.confirmNewPIN(pin)
        }
        isReady = true
    }

    // MARK: Steuerung

    private func perform(_ action: TVVersionFixture.Action) {
        switch action {
        case .devalue, .catalogReplaced:
            world.setDeckAvailable(false)
            parental.noteCatalogChanged()
            deckState = "entwertet"
        case .restore:
            world.setDeckAvailable(true)
            parental.noteCatalogChanged()
            deckState = "gültig"
        case .lockOther:
            lock(entry: false)
        case .lockCurrent:
            lock(entry: true)
        case .gateClosed:
            Self.setVolatile(TitleGroupingReadGate.debugKey, "NO")
            deckState = "Tor zu"
        case .gateOpen:
            Self.setVolatile(TitleGroupingReadGate.debugKey, "YES")
            deckState = "Tor offen"
        case .openSecondLink:
            openSecondLinkAndTapStale()
        case .favoriteOn, .favoriteOff:
            setOtherVersionFavorite(action == .favoriteOn)
        case .goneOn, .goneOff:
            setGoneFavorite(action == .goneOn)
        }
    }

    /// Sperrt den Einstieg (die gezeigte Fassung) oder die andere Fassung und sperrt die Sitzung, damit die Sperrliste greift.
    private func lock(entry: Bool) {
        let ids = fixture.isFilm ? data.filmIDs : (fixture.isXtream ? data.seriesIDs : data.directoryKeys)
        world.lockID(entry ? ids[0] : ids[1])
        parental.relock()
        parental.noteCatalogChanged()
        deckState = entry ? "Einstieg gesperrt" : "andere Fassung gesperrt"
    }

    /// Ein Wert in der Argument-Domäne (wie ein Startargument): überstimmt die gespeicherten Werte, ohne etwas zu hinterlassen.
    private static func setVolatile(_ key: String, _ value: String) {
        var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments[key] = value
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }

    private func observeControls() async {
        var tokens: [Int32] = []
        for action in TVVersionFixture.Action.allCases {
            var token: Int32 = 0
            notify_register_dispatch(TVVersionFixture.notificationPrefix + action.rawValue, &token, .main) { _ in
                MainActor.assumeIsolated { perform(action) }
            }
            tokens.append(token)
        }
        if let delay = TVVersionFixture.devalueDelay() {
            try? await Task.sleep(for: .seconds(delay))
            perform(TVVersionFixture.scheduledAction())
        }
        // Die Mitteilungen gelten, solange der Prüfstand läuft.
        try? await Task.sleep(for: .seconds(86_400))
        tokens.forEach { notify_cancel($0) }
    }

    /// Übernimmt, was die Prüfnaht des Films festgehalten hat: der jüngste Start und ihre Zahl.
    private func refreshMarkers() async {
        while !Task.isCancelled {
            // N6 (B-908 P5d-3b): Die Marken „Wiedergabe“ und „Starts“ kommen aus der **aktiven** Probe der Seite, nicht aus der des Films.
            let started = activeStarts()
            starts = started.count
            let order = moviesProbe.otherVersion.callbackOrder + seriesProbe.otherVersion.callbackOrder
            closeOrder = order.isEmpty ? "keine" : order.joined(separator: ">")
            if let last = started.last { lastPlay = last }
            try? await Task.sleep(for: .milliseconds(150))
        }
    }

    // MARK: Top Shelf (UF14)

    /// Zwei Zeilen im Katalog (der erste und der zweite Titel), wie nach einem Import: Die Generation der Art ist gesetzt, die Zeilen tragen sie.
    static func seedCatalog(in container: ModelContainer, source: Source, kind: ChannelKind) {
        let generation = UUID()
        let meta = CachedSourceMeta(sourceID: source.id, lastRefreshedAt: Date())
        meta.setActiveChannelGeneration(generation, for: kind)
        container.mainContext.insert(meta)
        let rows = kind == .vod
            ? [("film-0", TVVersionFixtureData.filmTitle, "DE | Filme 4K"), ("film-c", TVVersionFixtureData.secondFilmTitle, "FR | Filme HD")]
            : [("serie-a", TVVersionFixtureData.serieTitle, "DE | Serien 4K"), ("serie-c", TVVersionFixtureData.secondSeriesTitle, "FR | Serien HD")]
        for (streamID, name, group) in rows {
            container.mainContext.insert(CachedChannel(
                streamID: streamID, name: name, groupTitle: group, streamURL: "", kind: kind, sourceID: source.id, generation: generation
            ))
        }
    }

    /// Öffnet den Link über den **echten** Weg: URL → `TopShelfDeepLink` → `AppRouter.openTopShelfLink`. Den Rest macht
    /// `TopShelfLinkNavigationModifier` (Quelle, Katalogsuche, `destination(for:)`, Hülle der Serienseite).
    private func openTopShelfLinkIfNeeded() {
        guard fixture.opensViaTopShelf else { return }
        // Die aktive Quelle gehört dem **gehaltenen** Zustand: `init` läuft bei jeder Neuanlage des Prüfstands und legte jedes Mal eine neue Quelle an
        // (die gehaltene stammt aus dem ersten `init`); ein Wert aus `init` zeigte später auf eine verworfene Quelle.
        Self.setVolatile(ActiveSourceStore.defaultsKey, source.id.uuidString)
        let data = data
        let world = world
        let probe = seriesProbe
        if fixture.isFilm {
            TopShelfDebugSeams.movieEntry = { snapshot, source in filmEntry(snapshot: snapshot, source: source) }
            openTopShelfLink(streamID: "film-0")
            return
        }
        TopShelfDebugSeams.seriesEntry = { snapshot, source in
            SeriesDetailEntry(
                snapshot: snapshot, source: source,
                readDeck: { _, entry, _, _ in data.seriesDeck(entry: entry, world: world) },
                makeTMDBAccess: { nil },
                loading: SeriesDetailLoading(
                    loadSeries: { id, _, _ in SeriesInfoLoadResult(info: data.seriesInfo(for: id), storedAt: nil) },
                    readProgress: { _, _, _ in [:] }
                ),
                probe: probe
            )
        }
        openTopShelfLink(streamID: "serie-a")
    }

    private func openTopShelfLink(streamID: String) {
        let link = TopShelfDeepLink(kind: fixture.isFilm ? .vod : .series, sourceID: source.id, streamID: streamID)
        guard let url = link?.url, let parsed = TopShelfDeepLink(url: url) else { return }
        router.openTopShelfLink(parsed)
    }

    /// UF14: Bei offener Auswahl öffnet ein zweiter Link über denselben Weg einen anderen Serientitel. Danach löst der Prüfstand einen Tipp aus dem **alten**
    /// Menü aus (der Weg seiner Darstellung, wie ein veraltetes Menü); er darf nichts bewirken.
    private func openSecondLinkAndTapStale() {
        guard fixture.opensViaTopShelf else { return }
        let second = fixture.isFilm ? TVVersionFixtureData.secondFilmIDs : TVVersionFixtureData.secondSeriesIDs
        let stale = fixture.isFilm
            ? moviesProbe.frames.last { $0.presentation != nil }.map { ($0.presentation, $0.choose) }
            : seriesProbe.frames.last { $0.presentation != nil }.map { ($0.presentation, $0.choose) }
        openTopShelfLink(streamID: second[0])
        Task { @MainActor in
            // Erst nach **bestätigtem Zielwechsel**: Die Prüfnaht der neuen Seite meldet eine Darstellung mit den Fassungen des zweiten Titels. Vorher keine Zeitschätzung.
            let deadline = Date().addingTimeInterval(60)
            while Date() < deadline {
                let options = fixture.isFilm ? moviesProbe.frames.last?.presentation?.options : seriesProbe.frames.last?.presentation?.options
                if options?.contains(where: { second.contains($0.id) }) == true { break }
                try? await Task.sleep(for: .milliseconds(200))
            }
            try? await Task.sleep(for: .seconds(1))
            guard let stale, let presentation = stale.0, let other = presentation.options.first(where: { !$0.isSelected }) else {
                staleTap = "kein altes Menü"
                return
            }
            stale.1(DetailVersionChoice(streamID: other.id, token: presentation.token))
            staleTap = "ausgeführt"
        }
    }
}

/// Die echten Seiten über ihre Hüllen (Film, Xtream-Serie, M3U-Serie) mit netzfreien Lesern.
extension TVVersionHarness {
    /// UT7b (B-908 P6-7b-2, 7b-3): Ein echter Katalog mit der **einen** Fassung des Falls (Generation und Kennung des Decks), damit der
    /// echte Leser der entfernten Anker lesen kann: Film `film-0` (Art `vod`), Xtream-Serie `serie-a` (Art `series`) oder die
    /// Verzeichniszeile `kaltenbach-de` samt Ableitungsstempel (M3U).
    static func seedGoneCatalog(_ fixture: TVVersionFixture.Case, in container: ModelContainer, source: Source) {
        let context = container.mainContext
        let generation = TVVersionFixtureData.goneGeneration
        let meta = CachedSourceMeta(sourceID: source.id, lastRefreshedAt: Date())
        let kind: ChannelKind = fixture == .filmEntfernt ? .vod : .series
        meta.setActiveChannelGeneration(generation, for: kind)
        if fixture == .m3uEntfernt {
            meta.seriesDirectoryTitleKeyVersion = TitleIdentity.ruleVersion
            context.insert(CachedSeriesDerivation(sourceID: source.id, version: TVVersionFixtureData.seriesDerivationVersion))
            context.insert(CachedSeries(
                sourceID: source.id, groupTitle: "DE | Serien 4K", seriesKey: "kaltenbach-de", displayTitle: TVVersionFixtureData.serieTitle,
                importOrder: 0, generation: generation, titleKey: TVVersionFixtureData.directoryTitleKey
            ))
        } else {
            meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: kind)
            let isFilm = fixture == .filmEntfernt
            context.insert(CachedChannel(
                streamID: isFilm ? "film-0" : "serie-a", name: isFilm ? TVVersionFixtureData.filmTitle : TVVersionFixtureData.serieTitle,
                groupTitle: isFilm ? "DE | Filme 4K" : "DE | Serien 4K", streamURL: "", kind: kind, sourceID: source.id,
                generation: generation, titleKey: TVVersionFixtureData.titleKey
            ))
        }
        context.insert(meta)
    }

    /// UT7b: Legt einen Favoriten auf einer **entfernten** Fassung an (Anker ohne Katalogzeile, Kennung des Titels über die
    /// DEBUG-Prüfnaht des Pakets gesetzt) oder räumt ihn weg. Die Form des Ankers folgt dem Fall (Stream-Kennung oder Verzeichnis).
    func setGoneFavorite(_ on: Bool) {
        guard let context = container?.mainContext else { return }
        let existing = (try? context.fetch(FetchDescriptor<FavoriteChannel>())) ?? []
        existing.forEach { context.delete($0) }
        if on {
            let row: FavoriteChannel
            if fixture == .m3uEntfernt {
                row = FavoriteChannel(
                    channelStreamID: "", sourceID: source.id, kind: .series, seriesKey: TVVersionFixtureData.goneAnchor,
                    seriesGroupTitle: "DE | Serien 4K"
                )
                row.debugSeedTitleKey(TVVersionFixtureData.directoryTitleKey)
            } else {
                row = FavoriteChannel(
                    channelStreamID: TVVersionFixtureData.goneAnchor, sourceID: source.id, kind: fixture == .filmEntfernt ? .vod : .series
                )
                row.debugSeedTitleKey(TVVersionFixtureData.titleKey)
            }
            context.insert(row)
        }
        try? context.save()
    }

    /// UT4-W: die echte Startseite (Weiterschauen-Reihe) mit der Umgebung der App; sonst leer.
    @ViewBuilder
    func startTab(_ container: ModelContainer) -> some View {
        if fixture == .weiterschauen {
            NavigationStack { HomeContent(activeSourceID: source.id, sceneID: UUID()) }
                .environment(ImportFlowController())
                .environment(HeroSessionSeedStore(seed: 7))
                .environment(TrendingRailStore(container: container))
        } else {
            Color.clear
        }
    }

    /// UT3: Der feste Leser des Folgenstands — folgt dem Deck und der Sperre der anderen Fassung.
    static func episodeStandReader(world shared: TVVersionFixtureWorld, otherID: String) -> EpisodeStandReaders.Read {
        { _, _, _, _, _, _ in
            guard shared.deckAvailable, !shared.isLocked(otherID) else { return .own }
            let now = Date()
            return TitleEpisodeStandReading(foreign: [
                EpisodeNumbering(season: 1, episode: 1)!: TitleEpisodeStand(
                    streamID: "\(otherID)-1-1", positionSeconds: 0, durationSeconds: 1_800, updatedAt: now, finished: true
                ),
                EpisodeNumbering(season: 1, episode: 2)!: TitleEpisodeStand(
                    streamID: "\(otherID)-1-2", positionSeconds: 900, durationSeconds: 1_800, updatedAt: now, finished: false
                )
            ])
        }
    }

    /// Die Starts der aktiven Seite als Texte: Film „von vorn“ oder „automatisch“ (mit Titelstand), Serie „Folgenkennung, Startart“.
    func activeStarts() -> [String] {
        func policy(_ value: PlaybackResumePolicy) -> String { value == .fromStart ? "von vorn" : "automatisch" }
        if fixture.isFilm {
            return moviesProbe.opened.map { policy($0.policy) + ($0.titleResume ? " mit Titelstand" : "") }
        }
        if fixture.isXtream { return seriesProbe.opened.map { "\($0.streamID), \(policy($0.policy))" } }
        return directoryProbe.opened.map { "\($0.streamID), \(policy($0.policy))" }
    }

    /// B-908 P5b-3c: Legt eine Favoritenzeile auf der zweiten Fassung an (der Titel-Stern füllt sich) oder räumt alle Zeilen weg.
    func setOtherVersionFavorite(_ on: Bool) {
        guard let context = container?.mainContext else { return }
        let existing = (try? context.fetch(FetchDescriptor<FavoriteChannel>())) ?? []
        existing.forEach { context.delete($0) }
        if on {
            if fixture.isFilm {
                context.insert(FavoriteChannel(channelStreamID: "film-1", sourceID: source.id, kind: .vod))
            } else if fixture.isXtream {
                context.insert(FavoriteChannel(channelStreamID: "serie-b", sourceID: source.id, kind: .series))
            } else {
                let row = data.directoryRow("kaltenbach-en")
                context.insert(FavoriteChannel(
                    channelStreamID: "", sourceID: source.id, kind: .series, seriesKey: row.seriesKey, seriesGroupTitle: row.groupTitle
                ))
            }
        }
        try? context.save()
    }

    /// UT4-F: Katalog mit Stempel und Gruppen („Filme 4K“, „Filme HD“), der Titel in zwei Fassungen und eine Einzelkarte, dazu die
    /// drei Favoriten mit festen Zeitpunkten. Erfundene Werte, ohne Netz.
    /// Der Katalog des Falls: Top-Shelf-Fälle (zwei Titel) und der Favoriten-Tab (UT4-F).
    static func seedFixtureCatalog(_ fixture: TVVersionFixture.Case, in container: ModelContainer, source: Source) {
        if fixture.opensViaTopShelf { seedCatalog(in: container, source: source, kind: fixture.isFilm ? .vod : .series) }
        if fixture == .filmEntfernt || fixture == .serieEntfernt || fixture == .m3uEntfernt {
            seedGoneCatalog(fixture, in: container, source: source)
        }
        if fixture == .favoriten { seedFavorites(in: container, source: source) }
        if fixture == .raster { seedRaster(in: container, source: source) }
        if fixture == .weiterschauen { seedFavorites(in: container, source: source, withFavorites: false) }
    }

    static func seedFavorites(in container: ModelContainer, source: Source, withFavorites: Bool = true) {
        let generation = UUID()
        let context = container.mainContext
        let meta = CachedSourceMeta(sourceID: source.id, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .vod)
        context.insert(meta)
        var rows = [
            ("film-0", TVVersionFixtureData.filmTitle, "DE | Filme 4K", TVVersionFixtureData.titleKey, 100.0),
            ("film-1", TVVersionFixtureData.filmTitle, "EN | Filme HD", TVVersionFixtureData.titleKey, 200.0),
            ("film-c", TVVersionFixtureData.favoritesSingleTitle, "FR | Filme HD", "t:fixture-einzel", 300.0)
        ]
        if withFavorites, ProcessInfo.processInfo.arguments.contains("-UITestTVFavoriteRows") {
            for number in 3...9 {
                rows.append(("row-\(number)", "Poster \(number)", "Reihe \(number)", "t:row-\(number)", Double(100 - number)))
            }
        }
        for group in Set(rows.map { $0.2 }) {
            context.insert(CachedChannelGroup(
                sourceID: source.id, kind: .vod, groupTitle: group, channelCount: 1, generation: generation
            ))
        }
        for (index, (streamID, name, group, key, stamp)) in rows.enumerated() {
            context.insert(CachedChannel(
                streamID: streamID, name: name, groupTitle: group, streamURL: "", kind: .vod, sourceID: source.id,
                importOrder: index, generation: generation, titleKey: key
            ))
            if withFavorites {
                let favorite = FavoriteChannel(channelStreamID: streamID, sourceID: source.id, kind: .vod)
                favorite.addedAt = Date(timeIntervalSince1970: stamp)
                context.insert(favorite)
            } else {
                // UT4-W: Der Stand je Fassung (jüngster zuerst: `film-c`, `film-1`, `film-0`).
                let progress = WatchProgress(streamID: streamID, sourceID: source.id, kind: .vod, positionSeconds: 20, durationSeconds: 100)
                progress.updatedAt = Date(timeIntervalSince1970: stamp)
                context.insert(progress)
            }
        }
        if !withFavorites { seedContinueSeries(in: context, source: source, generation: generation, meta: meta) }
    }

    /// UT4-W: Die M3U-Serie „Die Nachtfähre“ in zwei Fassungen (Verzeichnis mit gleicher Kennung) mit je einer offenen Folge. Die Stände
    /// brauchen keinen Stempel: Die Identität kommt aus dem Verzeichnis. Jüngster Stand zuerst: `faehre-en`, dann `faehre-de`.
    private static func seedContinueSeries(in context: ModelContext, source: Source, generation: UUID, meta: CachedSourceMeta) {
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .series)
        meta.seriesDirectoryTitleKeyVersion = TitleIdentity.ruleVersion
        // Das Verzeichnis gilt als abgeleitet (sonst baut der App-Start es aus den Folgen neu und räumt diese Zeilen weg).
        context.insert(CachedSeriesDerivation(sourceID: source.id, version: TVVersionFixtureData.seriesDerivationVersion))
        for (index, (key, group, stamp)) in [("faehre-de", "DE | Serien", 150.0), ("faehre-en", "EN | Serien", 250.0)].enumerated() {
            context.insert(CachedChannelGroup(sourceID: source.id, kind: .series, groupTitle: group, channelCount: 1, generation: generation))
            context.insert(CachedSeries(
                sourceID: source.id, groupTitle: group, seriesKey: key, displayTitle: TVVersionFixtureData.continueSeriesTitle,
                importOrder: index, generation: generation, titleKey: "n:nachtfaehre|2020"
            ))
            context.insert(CachedChannel(
                streamID: "\(key)-1-1", name: "\(TVVersionFixtureData.continueSeriesTitle) S01E01", groupTitle: group, streamURL: "",
                kind: .series, sourceID: source.id, seriesKey: key, seasonNumber: 1, episodeNumber: 1, importOrder: index,
                generation: generation, titleKey: ""
            ))
            let progress = WatchProgress(
                streamID: "\(key)-1-1", sourceID: source.id, kind: .series, positionSeconds: 20, durationSeconds: 100,
                displayTitle: "\(TVVersionFixtureData.continueSeriesTitle) — Folge 1", episodeSeriesTitle: TVVersionFixtureData.continueSeriesTitle
            )
            progress.updatedAt = Date(timeIntervalSince1970: stamp)
            context.insert(progress)
        }
    }

    @ViewBuilder
    var page: some View {
        if fixture == .favoriten {
            FavoritesContent(kind: .vod, activeSourceID: source.id).environment(ImportFlowController())
        } else if fixture == .raster {
            CatalogGroupGridScreen(sourceID: source.id, groupTitle: TVVersionFixtureData.rasterGroup, kind: .vod, channelCount: nil)
                .environment(ImportFlowController())
        } else if fixture.isFilm {
            filmPage
        } else if fixture.isXtream {
            xtreamPage
        } else {
            directoryPage
        }
    }

    private var filmPage: some View { filmEntry(snapshot: data.filmRow("film-0"), source: source) }

    /// Die Filmseite über ihre Hülle; auch der Top-Shelf-Weg baut sie hierüber (Naht `TopShelfDebugSeams.movieEntry`).
    func filmEntry(snapshot: CachedChannelSnapshot, source: SourceSnapshot) -> MovieDetailEntry {
        let data = data
        let world = world
        let fixture = fixture
        let probe = moviesProbe
        let loading = MovieDetailLoading(readProgress: { _, _, _, _ in nil }, probe: probe)
        let readStand: DetailVersionSwitch.StandRead = { container, _, _, _ in
            // Der Titelstand kommt aus der **sperrbaren** Fassung B (`film-1`, UF7 mal UF8): 3.000 von 7.080 Sekunden, also 68 Minuten übrig. Ist B
            // gesperrt (oder das Deck entwertet), kennt der Leser den Stand nicht mehr und liefert den eigenen.
            guard fixture == .filmFremdstand, world.deckAvailable, !world.isLocked("film-1"),
                  let foreign = await TVMovieTapFixture.snapshot(
                      container: container, streamID: "film-1", sourceID: data.sourceID, position: 3_000
                  )
            else { return .own }
            return TitleStandReading(title: .foreign(foreign), ownSnapshot: nil)
        }
        return MovieDetailEntry(
            snapshot: snapshot,
            source: source,
            readDeck: { _, entry, _, _ in data.filmDeck(entry: entry, world: world) },
            readStand: readStand,
            loading: loading,
            makeTMDBAccess: { nil },
            probe: probe
        )
    }

    private var xtreamPage: some View {
        let data = data
        let world = world
        let fixture = fixture
        return SeriesDetailEntry(
            snapshot: data.seriesRow("serie-a"),
            source: source,
            preferredEpisodeStreamID: fixture == .serieWeiterschauen ? "1013" : nil,
            readDeck: { _, entry, _, _ in data.seriesDeck(entry: entry, world: world) },
            makeTMDBAccess: { nil },
            loading: SeriesDetailLoading(
                loadSeries: { id, _, _ in
                    if id == "serie-b", fixture == .serieFehlerB { throw SeriesLoadError.badResponse }
                    return SeriesInfoLoadResult(info: data.seriesInfo(for: id), storedAt: nil)
                },
                readProgress: { _, _, _ in [:] }
            ),
            probe: seriesProbe
        )
    }

    private var directoryPage: some View {
        let data = data
        let world = world
        return M3USeriesDetailEntry(
            series: data.directoryRow("kaltenbach-de"),
            source: source,
            readDeck: { _, entry, _, _, _ in data.directoryDeck(entry: entry, world: world) },
            makeTMDBAccess: { nil },
            loading: M3USeriesDetailLoading(
                loadEpisodes: { _, _, key, group in data.directoryEpisodes(key: key, group: group) },
                readProgress: { _, _, _ in [:] }
            ),
            probe: directoryProbe
        )
    }
}
#endif

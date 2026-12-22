import Foundation
import SwiftData
import Testing
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

// B-782 PR 2 — Der Datenweg des Katalog-Kopfes. Hosted, weil `CatalogHeroStore` im App-Ziel lebt.
//
// **Was hier geprüft wird, und was bewusst nicht.** Die Auswahlregel selbst ist im Paket geprüft
// (`CatalogHeroSelectionTests`, `CatalogHeroDuplicateGroupTests`); hier geht es ausschließlich um
// das, was der Store beisteuert: der Memo-Schlüssel, das Single-Flight-Verhalten, das Tor vor den
// Trend-Töpfen und die Rangfolge der Bildquellen.
//
// **Kein Netz.** Die Tests laufen ohne TMDB-Schlüssel; genau das ist einer der geprüften Fälle.

/// Gemeinsamer Aufbau beider Store-Suiten — eine Stelle, damit die zwei Suiten nicht zwei leicht
/// verschiedene Testwelten aufbauen.
@MainActor
struct HeroStoreBed {
    let now = Date()

    // MARK: - Aufbau

    func makeContainer() throws -> ModelContainer {
        try ModelContainerFactory.makeInMemoryContainer()
    }

    func insertSource(_ container: ModelContainer, id: UUID, kind: SourceKind = .m3uURL) throws {
        let context = container.mainContext
        let source = Source(kind: kind, displayName: "Test")
        source.id = id
        context.insert(source)
        try context.save()
    }

    @discardableResult
    func insertMovie(
        _ container: ModelContainer, streamID: String, name: String, sourceID: UUID,
        group: String? = "Filme", logoURL: String? = nil, firstSeenDaysAgo: Double = 2
    ) throws -> CachedChannel {
        let context = container.mainContext
        let channel = CachedChannel(
            streamID: streamID, name: name, logoURL: logoURL, groupTitle: group,
            kind: .vod, sourceID: sourceID
        )
        channel.firstSeenAt = now.addingTimeInterval(-firstSeenDaysAgo * 24 * 3600)
        context.insert(channel)
        try context.save()
        return channel
    }

    /// Ein Store **ohne** TMDB-Schlüssel und mit voll erlaubter Policy — der Normalfall dieser
    /// Suite. Ohne Schlüssel gibt es keine Trendliste und keinen Netzabruf; der Kopf muss trotzdem
    /// stehen (Plan 4.3, dritter Leerfall).
    func makeStore(
        _ container: ModelContainer,
        schluesselSchalter: Schluesselschalter? = nil,
        fileStore: CatalogHeroFileStore? = nil,
        hasTMDBKey: Bool = false,
        trending: (any CatalogHeroTrendSource)? = nil,
        artwork: RailArtworkStore? = nil,
        policy: EnrichmentPolicy = EnrichmentPolicy(
            enrichmentEnabled: true, artworkEnabled: true, informationEnabled: true,
            creditsEnabled: false
        ),
        prefetchPoster: @escaping (URL, CGSize, CGFloat) async -> Void = { _, _, _ in },
        readDurableState: ((ModelContainer, UUID, ChannelKind) async throws -> CatalogDurableState)? = nil,
        readStored: ((CatalogHeroFileStore, UUID, ChannelKind) async -> CatalogHeroCacheFile?)? = nil,
        readStoredRows: @escaping CatalogHeroStore.StoredRowsReading = CatalogHeroStore.currentRows,
        readRecentAdditions: ((ModelContainer, HeroRecentScan) async throws -> RecentAdditionsRead)? = nil
    ) -> CatalogHeroStore {
        let readFile = readStored ?? { await $0.stored(sourceID: $1, kind: $2) }
        let readState = readDurableState ?? {
            try await CatalogDurableStateReader.read(modelContainer: $0, sourceID: $1, kind: $2)
        }
        return CatalogHeroStore(
            container: container,
            // Ausdrücklich mit der Policy des Tests: Die Vorgabe des Anzeige-Speichers folgt seit B-824
            // dem Opt-in (ab Werk aus), diese Suite prüft aber die Anreicherung.
            artwork: artwork ?? RailArtworkStore(
                loader: ArtworkLoaderProvider(container: container).loader, policy: { policy }
            ),
            trending: trending ?? TrendingRailHostedFixture.leererStore(container: container),
            // Ohne ausdrückliche Angabe ein frischer, eigener Ordner je Store: Die Memo-Tests
            // dürfen sich nicht über eine gemeinsame Datei beeinflussen.
            fileStore: fileStore ?? CatalogHeroFileStore(directoryURL: makeTemporaryDirectory()),
            readDurableState: readState,
            readStored: readFile,
            readStoredRows: readStoredRows,
            readRecentAdditions: readRecentAdditions ?? CatalogHeroStore.scanRecentAdditions,
            policy: { policy },
            hasTMDBKey: { schluesselSchalter.map(\.istHinterlegt) ?? hasTMDBKey },
            prefetchPoster: prefetchPoster
        )
    }

    func makeTemporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "catalog-hero-hosted-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    func snapshot(fetchedAt: Date, language: String = "de-DE") -> TrendingWeekSnapshot {
        TrendingWeekSnapshot(
            fetchedAt: fetchedAt, contentLanguage: language, movies: [], series: []
        )
    }
}

/// Ein umlegbares Schlüssel-Tor. Der echte Weg dorthin ist die Keychain; für den Test genügt ein
/// Schalter, den er zwischen zwei Aufrufen umlegen kann.
@MainActor
final class Schluesselschalter {
    var istHinterlegt: Bool
    init(_ istHinterlegt: Bool) { self.istHinterlegt = istHinterlegt }
}

/// **Eine Trend-Quelle, deren Stand sich mitten im Aufbau dreht**.
///
/// Der echte `TrendingRailStore` bekommt seinen neuen Stand aus einem Netzabruf oder einem
/// Sprachwechsel — beides lässt sich in einem Test nicht auf den Augenblick genau setzen. Diese
/// Attrappe dreht ihn deterministisch: genau einmal, genau zwischen Schlüsselbau und Auflösung.
@MainActor
private final class DrehendeTrendQuelle: CatalogHeroTrendSource {
    /// Was `cachedList` beim NÄCHSTEN Aufruf zurückgibt. Der Test setzt hier den zweiten Stand.
    var list: TrendingWeekSnapshot?
    /// Der Stand, gegen den die Auflösung noch gültig ist. Passt der übergebene nicht dazu, meldet
    /// sie „gedreht" — genau wie der echte Speicher.
    var gueltigerStand: TrendingWeekSnapshot?
    /// Dreht den Stand beim ersten `resolvedEntries`, also nachdem der Schlüssel gebaut wurde.
    var drehtBeimAufloesen: TrendingWeekSnapshot?
    private(set) var aufloesungen = 0

    init(list: TrendingWeekSnapshot?) {
        self.list = list
        self.gueltigerStand = list
    }

    func cachedList() async -> TrendingWeekSnapshot? { list }

    func resolvedEntries(
        matching list: TrendingWeekSnapshot,
        mediaType: TitleMediaType,
        sourceID: UUID,
        catalogGeneration: Int
    ) async -> [CatalogHeroTrendMatch]? {
        aufloesungen += 1
        if let neuerStand = drehtBeimAufloesen {
            drehtBeimAufloesen = nil
            self.list = neuerStand
            gueltigerStand = neuerStand
        }
        guard gueltigerStand == list else { return nil }
        return []
    }
}

/// B-782 PR 2 — Der Memo-Schlüssel und das Single-Flight-Verhalten. Eigene Suite, weil hier nicht
/// das Ergebnis geprüft wird, sondern WANN es neu entsteht.
@Suite("CatalogHeroStore · Memo")
@MainActor
struct CatalogHeroStoreMemoHostedTests {
    private let bed = HeroStoreBed()

    // MARK: - Memo

    /// Zweiter Aufruf mit demselben Stand: dasselbe Ergebnis, **ohne** erneuten Katalog-Scan. Der
    /// Kopf darf einen sechsstelligen Bestand nicht bei jedem Aufbau erneut lesen.
    @Test func zweiterAufrufScanntNichtErneut() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(
            container, streamID: "a", name: "Film A", sourceID: sourceID,
            logoURL: "https://anbieter.test/a.jpg"
        )
        let store = bed.makeStore(container)

        let erste = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        // Eine Zeile NACH dem ersten Aufbau: Sie darf nicht auftauchen, sonst wurde neu gescannt.
        try bed.insertMovie(
            container, streamID: "b", name: "Film B", sourceID: sourceID,
            logoURL: "https://anbieter.test/b.jpg", firstSeenDaysAgo: 1
        )
        let zweite = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        #expect(erste == zweite)
        #expect(zweite.map(\.title) == ["Film A"])
    }

    /// Filme und Serien derselben Quelle sind zwei Köpfe und dürfen sich nicht überschreiben.
    @Test func memoTrenntFilmeUndSerien() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(
            container, streamID: "a", name: "Film A", sourceID: sourceID,
            logoURL: "https://anbieter.test/a.jpg"
        )
        let store = bed.makeStore(container)

        let filme = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        let serien = await store.slides(sourceID: sourceID, kind: .series, hiddenGroupKeys: [])

        #expect(filme.map(\.title) == ["Film A"])
        #expect(serien.isEmpty)
    }

    /// Zwei Quellen sind zwei Köpfe.
    @Test func memoTrenntQuellen() async throws {
        let container = try bed.makeContainer()
        let a = UUID()
        let b = UUID()
        try bed.insertSource(container, id: a)
        try bed.insertSource(container, id: b)
        try bed.insertMovie(
            container, streamID: "a", name: "Aus A", sourceID: a,
            logoURL: "https://anbieter.test/a.jpg"
        )
        try bed.insertMovie(
            container, streamID: "b", name: "Aus B", sourceID: b,
            logoURL: "https://anbieter.test/b.jpg"
        )
        let store = bed.makeStore(container)

        #expect(await store.slides(sourceID: a, kind: .vod, hiddenGroupKeys: []).map(\.title) == ["Aus A"])
        #expect(await store.slides(sourceID: b, kind: .vod, hiddenGroupKeys: []).map(\.title) == ["Aus B"])
    }

    /// **Ein Ausblenden ändert den Kopf sofort** — der Fingerabdruck der ausgeblendeten Kategorien
    /// steckt im Memo-Schlüssel. Ohne ihn zeigte der Kopf den ausgeblendeten Titel weiter, bis
    /// zufällig etwas anderes den Schlüssel ungültig machte.
    @Test func ausblendenAendertDenKopfSofort() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(
            container, streamID: "a", name: "Film A", sourceID: sourceID, group: "Action",
            logoURL: "https://anbieter.test/a.jpg", firstSeenDaysAgo: 1
        )
        try bed.insertMovie(
            container, streamID: "b", name: "Film B", sourceID: sourceID, group: "Doku",
            logoURL: "https://anbieter.test/b.jpg", firstSeenDaysAgo: 5
        )
        let store = bed.makeStore(container)

        let ohne = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        let mit = await store.slides(
            sourceID: sourceID, kind: .vod,
            hiddenGroupKeys: [HiddenGroupKey(sourceID: sourceID, kind: .vod, groupTitle: "Action")]
        )

        #expect(ohne.map(\.title) == ["Film A", "Film B"])
        #expect(mit.map(\.title) == ["Film B"])
    }

    /// **Ein Ausblenden in einer ANDEREN Quelle ist für diesen Kopf keine Änderung.** Sonst
    /// verwürfe jede fremde Kategorie-Entscheidung das Memo und löste einen neuen Scan aus.
    @Test func fremdesAusblendenLaesstDasMemoStehen() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        let fremd = UUID()
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(
            container, streamID: "a", name: "Film A", sourceID: sourceID, group: "Action",
            logoURL: "https://anbieter.test/a.jpg"
        )
        let store = bed.makeStore(container)

        _ = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        // Nach dem ersten Aufbau eingefügt: Erschiene sie, wäre neu gescannt worden.
        try bed.insertMovie(
            container, streamID: "b", name: "Film B", sourceID: sourceID, group: "Doku",
            logoURL: "https://anbieter.test/b.jpg", firstSeenDaysAgo: 1
        )
        let danach = await store.slides(
            sourceID: sourceID, kind: .vod,
            hiddenGroupKeys: [HiddenGroupKey(sourceID: fremd, kind: .vod, groupTitle: "Action")]
        )

        #expect(danach.map(\.title) == ["Film A"])
    }

    // MARK: - Der Stand darf sich nicht unter dem Schluessel wegdrehen

    /// Dreht sich die Trendliste zwischen
    /// Schlüsselbau und Auflösung, darf das Ergebnis NICHT unter dem alten Schlüssel landen —
    /// sonst liefert ein späterer Aufruf mit demselben alten Stand Daten der anderen Liste.
    @Test func einStandwechselMittenImAufbauWirdNichtGemerkt() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(
            container, streamID: "a", name: "Film A", sourceID: sourceID,
            logoURL: "https://anbieter.test/a.jpg"
        )
        let alt = bed.snapshot(fetchedAt: Date(timeIntervalSince1970: 1_000))
        let quelle = DrehendeTrendQuelle(list: alt)
        quelle.drehtBeimAufloesen = bed.snapshot(fetchedAt: Date(timeIntervalSince1970: 2_000))
        let store = bed.makeStore(container, trending: quelle)

        _ = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        // **Zurück auf den ALTEN Stand — und damit auf den alten Schlüssel.** Genau hier liegt die
        // Prüfung: Wäre das Ergebnis des gedrehten Aufbaus unter diesem Schlüssel gemerkt worden,
        // käme es jetzt als Cache-Treffer zurück und die neue Zeile bliebe unsichtbar.
        //
        // **Ein früherer Entwurf dieses Tests prüfte das NICHT** und blieb deshalb auch ohne die
        // Reparatur grün: Er rief einfach ein zweites Mal auf, aber da stand die Quelle schon auf
        // dem neuen Stand — also auf einem anderen Schlüssel, der ohnehin neu baut. Der Fehler
        // wäre danebengelaufen.
        quelle.list = alt
        quelle.gueltigerStand = alt
        try bed.insertMovie(
            container, streamID: "b", name: "Film B", sourceID: sourceID,
            logoURL: "https://anbieter.test/b.jpg", firstSeenDaysAgo: 1
        )
        let zweite = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        #expect(zweite.map(\.title) == ["Film B", "Film A"])
    }

    /// Die Gegenprobe: Bleibt der Stand stehen, wird ganz normal gemerkt. Sonst hätte die Prüfung
    /// oben das Memo insgesamt wirkungslos gemacht.
    @Test func ohneStandwechselWirdNormalGemerkt() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(
            container, streamID: "a", name: "Film A", sourceID: sourceID,
            logoURL: "https://anbieter.test/a.jpg"
        )
        let quelle = DrehendeTrendQuelle(
            list: bed.snapshot(fetchedAt: Date(timeIntervalSince1970: 1_000))
        )
        let store = bed.makeStore(container, trending: quelle)

        _ = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        try bed.insertMovie(
            container, streamID: "b", name: "Film B", sourceID: sourceID,
            logoURL: "https://anbieter.test/b.jpg", firstSeenDaysAgo: 1
        )
        let zweite = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        #expect(zweite.map(\.title) == ["Film A"])
    }

    /// **Zwei Stände sind zwei Schlüssel** — der neue überschreibt den alten nicht. Genau das
    /// braucht der Sprachwechsel; hier über zwei Listen mit verschiedener Sprache.
    @Test func zweiStaendeSindZweiSchluessel() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(
            container, streamID: "a", name: "Film A", sourceID: sourceID,
            logoURL: "https://anbieter.test/a.jpg"
        )
        let deutsch = bed.snapshot(fetchedAt: Date(timeIntervalSince1970: 1_000), language: "de-DE")
        let quelle = DrehendeTrendQuelle(list: deutsch)
        let store = bed.makeStore(container, trending: quelle)

        let erste = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        // Neuer Stand, und eine Zeile dazu: Der neue Schlüssel muss neu bauen und sie sehen.
        let englisch = bed.snapshot(fetchedAt: Date(timeIntervalSince1970: 2_000), language: "en-US")
        quelle.list = englisch
        quelle.gueltigerStand = englisch
        try bed.insertMovie(
            container, streamID: "b", name: "Film B", sourceID: sourceID,
            logoURL: "https://anbieter.test/b.jpg", firstSeenDaysAgo: 1
        )
        // Nur die Trendliste weicht von der Datei ab: Die gespeicherten Plätze kommen sofort, der
        // neue Schlüssel baut still im Hintergrund (Schritt 2) und steht beim nächsten Aufruf bereit.
        let sofort = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        while !store.activeWork.isEmpty { await Task.yield() }
        let zweite = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        #expect(erste.map(\.title) == ["Film A"])
        #expect(sofort.map(\.title) == ["Film A"])
        #expect(zweite.map(\.title) == ["Film B", "Film A"])

        // Und der ALTE Schlüssel steht unversehrt daneben: zurück auf den alten Stand liefert
        // wieder das alte Ergebnis, ohne neuen Aufbau.
        quelle.list = deutsch
        quelle.gueltigerStand = deutsch
        let wieder = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        #expect(wieder.map(\.title) == ["Film A"])
    }

    /// **Ein hinterlegter TMDB-Schlüssel ist ein anderer Kopf** (seit
    /// B-902 PR 8 der TMDB-Schlüsselzustand `hasTMDBKey`). Kommt der Schlüssel an, ist der gemerkte Kopf
    /// veraltet und wird neu gebaut — belegt an einer danach eingefügten Katalogzeile, die im Neubau
    /// erscheint. Die Trend-Töpfe hängen davon nicht ab, sondern an Liste und Anzeige-Policy.
    @Test func einHinterlegterSchluesselBautDenKopfNeu() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(
            container, streamID: "a", name: "Film A", sourceID: sourceID,
            logoURL: "https://anbieter.test/a.jpg"
        )
        let schalter = Schluesselschalter(false)
        let store = bed.makeStore(container, schluesselSchalter: schalter)

        let ohne = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        // Schlüssel hinterlegt UND eine Zeile dazu: Erscheint sie nicht, wurde der alte Kopf
        // unverändert weitergereicht — genau der gemeldete Fehler.
        schalter.istHinterlegt = true
        try bed.insertMovie(
            container, streamID: "b", name: "Film B", sourceID: sourceID,
            logoURL: "https://anbieter.test/b.jpg", firstSeenDaysAgo: 1
        )
        let mit = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        #expect(ohne.map(\.title) == ["Film A"])
        #expect(mit.map(\.title) == ["Film B", "Film A"])
    }

    /// Die Gegenrichtung: Wird der TMDB-Schlüssel entfernt, ist der gemerkte Kopf ebenfalls veraltet
    /// und wird neu gebaut (wieder belegt an einer danach eingefügten Katalogzeile).
    @Test func einEntfernterSchluesselBautDenKopfNeu() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(
            container, streamID: "a", name: "Film A", sourceID: sourceID,
            logoURL: "https://anbieter.test/a.jpg"
        )
        let schalter = Schluesselschalter(true)
        let store = bed.makeStore(container, schluesselSchalter: schalter)

        let mit = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        schalter.istHinterlegt = false
        try bed.insertMovie(
            container, streamID: "b", name: "Film B", sourceID: sourceID,
            logoURL: "https://anbieter.test/b.jpg", firstSeenDaysAgo: 1
        )
        let ohne = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        #expect(mit.map(\.title) == ["Film A"])
        #expect(ohne.map(\.title) == ["Film B", "Film A"])
    }

    /// Zwei gleichzeitige Aufrufe teilen sich EINEN Aufbau (Single-Flight) — sonst scannte der
    /// Kopf beim ersten Erscheinen zweimal denselben Katalog.
    @Test func gleichzeitigeAufrufeTeilenSichEinenAufbau() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(
            container, streamID: "a", name: "Film A", sourceID: sourceID,
            logoURL: "https://anbieter.test/a.jpg"
        )
        let store = bed.makeStore(container)

        async let erste = store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        async let zweite = store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        let (a, b) = await (erste, zweite)

        #expect(a == b)
        #expect(a.map(\.title) == ["Film A"])
    }
}

/// Der dauerhafte Kopf: Eine zweite Store-Instanz (= App-Neustart) mit demselben Container und
/// demselben Ordner übernimmt die Datei, statt neu zu scannen.
@Suite("CatalogHeroStore · Datei")
@MainActor
struct CatalogHeroStoreFileHostedTests {
    private let bed = HeroStoreBed()

    private func seed(
        _ container: ModelContainer, sourceID: UUID
    ) throws {
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(
            container, streamID: "a", name: "Film A", sourceID: sourceID,
            logoURL: "https://anbieter.test/a.jpg"
        )
    }

    @Test func zweiteInstanzUebernimmtDieDateiOhneScan() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let erste = await bed.makeStore(
            container, fileStore: CatalogHeroFileStore(directoryURL: directory)
        ).slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        // Eine Zeile NACH dem ersten Aufbau: Sie darf nicht auftauchen, sonst wurde neu gescannt.
        try bed.insertMovie(
            container, streamID: "b", name: "Film B", sourceID: sourceID,
            logoURL: "https://anbieter.test/b.jpg", firstSeenDaysAgo: 1
        )
        let zweite = await bed.makeStore(
            container, fileStore: CatalogHeroFileStore(directoryURL: directory)
        ).slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        #expect(erste.map(\.title) == ["Film A"])
        #expect(zweite == erste)
    }

    @Test func einUnbeschreibbaresVerzeichnisAendertDasErgebnisNicht() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try seed(container, sourceID: sourceID)
        // Unter einer gewöhnlichen Datei lässt sich kein Ordner anlegen.
        let blocker = bed.makeTemporaryDirectory()
        try Data().write(to: blocker)
        defer { try? FileManager.default.removeItem(at: blocker) }
        let store = bed.makeStore(
            container,
            fileStore: CatalogHeroFileStore(directoryURL: blocker.appending(path: "CatalogHero"))
        )

        let slides = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        #expect(slides.map(\.title) == ["Film A"])
    }
}

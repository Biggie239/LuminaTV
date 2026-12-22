import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync
@testable import IPTVMetadata
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Die Fehlerklasse „Ein Rücklauf wirkt nur unter der Identität seiner Entstehung“** (B-908 P4c-1).
///
/// Die Wege der Klasse und ihre Tests:
/// 1. Deck-Lauf (S1): `SeriesVersionScreenHostedTests` HS5 bis HS7.
/// 2. Tipp und Wechsel (S2): HS10, HS13.
/// 3. Folgenliste, Anbieter-Rücklauf eines ersetzten Auftrags: HS11, P2c-Anbieter.
/// 4. Fortschritt im Ladelauf (Netz, Sitzungstreffer): `a2Import…`.
/// 5. Player-Rückkehr gegen Neuladen: `a2Verspätete…`; **Player-Rückkehr gegen Player-Rückkehr: P2b**.
/// 6. Startabfrage des Einzel- und Staffel-Downloads: HS21.
/// 7. Kontohinweis: bewusst Basisverhalten (ein Abruf, Merker sofort); die Lücke steht bei B-933.
/// 8. TMDB, Staffeltexte, Wertungen, MDBList hinter dem Tor: P2c.
@Suite(.serialized) @MainActor struct SeriesVersionClassHostedTests: SeriesVersionWorld { // swiftlint:disable:this type_body_length
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .xtream, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    private func script() -> SeriesLoadScript {
        let script = SeriesLoadScript()
        script.set(seriesInfo(base: 100, seasons: [1: 2, 2: 3]), for: "a")
        script.set(seriesInfo(base: 200, seasons: [1: 2, 2: 3]), for: "b")
        return script
    }

    private func open(
        _ script: SeriesLoadScript, spy: SeriesDownloadSpy? = nil, model: ParentalControlModel? = nil,
        override: ParentalGateResolveOverride? = nil, tmdb: (@Sendable () -> TMDBAccess?)? = nil,
        mdblist: MDBListService? = nil, generation: DetailCatalogGeneration = DetailCatalogGeneration(),
        providerTMDB: [String: Int] = [:],
        seed: @escaping (ModelContainer, DetailMetadataStore) throws -> Void = { _, _ in }
    ) async throws -> SeriesHosted {
        let reader = DetailVersionDeckReader()
        provideSeries(reader, ids: ["a", "b"], tmdb: providerTMDB)
        let hosted = try hostSeries(
            reader: reader, script: script, model: model, override: override, generation: generation,
            downloads: spy?.controller, mdblist: mdblist, tmdb: tmdb, seed: seed
        )
        hosted.probe.recordsOnly = true
        await settle { page(hosted)?.phase == .loaded && shownSeries(hosted) == "a" }
        return hosted
    }

    private func switchToB(_ hosted: SeriesHosted) async throws {
        try pick(hosted, "b")()
        await settle { page(hosted)?.seriesStreamID == "b" && page(hosted)?.phase == .loaded }
    }

    // MARK: - P2b: Player-Rückkehr gegen Player-Rückkehr

    @Test func p2bZweiRueckkehrenImSelbenLadelaufDieJuengereGewinnt() async throws {
        try await withDebugGate(true) {
            let script = script()
            let hosted = try await open(script)
            let dismissed = try #require(hosted.probe.playerDismissed)
            #expect(page(hosted)?.buttonEpisode == "111" && page(hosted)?.buttonAction == .play)
            // Rückkehr 1: liest den Stand „Folge 111 angefangen“ und bleibt hängen.
            try progressRow(hosted.container, stream: 111, position: 600)
            script.holdNextProgress(1)
            dismissed()
            await settle { script.heldProgressCount == 1 }
            // Danach schaut die Person weiter; Rückkehr 2 liest den neueren Stand „Folge 112 angefangen“ und kommt an.
            try progressRow(hosted.container, stream: 112, position: 900)
            dismissed()
            await settle { page(hosted)?.buttonEpisode == "112" }
            #expect(page(hosted)?.buttonEpisode == "112" && page(hosted)?.buttonAction == .resume, "die jüngere Rückkehr gilt")
            // Die ältere trifft jetzt ein: Sie darf nichts mehr schreiben.
            script.releaseProgress(call: 0)
            await settle()
            #expect(page(hosted)?.buttonEpisode == "112" && page(hosted)?.buttonAction == .resume, "Knopfziel bleibt bei der jüngeren")
            await hosted.close()
        }
    }

    // MARK: - P2c: Zugänge hinter dem Tor

    private func lockModel() async throws -> ParentalControlModel {
        let model = ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: true)
        await model.load()
        #expect(await model.setUpPINForVersionTests("1234") == .saved)
        model.appEnteredBackground()
        return model
    }

    private func gate() -> (SeriesLockSwitch, ParentalGateResolveOverride) {
        let locked = SeriesLockSwitch()
        return (locked, ParentalGateResolveOverride { target, _, _ in
            if case .channel(let key) = target { return locked.verdict(key.streamID) ? .locked : .allowed }
            return .allowed
        })
    }

    /// B frisch gesperrt, mit echten Zeilen im Sitzungsspeicher **und** im 30-Tage-Speicher: Der Wechsel geschieht, das Tor
    /// sperrt B, nichts wird gelesen, nichts gebaut.
    @Test func hs16FrischGesperrtesBMitEchtenZeilenInBeidenSpeichern() async throws {
        try await withDebugGate(true) {
            let model = try await lockModel()
            let (locked, override) = gate()
            let script = script()
            let credentials = SeriesMDBListKeychain()
            try credentials.save(
                credentialRef: sourceSnapshot.credentialRef ?? UUID(),
                secret: XtreamCredentialPayload(
                    host: "p.example", port: 80, username: "u", password: "p", https: false
                ).encoded()
            )
            let transportHits = SeriesAccessCounter()
            script.override("b") { [sourceSnapshot] id, source, container in
                try await CachedSeriesEpisodeLoader(
                    base: SeriesEpisodeLoader(
                        transport: HTTPTransport { _ in transportHits.hit(); throw URLError(.notConnectedToInternet) }, store: credentials
                    ),
                    cache: .make(modelContainer: container)
                ).loadSeriesInfo(seriesID: id, source: source.id == sourceSnapshot.id ? source : source)
            }
            let hosted = try await open(script, model: model, override: override)
            // Echte Zeilen für B: Sitzungsspeicher und Dauerspeicher.
            let source = Source(kind: .xtream, displayName: "Test")
            source.id = sourceSnapshot.id
            hosted.container.mainContext.insert(source)
            try hosted.container.mainContext.save()
            let listed = seriesInfo(base: 200, seasons: [1: 2])
            try await SeriesEpisodeListCache.make(modelContainer: hosted.container).store(listed, sourceID: sourceSnapshot.id, seriesID: "b")
            hosted.store.store(.init(info: listed, tmdb: nil), for: sessionKey("b"), generation: hosted.generation.current(for: sourceSnapshot.id))
            let stored = try await SeriesEpisodeListCache.make(modelContainer: hosted.container).cached(sourceID: sourceSnapshot.id, seriesID: "b")
            #expect(stored != nil && hosted.store.seriesState(for: sessionKey("b")) != nil, "Vorbedingung: beide Speicher tragen Zeilen")
            let showsList = hosted.sink.frames["cta.main"] != nil || hosted.sink.frames["cta.single"] != nil
            #expect(showsList, "Vorbedingung: A zeigt seine Folgen")
            locked.lock("b")
            let pagesBefore = hosted.probe.pages.count
            try pick(hosted, "b")()
            await settle()
            #expect(locked.lockedAnswers("b") >= 1, "das Tor hat B tatsächlich gesperrt")
            #expect(hosted.sink.frames["cta.main"] == nil && hosted.sink.frames["cta.single"] == nil, "Wechsel geschehen: A's Folgen sind weg, B baut keine")
            #expect(!script.calls.contains("b") && transportHits.count == 0, "kein Lesen: weder Sitzungs-, Dauerspeicher noch Anbieter")
            #expect(hosted.probe.pages.count == pagesBefore, "keine gebaute Ausgabe für B")
            await hosted.close()
        }
    }

    enum Access: CaseIterable {
        case provider, tmdb, episodeTexts
    }

    /// Je Zugang einzeln: B ist frei, der Zugang wird ausgelöst und angehalten; dann wird B gesperrt und der Zugang
    /// freigegeben. Geprüft: Wechsel (B gebaut), Auslösung, kein weiterer Transport, wirksames Sperrurteil, keine weitere Ausgabe.
    @Test(arguments: Access.allCases)
    func hs17JederZugangEinzelnAngehaltenDannGesperrtDannFreigegeben(access: Access) async throws {
        try await withDebugGate(true, write: false) {
            let model = try await lockModel()
            let (locked, override) = gate()
            let script = SeriesLoadScript()
            script.set(seriesInfo(base: 100, seasons: [1: 2]), for: "a")
            script.set(seriesInfo(base: 200, seasons: [1: 2], tmdbID: 1_396), for: "b")
            let fake = TMDBHostedFake(SeriesEnrichmentFlowHostedTests.tmdbSeries(name: "Serie b"))
            let hold = RequestHold()
            fake.onRequest { path in await hold.pass(path) }
            let mdb = MDBListSpy()
            let hosted = await afterFirstSearch(try await open(
                script, model: model, override: override, tmdb: { fake.access }, mdblist: try mdb.service()
            ), fake)
            let startPages = hosted.probe.pages.count
            // Auslösung: Welcher Zugang wird angehalten, und woran erkennt man seine Auslösung?
            var triggered: () -> Bool = { false }
            var transportCount: () -> Int = { 0 }
            switch access {
            case .provider:
                script.hold("b", true)
                triggered = { script.calls.contains("b") }
                transportCount = { script.calls.filter { $0 == "b" }.count }
            case .tmdb:
                hold.close { $0 == "/3/tv/1396" } // nur B hat eine Werknummer; A sucht über den Namen
                triggered = { hold.waiting > 0 }
                transportCount = { fake.requestCount }
            case .episodeTexts:
                hold.close { $0.contains("/season/") }
                triggered = { hold.waiting > 0 }
                transportCount = { fake.requestCount }
            }
            try pick(hosted, "b")()
            await settle(until: triggered)
            #expect(triggered(), "\(access): der Zugang wurde für das freie B ausgelöst")
            let builtB = hosted.probe.pages.contains { $0.seriesStreamID == "b" }
            #expect(hosted.probe.pages.count > startPages && builtB, "\(access): Wechsel, B hat seine Seite gebaut")
            let transportAtHold = transportCount()
            locked.lock("b")
            model.noteCatalogChanged()
            await settle()
            let pagesAtLock = hosted.probe.pages.count
            // Freigabe des angehaltenen Zugangs.
            script.release("b")
            hold.open()
            mdb.open()
            await settle()
            #expect(locked.lockedAnswers("b") >= 1, "\(access): wirksames Sperrurteil für B")
            #expect(transportCount() == transportAtHold, "\(access): nach der Sperre kein weiterer Transport (vorher \(transportAtHold))")
            #expect(hosted.probe.pages.count == pagesAtLock, "\(access): nach der Freigabe baut B nichts mehr")
            #expect(hosted.sink.frames["cta.main"] == nil && hosted.sink.frames["detail.actions"] == nil, "\(access): keine sichtbare Ausgabe von B")
            await hosted.close()
        }
    }

    // MARK: - HS17b/c: MDBList angehalten; Offline-Wertungen als Kontrolle

    static let ratingsJSON = #"""
    {"title":"Erfunden","year":1999,"ratings":[{"source":"imdb","value":8.7,"score":87,"votes":2295595,"url":172},
    {"source":"tomatoes","value":83,"score":83,"votes":209,"url":"/m","fresh":1}],"streams":[]}
    """#

    /// Offline-B mit lokal bekanntem, vertrauenswürdigem Treffer und echten gespeicherten Wertungen.
    private func offlineRatingsBed(
        mdb: MDBListSpy, model: ParentalControlModel, override: ParentalGateResolveOverride, seedsRatings: Bool = true
    ) async throws -> (SeriesHosted, SeriesLoadScript) {
        let script = SeriesLoadScript()
        script.set(seriesInfo(base: 100, seasons: [1: 2]), for: "a")
        script.fail("b", with: SeriesLoadError.network(.notConnectedToInternet))
        let service = try mdb.service()
        let hosted = try await open(script, model: model, override: override, mdblist: service, providerTMDB: ["b": 1_396])
        // Vorbereitung 1: der lokale Treffer für B (Katalogname „Serie b“).
        let identity = try #require(EnrichmentIdentity(title: "Serie b", mediaType: .tv))
        try await TMDBTitleStore.make(modelContainer: hosted.container).store(
            TMDBTitleDetails(
                tmdbID: 1_396, mediaType: .tv, matchedTitle: "Serie b", hasFullDetails: false,
                artworkLanguage: MetadataContentLanguage.current.rawValue
            ),
            searchKey: identity.searchKey
        )
        guard seedsRatings else { mdb.resetHits(); return (hosted, script) }
        // Vorbereitung 2: echte gespeicherte Wertungen zu diesem Treffer (über den echten Dienst, einmal abgerufen).
        let seeded = try await service.refreshed(tmdbID: 1_396, mediaType: .tv, releaseYear: nil, quality: .trusted)
        #expect(seeded != nil, "Vorbereitung: der Dienst hat Wertungen gespeichert")
        #expect((await service.stored(tmdbID: 1_396, mediaType: .tv, quality: .trusted)) != nil, "Vorbereitung: lokaler Treffer")
        mdb.resetHits()
        return (hosted, script)
    }

    /// Kontrolle: Ohne Sperre erscheinen die gespeicherten Wertungen im Offline-Kopf von B — der Treffer ist echt.
    @Test func hs17cKontrolleOfflineWertungenErscheinenOhneSperre() async throws {
        try await withDebugGate(true) {
            let model = try await lockModel()
            let (_, override) = gate()
            let mdb = MDBListSpy()
            let (hosted, _) = try await offlineRatingsBed(mdb: mdb, model: model, override: override)
            try pick(hosted, "b")()
            await settleLong { page(hosted)?.seriesStreamID == "b" && page(hosted)?.externalRatingsShown == true }
            #expect(page(hosted)?.phase == .offline && page(hosted)?.externalRatingsShown == true, "Offline-Kopf zeigt die lokalen Wertungen")
            #expect(mdb.hits == 0, "ohne Netz: kein Abruf")
            await hosted.close()
        }
    }

    /// B-972: Der Offline-Kopf ruft auch dann nichts ab, wenn zu seinem lokalen Treffer noch keine Wertungen gespeichert sind.
    @Test func derOfflineKopfOhneGespeicherteWertungenRuftNichtsAb() async throws {
        try await withDebugGate(true) {
            let model = try await lockModel()
            let (_, override) = gate()
            let mdb = MDBListSpy()
            let (hosted, _) = try await offlineRatingsBed(mdb: mdb, model: model, override: override, seedsRatings: false)
            try pick(hosted, "b")()
            await settleLong { page(hosted)?.seriesStreamID == "b" && page(hosted)?.phase == .offline }
            await settle()
            #expect(page(hosted)?.phase == .offline)
            #expect(mdb.hits == 0, "kein Abruf ohne Folgenliste")
            await hosted.close()
        }
    }

    // HS17a (Offline-Wertungen, lokale Lesung angehalten) ist nicht baubar: Der Dienst ist ein `ModelActor`, der in
    // gehosteten Tests auf dem Hauptthread läuft; die Schlüsselbund-Lesung ist synchron, ihr Anhalten würde den
    // Hauptthread sperren (belegt: Lauf hing bis zum Wächter). Ohne Produktionsänderung (eine async Lesenaht) geht es
    // nicht; stattdessen belegt die Kontrolle HS17c den echten lokalen Treffer, und die Wächter der Lesung (zweite
    // `hasConnection`, Erzeugung, Abbruch) decken die bestehenden Offline-Tests in `DetailRatingsLoadingHostedTests` ab.

    /// MDBList: Der alte Abruf von B hängt am Transport; B wird gesperrt, der Schlüssel gewechselt, erst dann
    /// kommt die erkennbare Antwort. Ihre Wertungen erscheinen nirgends, und es startet kein neuer Abruf.
    @Test func hs17bMdblistAlterAbrufGesperrtSchluesselGewechseltDannAntwort() async throws {
        try await withDebugGate(true) {
            let model = try await lockModel()
            let (locked, override) = gate()
            let script = SeriesLoadScript()
            script.set(seriesInfo(base: 100, seasons: [1: 2]), for: "a")
            script.set(seriesInfo(base: 200, seasons: [1: 2], tmdbID: 1_396), for: "b")
            let fake = TMDBHostedFake(SeriesEnrichmentFlowHostedTests.tmdbSeries(name: "Serie b"))
            let mdb = MDBListSpy()
            let hosted = try await open(script, model: model, override: override, tmdb: { fake.access }, mdblist: try mdb.service())
            mdb.close()
            try pick(hosted, "b")()
            await settleLong { mdb.waiting > 0 }
            #expect(mdb.waiting == 1 && mdb.hits == 1, "Auslösung: der alte Abruf für B hängt am Transport")
            #expect(!hosted.probe.pages.contains { $0.externalRatingsShown }, "Vorher keine Wertungen")
            locked.lock("b")
            model.noteCatalogChanged()
            await settle()
            let pagesAtLock = hosted.probe.pages.count
            // Schlüsselwechsel: neuer Schlüssel, neue Erzeugung.
            mdb.keys.put("zyxwvutsrqponmlkjihgfedcb")
            let genKey = MDBListKeyConfiguration.keyGenerationKey
            UserDefaults.standard.set(UserDefaults.standard.integer(forKey: genKey) + 1, forKey: genKey)
            await settle()
            let hitsAtAnswer = mdb.hits
            mdb.open()
            await settle()
            #expect(locked.lockedAnswers("b") >= 1, "wirksames Sperrurteil für B")
            #expect(!hosted.probe.pages.contains { $0.externalRatingsShown }, "die erkennbare Antwort erscheint nirgends")
            #expect(hosted.probe.pages.count == pagesAtLock, "nach der Antwort baut B nichts mehr")
            #expect(mdb.hits == hitsAtAnswer, "nach der Antwort startet kein neuer Abruf")
            await hosted.close()
        }
    }
}

/// Hält TMDB-Anfragen nach Pfad an (Test-Naht für `TMDBHostedFake.onRequest`).
final class RequestHold: @unchecked Sendable {
    private let lock = NSLock()
    private var match: (@Sendable (String) -> Bool)?
    private var held: [CheckedContinuation<Void, Never>] = []
    var waiting: Int { lock.withLock { held.count } }
    func close(_ match: @escaping @Sendable (String) -> Bool) { lock.withLock { self.match = match } }
    func open() {
        let waiters = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            match = nil
            defer { held = [] }
            return held
        }
        waiters.forEach { $0.resume() }
    }
    func pass(_ path: String) async {
        let blocks = lock.withLock { match?(path) ?? false }
        guard blocks else { return }
        await withCheckedContinuation { c in lock.withLock { held.append(c) } }
    }
}

/// Ein echter `MDBListService` mit Zähler und Tor am Transport; die Antwort ist erkennbar (IMDb 8,7).
final class MDBListSpy: @unchecked Sendable {
    private let lock = NSLock()
    private var closed = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private var count = 0
    let keys = SeriesMDBListKeychain()
    var hits: Int { lock.withLock { count } }
    var waiting: Int { lock.withLock { held.count } }
    func resetHits() { lock.withLock { count = 0 } }
    func close() { lock.withLock { closed = true } }
    func open() {
        let waiters = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            closed = false
            defer { held = [] }
            return held
        }
        waiters.forEach { $0.resume() }
    }

    @MainActor func service() throws -> MDBListService {
        keys.put("abcdefghijklmnopqrstuvwxy")
        nonisolated(unsafe) let defaults = UserDefaults(suiteName: "SeriesVersion.\(UUID().uuidString)") ?? .standard
        let json = SeriesVersionClassHostedTests.ratingsJSON
        return MDBListService(
            modelContainer: try ModelContainerFactory.makeInMemoryContainer(), defaults: defaults,
            transport: MDBListTransport { [self] _ in
                lock.withLock { count += 1 }
                if lock.withLock({ closed }) { await withCheckedContinuation { c in lock.withLock { held.append(c) } } }
                return MDBListTransport.Response(
                    statusCode: 200, data: Data(json.utf8), rateLimitLimit: 1_000, rateLimitRemaining: 900,
                    rateLimitReset: Int(Date().timeIntervalSince1970) + 3_600
                )
            },
            keyStore: keys
        )
    }
}
#endif

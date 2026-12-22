import Foundation
import SwiftData
import SwiftUI
import Testing
@testable import IPTVMetadata
import IPTVDesignSystem
import IPTVModels
import IPTVProviders
import IPTVSync
@testable import IPTVPlayer_iOS

private let stageRatingsKey = "abcdefghijklmnopqrstuvwxy"
private let stageRatingsJSON = #"""
{"title":"Erfunden","year":1999,"ratings":[{"source":"imdb","value":8.7,"score":87,"votes":2295595,"url":172}],"streams":[]}
"""#

/// Hält TMDB-Antworten an, bis der Test sie freigibt.
private actor StageRequestGate {
    private var isOpen = true
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func close() { isOpen = false }
    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
    func pass() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}

/// B-974 Teil 2: Das Nachladen der Bühne für die gezeigte Folie, mit Transportzählern für TMDB und MDBList.
/// Gezählt wird, **welcher Weg abruft**: aktive Bühne ja; inaktive Bühne, zweiter Lauf derselben Folie, schwache
/// Zuordnung, nicht verbundener Dienst und eine Bühne, die vor dem Wertungsabruf inaktiv wird, nein.
@Suite @MainActor struct StartStageEnrichmentHostedTests {
    @Test func theShownSlideOfAnActiveStageLoadsDetailsAndRatingsOnceAndDeliversOnce() async throws {
        let bed = try Bed()
        await bed.run()
        #expect(bed.panelCalls.count == 1, "derselbe Weg wie die Detailseite: Basis zuerst")
        #expect(bed.fake.requestCount > 0, "TMDB ist gefragt worden")
        #expect(bed.ratingCalls.count == 1)
        #expect(bed.enriched.count == 1)
        #expect(bed.delivered.count == 1, "eine Schreibstelle, einmal")
    }

    /// Ein zweiter Auftritt ruft nichts ab; die Neuauswertung ist lokal.
    @Test func aSecondShowingOfTheSameSlideFetchesNothing() async throws {
        let bed = try Bed()
        await bed.run()
        let tmdb = bed.fake.requestCount
        await bed.run()
        #expect(bed.fake.requestCount == tmdb)
        #expect(bed.panelCalls.count == 1)
        #expect(bed.ratingCalls.count == 1)
    }

    @Test func anInactiveStageFetchesNothing() async throws {
        let bed = try Bed()
        bed.activeAnswers = 0
        await bed.run()
        #expect(bed.panelCalls.count == 0)
        #expect(bed.fake.requestCount == 0)
        #expect(bed.ratingCalls.count == 0)
        #expect(bed.delivered.count == 0)
    }

    /// Die Prüfung steht vor jedem Abruf, nicht nur vor dem ersten.
    @Test func aStageThatTurnsInactiveBeforeTheRatingsFetchesNoRatingsAndWritesNothing() async throws {
        let bed = try Bed()
        bed.activeAnswers = 3  // Einstieg, TMDB vor und nach dem Platz ja, Wertungen nein
        await bed.run()
        #expect(bed.fake.requestCount > 0)
        #expect(bed.ratingCalls.count == 0)
        #expect(bed.delivered.count == 0)
        // Der nächste Auftritt holt die Wertungen und zeigt alles, ohne TMDB erneut zu fragen.
        let tmdb = bed.fake.requestCount
        bed.activeAnswers = nil
        await bed.run()
        #expect(bed.fake.requestCount == tmdb)
        #expect(bed.ratingCalls.count == 1)
        #expect(bed.delivered.count == 1)
    }

    @Test func aWeakMatchNeverAsksMDBList() async throws {
        let bed = try Bed(weak: true)
        await bed.run()
        #expect(bed.fake.requestCount > 0)
        #expect(bed.ratingCalls.count == 0)
        #expect(bed.delivered.count == 1, "die Folie zeigt, was TMDB geliefert hat")
    }

    @Test func aDisconnectedServiceIsNeverAsked() async throws {
        let bed = try Bed(connected: false)
        await bed.run()
        #expect(bed.ratingCalls.count == 0)
    }

    @Test func aNewKeyGenerationAsksMDBListAgainButNotTMDB() async throws {
        let bed = try Bed()
        await bed.run(generation: 0)
        let tmdb = bed.fake.requestCount
        await bed.run(generation: 1)
        #expect(bed.fake.requestCount == tmdb)
        #expect(bed.panelCalls.count == 1)
    }

    @Test func aCancelledRunLeavesItsPlaceForTheNextShowing() async throws {
        let bed = try Bed()
        let task = Task { await bed.run() }
        task.cancel()
        await task.value
        #expect(bed.delivered.count == 0, "ein abgebrochener Lauf schreibt nichts")
        await bed.run()
        #expect(bed.ratingCalls.count == 1, "der nächste Auftritt holt nach")
        #expect(bed.delivered.count == 1)
    }

    // MARK: - Schreibstelle und Nachfolger

    /// Die Schreibstelle bekommt eine lebende Zulassung: Wird die Bühne nach dem Start der Neuauswertung inaktiv,
    /// lehnt sie ab (`reresolveHeroSlide` prüft sie unmittelbar vor der Zuweisung).
    @Test func theWritePermitFollowsTheStageUntilTheAssignment() async throws {
        let bed = try Bed()
        await bed.run()
        let isCurrent = try #require(bed.lastIsCurrent)
        #expect(isCurrent())
        bed.activeAnswers = 0
        #expect(!isCurrent(), "inaktive Bühne: keine Zuweisung mehr")
    }

    /// Ein laufender Platz hält den Nachfolger an, bis der Vorgänger endet; gibt er ihn zurück (abgebrochen), bekommt
    /// ihn der Nachfolger, hat er geholt, ist nichts mehr zu tun.
    @Test func aSuccessorWaitsForARunningClaimAndThenTakesOrSkipsIt() async {
        let ledger = HomeStageFetchLedger()
        guard case .granted(let first) = await ledger.claim("k") else { Issue.record("erster Platz"); return }
        let successor = Task { await ledger.claim("k") }
        await Task.yield()
        ledger.release("k", token: first)
        guard case .granted(let second) = await successor.value else { Issue.record("Nachfolger übernimmt"); return }
        let third = Task { await ledger.claim("k") }
        await Task.yield()
        ledger.finish("k", token: second)
        #expect(await third.value == .done)
        ledger.release("k", token: first)
        #expect(await ledger.claim("k") == .done, "eine fremde Marke ändert nichts")
    }

    /// Der Vorgänger wird abgebrochen, während TMDB noch antwortet; dieselbe Folie erscheint erneut, bevor er endet.
    /// Der Nachfolger wartet, holt die Wertungen und zeigt die Folie — ohne doppelten Wertungsabruf.
    @Test func aRunCancelledMidRequestHandsOverToTheNextShowing() async throws {
        let bed = try Bed()
        let gate = StageRequestGate()
        bed.fake.onRequest { _ in await gate.pass() }
        await gate.close()
        let old = Task { await bed.run() }
        for _ in 0..<400 where bed.fake.requestCount == 0 { try await Task.sleep(for: .milliseconds(10)) }
        old.cancel()
        let next = Task { await bed.run() }
        await gate.open()
        await old.value
        await next.value
        #expect(bed.ratingCalls.count == 1)
        #expect(bed.delivered.count == 1, "nur der Nachfolger schreibt")
    }

    // MARK: - Voraussetzungen

    @Test func everyMissingConditionMakesTheStageInactive() {
        let active = HomeStageGate(
            isOnScreen: true, isAppeared: true, isForeground: true, isInteractive: true, isUncovered: true,
            isDataPermitted: true
        )
        #expect(active.isActive)
        let paths: [WritableKeyPath<HomeStageGate, Bool>] = [
            \.isOnScreen, \.isAppeared, \.isForeground, \.isInteractive, \.isUncovered, \.isDataPermitted
        ]
        for path in paths {
            var gate = active
            gate[keyPath: path] = false
            #expect(!gate.isActive, "\(path) fehlt")
        }
        #expect(!HomeStageGate().isActive, "Grundzustand ist inaktiv")
    }
}

// MARK: - Prüfstand

extension StartStageEnrichmentHostedTests {
    private final class Keychain: CredentialStoring, @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [UUID: Data] = [:]
        /// Gesperrt: keine Aussage darüber, ob etwas da ist.
        let isLocked = Outage()
        func save(credentialRef: UUID, secret: Data) throws { lock.withLock { storage[credentialRef] = secret } }
        func load(credentialRef: UUID) throws -> Data {
            if isLocked.isOn { throw KeychainCredentialStoreError.unavailable(-25_308) }
            return try lock.withLock {
                guard let data = storage[credentialRef] else { throw KeychainCredentialStoreError.notFound }
                return data
            }
        }
        func delete(credentialRef: UUID) { lock.withLock { _ = storage.removeValue(forKey: credentialRef) } }
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func increment() { lock.withLock { value += 1 } }
    }

    /// Schaltet Anbieter und MDBList auf „offline“.
    final class Outage: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isOn: Bool {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }

    private struct Panel: MetadataProvider {
        let calls: Counter
        let base: ItemMetadata
        let outage: Outage
        func metadata(for streamID: String, source: SourceSnapshot) async throws -> ItemMetadata {
            calls.increment()
            if outage.isOn { throw URLError(.notConnectedToInternet) }
            return base
        }
    }

    private static let trustedPanel = ItemMetadata(
        title: "The Matrix", posterURL: nil, plot: nil, year: 1999, rating: nil, genre: nil,
        durationSeconds: nil, tmdbID: nil
    )
    /// Ohne Jahr und Kennung: die Zuordnung über den Namen bleibt schwach.
    private static let weakPanel = ItemMetadata(
        title: "Weak Match", posterURL: nil, plot: nil, year: nil, rating: nil, genre: nil,
        durationSeconds: nil, tmdbID: nil
    )

    @MainActor final class Bed {
        let fake: TMDBHostedFake
        let panelCalls = Counter()
        let ratingCalls = Counter()
        let delivered = Counter()
        let enriched = Counter()
        let outage = Outage()
        let ratingsOutage = Outage()
        let keychainLock: Outage
        let isUnknownToMDBList = Outage()
        let mdblistIgnoresOutage = Outage()
        let waited = Counter()
        /// Um so viel geht die Uhr des Wertungsdienstes vor.
        let clockAhead = Counter()
        let ledger: HomeStageFetchLedger
        let store: TMDBTitleStore
        let ratings: MDBListService
        let flow: MovieEnrichmentFlow
        let sourceID: UUID
        let title: String
        let year: Int?
        /// Wie oft „Bühne aktiv“ noch mit Ja antwortet; `nil` heißt immer.
        var activeAnswers: Int?
        /// Die Zulassung, die der letzte Lauf an die Schreibstelle gegeben hat.
        var lastIsCurrent: (@MainActor () -> Bool)?

        init(weak: Bool = false, connected: Bool = true, ledger: HomeStageFetchLedger = HomeStageFetchLedger()) throws {
            self.ledger = ledger
            title = weak ? "Weak Match" : "The Matrix"
            year = weak ? nil : 1999
            fake = TMDBHostedFake(.init(weak ? 200 : 169, title, year: 1999))
            store = TMDBTitleStore.make(modelContainer: try ModelContainerFactory.makeInMemoryContainer())
            let keychain = Keychain()
            keychainLock = keychain.isLocked
            if connected { try keychain.save(credentialRef: MDBListKeyConfiguration.keyRef, secret: Data(stageRatingsKey.utf8)) }
            let (unknown, ignores) = (isUnknownToMDBList, mdblistIgnoresOutage)
            let (calls, outage, ratingsOutage, waited) = (ratingCalls, outage, ratingsOutage, waited)
            let transport = MDBListTransport { url in
                if url.path.hasPrefix("/tmdb/") { calls.increment() }
                if (outage.isOn && !ignores.isOn) || ratingsOutage.isOn { throw URLError(.notConnectedToInternet) }
                return MDBListTransport.Response(
                    statusCode: unknown.isOn ? 404 : 200, data: Data(stageRatingsJSON.utf8), rateLimitLimit: 1_000, rateLimitRemaining: 900,
                    rateLimitReset: Int(Date().timeIntervalSince1970) + 3_600
                )
            }
            nonisolated(unsafe) let defaults = UserDefaults(suiteName: "StartStageEnrichment.\(UUID().uuidString)") ?? .standard
            ratings = MDBListService(
                modelContainer: try ModelContainerFactory.makeInMemoryContainer(), defaults: defaults,
                transport: transport, keyStore: keychain,
                clock: MDBListClock(
                    wall: { Date() },
                    monotonic: { [clockAhead] in ProcessInfo.processInfo.systemUptime + Double(clockAhead.count) * 60 },
                    sleep: { if $0 > 0 { waited.increment() } }
                )
            )
            let source = SourceSnapshot(id: UUID(), kind: .xtream, displayName: "Test", credentialRef: UUID(), createdAt: Date())
            sourceID = source.id
            let fake = fake
            flow = MovieEnrichmentFlow(
                base: Panel(calls: panelCalls, base: weak ? StartStageEnrichmentHostedTests.weakPanel
                    : StartStageEnrichmentHostedTests.trustedPanel, outage: outage),
                store: store, makeAccess: { fake.access }, rejectionMemo: nil,
                catalogTitle: title, streamID: "1", source: source, contentLanguage: .german
            )
        }

        /// Die Zeile, die eine Karte hinterlässt: Werk und Jahr, ohne reiche Angaben.
        func storeKnownRow() async throws {
            try await store.store(
                TMDBTitleDetails(
                    tmdbID: 169, mediaType: .movie, posterURL: nil, plotDeu: nil, plotEng: nil, genre: nil, year: 1999,
                    rating: nil, voteCount: 0, matchedTitle: title, hasFullDetails: false
                ),
                searchKey: try #require(TitleSearchKey.make(title: title, mediaType: .movie, year: 1999)),
                alternateSearchKey: try #require(EnrichmentIdentity(title: title, mediaType: .movie)).searchKey
            )
        }

        func run(slide: String = "a", occasion: HomeStageLoadOccasion = .shown, generation: Int = 0) async {
            let store = store
            let sourceID = sourceID
            let title = title
            let year = year
            let delivered = delivered
            let enriched = enriched
            await HomeStageEnrichment(
                slideID: slide, occasion: occasion, keyGeneration: generation, flow: flow, ratings: ratings,
                ledger: ledger,
                knownMatch: { [title] in
                    guard let identity = EnrichmentIdentity(title: title, mediaType: .movie) else { return nil }
                    return await TMDBEnrichment.cachedMatch(
                        for: identity, detailTitle: title, year: year, store: store, language: .german
                    )
                },
                isActive: { [self] in
                    guard let left = activeAnswers else { return true }
                    activeAnswers = left - 1
                    return left > 0
                },
                hasRichDetail: { match in
                    await (try? store.cachedRichDetail(
                        tmdbID: match.details.tmdbID, mediaType: match.details.mediaType, sourceID: sourceID
                    )) != nil
                },
                didEnrich: { _ in enriched.increment() },
                deliver: { [self] isCurrent in
                    lastIsCurrent = isCurrent
                    delivered.increment()
                }
            ).run()
        }
    }
}

extension StartStageEnrichmentHostedTests {
    /// Die Schreibstelle der Folie selbst. Die Zulassung wird genau einmal gelesen, unmittelbar vor
    /// dem Zusammensetzen; ohne sie, ohne die Folie oder mit überholten Anbieterwerten entsteht keine Folie. Mit ihr
    /// trägt die Folie die Auswertung.
    @Test func theSlideIsOnlyWrittenWithAPermitAndTheResolvedProviderValues() throws {
        let channel = CachedChannel(streamID: "a", name: "Film a", logoURL: nil, kind: .vod, sourceID: UUID())
        let item = CatalogItem(title: "Film a", year: "", genre: "", kind: .film, gradientTop: .gray, gradientBottom: .black)
        let slides = [HomeContent.HeroSlide(id: "a", content: .movie(channel), item: item)]
        var fields = HeroStageFields(title: "The Matrix")
        fields.runtimeMinutes = 136
        fields.ageRatingText = "16"
        fields.externalRatingsGeneration = 3
        let resolved = slides[0].providerValues
        var reads = 0
        func replace(
            id: String = "a", provider: HeroProviderValues = resolved, permitted: Bool
        ) -> (index: Int, slide: HomeContent.HeroSlide)? {
            slides.resolvedReplacement(
                for: id, fields: fields, resolvedWith: provider, loadsBackdrops: false,
                isPermitted: { reads += 1; return permitted }
            )
        }

        #expect(replace(permitted: false) == nil, "ohne Zulassung keine Folie")
        #expect(reads == 1)
        var changed = resolved
        changed.runtimeSeconds = 60
        #expect(replace(provider: changed, permitted: true) == nil, "überholte Anbieterwerte")
        #expect(replace(id: "weg", permitted: true) == nil, "Folie nicht mehr da")

        let written = try #require(replace(permitted: true))
        #expect(written.index == 0)
        #expect(written.slide.item.title == "The Matrix")
        #expect(written.slide.runtimeMinutes == 136 && written.slide.ageRatingText == "16")
        #expect(written.slide.externalRatingsGeneration == 3)
    }
}

import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVDesignSystem
import IPTVModels
import IPTVSync
@testable import IPTVMetadata
@testable import IPTVPlayer_iOS

private let ratingsTestKey = "abcdefghijklmnopqrstuvwxy"
private let ratingsTestJSON = #"""
{"title":"Erfunden","year":1999,"ratings":[{"source":"imdb","value":8.7,"score":87,"votes":2295595,"url":172},
{"source":"tomatoes","value":83,"score":83,"votes":209,"url":"/m","fresh":1}],"streams":[]}
"""#

/// B-909 PR 3 (Plan 10, 17 Punkt 1, 2, 3, 13): Die Verdrahtung der Detailseiten mit dem **echten**
/// `MDBListService` und einem eingespeisten Transport — gezählt werden die Abrufe: warmer Besuch 0, kalter 1,
/// schwache Zuordnung 0, nicht verbunden 0, Schlüsselwechsel ein eigener Lauf.
@Suite @MainActor struct DetailRatingsLoadingHostedTests {
    private final class Keychain: CredentialStoring, @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [UUID: Data] = [:]
        func save(credentialRef: UUID, secret: Data) throws { lock.withLock { storage[credentialRef] = secret } }
        func load(credentialRef: UUID) throws -> Data {
            try lock.withLock {
                guard let data = storage[credentialRef] else { throw KeychainCredentialStoreError.notFound }
                return data
            }
        }
        func delete(credentialRef: UUID) { lock.withLock { _ = storage.removeValue(forKey: credentialRef) } }
        func put(_ key: String?) {
            lock.withLock { storage[MDBListKeyConfiguration.keyRef] = key.map { Data($0.utf8) } }
        }
    }

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: [URL] = []
        func add(_ url: URL) { lock.withLock { urls.append(url) } }
        var titles: Int { lock.withLock { urls.filter { $0.path.hasPrefix("/tmdb/") }.count } }
    }

    /// Ein Tor für den Transport: geschlossen hält es Antworten an, bis der Test sie freigibt.
    private actor Gate {
        private var isOpen = true
        private var waiters: [CheckedContinuation<Void, Never>] = []
        func close() { isOpen = false }
        func release() {
            isOpen = true
            waiters.forEach { $0.resume() }
            waiters = []
        }
        func pass() async {
            guard !isOpen else { return }
            await withCheckedContinuation { waiters.append($0) }
        }
    }

    /// Ein Reservierungs-Kasten, aus dem `Binding`s entstehen (wie `@State` im Screen).
    private final class Box<Value> {
        var value: Value
        init(_ value: Value) { self.value = value }
        var binding: Binding<Value> { Binding(get: { self.value }, set: { self.value = $0 }) }
    }

    private struct ScreenOrder {
        var owner = "A"
        var loadKey = "0"
        var generation = 0
    }

    private struct Bed: @unchecked Sendable {
        let service: MDBListService
        let calls = Calls()
        let keychain = Keychain()
        let state = Box(DetailRatingsState.empty)
        /// Der Treffer, den die „Seite“ gerade hält (`tmdbState?.match`).
        let screenMatch = Box<TMDBMatch?>(nil)
        fileprivate let gate = Gate()

        init(connected: Bool = true) throws {
            let suite = "DetailRatingsLoadingHostedTests.\(UUID().uuidString)"
            nonisolated(unsafe) let defaults = UserDefaults(suiteName: suite) ?? .standard
            keychain.put(connected ? ratingsTestKey : nil)
            let calls = calls
            let gate = gate
            let transport = MDBListTransport { url in
                calls.add(url)
                await gate.pass()
                let data = Data(ratingsTestJSON.utf8)
                return MDBListTransport.Response(
                    statusCode: 200, data: data, rateLimitLimit: 1_000, rateLimitRemaining: 900,
                    rateLimitReset: Int(Date().timeIntervalSince1970) + 3_600
                )
            }
            service = MDBListService(
                modelContainer: try ModelContainerFactory.makeInMemoryContainer(), defaults: defaults,
                transport: transport, keyStore: keychain
            )
        }

        /// Der Auftrag der „Seite“ von jetzt; ein Test stellt ihn um, bevor ein Nachfolger etwas geschrieben hat.
        let screenRun = Box(ScreenOrder())
        let drawn = DetailDrawnTitle()

        @MainActor func context() -> DetailRatingsContext {
            let owner = screenRun.value.owner
            let drawn = drawn
            drawn.note(owner)
            return DetailRatingsContext(service: service, state: state.binding, drawn: drawn, owner: owner, readRun: { run() })
        }

        func run() -> DetailRatingsRunID {
            let screen = screenRun.value
            return runID(owner: screen.owner, match: screenMatch.value, generation: screen.generation, loadKey: screen.loadKey)
        }

        /// Wartet, bis der Transport einen Titelabruf angenommen hat (er hängt dann am geschlossenen Tor).
        func waitForTitleCall() async throws {
            for _ in 0..<400 where calls.titles == 0 { try await Task.sleep(for: .milliseconds(10)) }
            #expect(calls.titles == 1, "der Abruf hängt am Tor")
        }

        /// Wie im Screen: Die Zuordnung zieht den Nachweis synchron nach, der Wertungslauf hängt an ihr.
        @MainActor func finish(owner: String = "A", match: TMDBMatch?, generation: Int = 0) async {
            assign(match, owner: owner, generation: generation)
            await DetailRatingsLoading.load(run(), in: context(), releaseYear: 1999)
        }

        @MainActor func assign(_ match: TMDBMatch?, owner: String = "A", generation: Int = 0) {
            screenMatch.value = match
            screenRun.value.owner = owner
            screenRun.value.generation = generation
            DetailRatingsLoading.rebind(context(), releaseYear: 1999)
        }

        func runID(owner: String = "A", match: TMDBMatch?, generation: Int = 0, loadKey: String = "0") -> DetailRatingsRunID {
            DetailRatingsRunID(owner: owner, loadKey: loadKey, keyGeneration: generation, match: match)
        }

        func isReady(_ match: TMDBMatch?, owner: String = "A", generation: Int = 0) -> Bool {
            state.value.isReady(for: runID(owner: owner, match: match, generation: generation))
        }

        /// Der Wertungslauf, wie ihn ein Schlüsselwechsel neu auslöst (gleicher Treffer, neue Generation).
        @MainActor func keyChanged(to generation: Int) async {
            screenRun.value.generation = generation
            await DetailRatingsLoading.load(run(), in: context(), releaseYear: 1999)
        }
    }

    private func drawnA() -> DetailDrawnTitle {
        let drawn = DetailDrawnTitle()
        drawn.note("A")
        return drawn
    }

    private func match(_ quality: TMDBMatchQuality, id: Int = 603) -> TMDBMatch {
        TMDBMatch(details: TMDBTitleDetails(tmdbID: id, mediaType: .movie, year: 1999), quality: quality)
    }

    @Test func aColdVisitFetchesOnceAndShowsTheRatingsOfThatTitleOnly() async throws {
        let bed = try Bed()
        await bed.finish(match: match(.trusted))
        #expect(bed.calls.titles == 1)
        #expect(bed.state.value.ratings(for: "A")?.imdb?.value == 8.7)
        #expect(bed.state.value.ratings(for: "B") == nil, "ein anderer Titel sieht die Wertungen nicht")
        #expect(bed.isReady(match(.trusted)), "der Lauf ist beantwortet")
    }

    @Test func aWarmVisitFetchesNothingAndTheStoredReadNeedsNoNetwork() async throws {
        let bed = try Bed()
        await bed.finish(match: match(.trusted))
        await bed.finish(match: match(.trusted))
        #expect(bed.calls.titles == 1, "zweiter Besuch: Speicher, kein Abruf")
        // Früh und ohne Netz (Plan 17 Punkt 3): eine neue Seite liest den Speicher sofort.
        let fresh = Box(DetailRatingsState.empty)
        let trusted = match(.trusted)
        let context = DetailRatingsContext(
            service: bed.service, state: fresh.binding, drawn: drawnA(), owner: "A", readRun: { bed.runID(match: trusted) }
        )
        await DetailRatingsLoading.adoptStored(context, releaseYear: 1999)
        #expect(fresh.value.ratings(for: "A")?.rottenTomatoes == 83)
        #expect(bed.calls.titles == 1)
    }

    @Test func aWeakMatchNeverCallsAndShowsNothing() async throws {
        let bed = try Bed()
        await bed.finish(match: match(.weak))
        #expect(bed.calls.titles == 0)
        #expect(bed.state.value.ratings(for: "A") == nil)
    }

    @Test func withoutAConnectionThereIsNoCallAndNothingToWaitFor() async throws {
        let bed = try Bed(connected: false)
        await bed.finish(match: match(.trusted))
        #expect(bed.calls.titles == 0)
        #expect(bed.state.value.ratings(for: "A") == nil)
        #expect(bed.isReady(match(.trusted)), "der Stern erscheint mit dem Kopf, wie ohne die Funktion")
    }

    /// Wann der Kopf auf MDBList wartet: nur beim ersten unbeantworteten Lauf eines vertrauenswürdigen Treffers.
    @Test func theHeadWaitsOnlyForAnUnansweredTrustedMatch() async throws {
        let bed = try Bed()
        #expect(bed.isReady(nil) && bed.isReady(match(.weak)), "nichts abzurufen")
        #expect(!bed.isReady(match(.trusted)))
        await bed.gate.close()
        let run = Task { await bed.finish(match: match(.trusted)) }
        try await bed.waitForTitleCall()
        #expect(!bed.isReady(match(.trusted)), "der Abruf läuft")
        await bed.gate.release()
        await run.value
        #expect(bed.isReady(match(.trusted)))
        #expect(!bed.isReady(match(.trusted, id: 604)), "ein anderer Treffer ist unbeantwortet")
        #expect(!bed.isReady(match(.trusted), generation: 1), "ein neuer Schlüssel ist unbeantwortet")
        #expect(!bed.isReady(match(.trusted), owner: "B"), "ein anderer Titel ist unbeantwortet")
    }

    /// Ein abgebrochener Lauf (Titel- oder Trefferwechsel) zeigt nichts und gilt nicht als beantwortet.
    @Test func aCancelledRunLeavesNothingBehind() async throws {
        let bed = try Bed()
        await bed.gate.close()
        let run = Task { await bed.finish(match: match(.trusted)) }
        try await bed.waitForTitleCall()
        run.cancel()
        await bed.gate.release()
        await run.value
        #expect(bed.state.value.ratings(for: "A") == nil)
        #expect(!bed.isReady(match(.trusted)))
    }

    /// Ein gespeicherter, veralteter Stand genügt dem Kopf sofort; die frische Antwort kommt in den Speicher.
    @Test func aStoredValueIsEnoughToShowTheHead() async throws {
        let bed = try Bed()
        await bed.finish(match: match(.trusted))
        let fresh = Box(DetailRatingsState.empty)
        let trusted = match(.trusted)
        let context = DetailRatingsContext(service: bed.service, state: fresh.binding, drawn: drawnA(), owner: "A", readRun: { bed.runID(match: trusted) })
        await DetailRatingsLoading.adoptStored(context, releaseYear: 1999)
        #expect(fresh.value.isReady(for: bed.runID(match: trusted)))
    }

    @Test func withoutTheServiceThereIsNothingToWaitFor() async {
        let state = Box(DetailRatingsState.empty)
        let trusted = match(.trusted)
        let id = DetailRatingsRunID(owner: "A", loadKey: "0", keyGeneration: 0, match: trusted)
        let context = DetailRatingsContext(service: nil, state: state.binding, drawn: drawnA(), owner: "A", readRun: { id })
        await DetailRatingsLoading.load(id, in: context, releaseYear: nil)
        #expect(state.value.isReady(for: id))
    }

    @Test func aKeyChangeRunsItsOwnRatingsRunAndNotTheMainRun() async throws {
        let bed = try Bed(connected: false)
        await bed.finish(match: match(.trusted), generation: 0)
        #expect(bed.calls.titles == 0)
        // Der Schlüssel kommt an: eigener Lauf, ein Abruf, der Hauptversuch ist nicht beteiligt.
        bed.keychain.put(ratingsTestKey)
        await bed.service.reconcile()
        await bed.keyChanged(to: 1)
        #expect(bed.calls.titles == 1)
        #expect(bed.state.value.ratings(for: "A")?.imdb?.value == 8.7)
        #expect(bed.isReady(match(.trusted), generation: 1))
        // Ein zweiter Lauf unter derselben Generation findet den frischen Stand im Speicher.
        await bed.keyChanged(to: 1)
        #expect(bed.calls.titles == 1)
    }

    @Test func aKeyChangeForAnotherTitleDoesNothing() async throws {
        let bed = try Bed()
        await bed.finish(owner: "A", match: match(.trusted), generation: 0)
        bed.screenMatch.value = nil // B ist noch nicht zugeordnet
        bed.screenRun.value.owner = "B"
        await bed.keyChanged(to: 5)
        #expect(bed.calls.titles == 1)
    }

    @Test func disconnectingRemovesTheShownRatings() async throws {
        let bed = try Bed()
        await bed.finish(match: match(.trusted), generation: 0)
        #expect(bed.state.value.ratings(for: "A") != nil)
        _ = await bed.service.disconnect()
        await bed.keyChanged(to: 1)
        #expect(bed.state.value.ratings(for: "A") == nil)
    }

}

/// Verspätete Antworten und der Offline-Kopf.
extension DetailRatingsLoadingHostedTests {
    // MARK: - Verspätete Wertungen

    @Test func aMatchChangingDuringTheFetchHidesTheOldChips() async throws {
        let bed = try Bed()
        await bed.gate.close()
        let run = Task { await bed.finish(match: match(.trusted, id: 603)) }
        try await bed.waitForTitleCall()
        // Der Hauptlauf ordnet inzwischen einen anderen Titel zu.
        bed.assign(match(.trusted, id: 604))
        await bed.gate.release()
        await run.value
        #expect(bed.state.value.ratings(for: "A") == nil, "Kapseln des alten Treffers erscheinen nicht")
    }

    @Test func aDiscardedMatchLeavesTheRowEmptyAfterALateAnswer() async throws {
        let bed = try Bed()
        await bed.gate.close()
        let run = Task { await bed.finish(match: match(.trusted)) }
        try await bed.waitForTitleCall()
        bed.assign(nil)
        await bed.gate.release()
        await run.value
        #expect(bed.state.value.ratings(for: "A") == nil)
    }

    @Test func aTitleVisitLeftAndReenteredWithAnotherMatchIgnoresTheOldAnswer() async throws {
        // A → B → A: Während A abruft, wechselt der Screen zu B und kehrt mit einem anderen Treffer zurück.
        let bed = try Bed()
        await bed.gate.close()
        let run = Task { await bed.finish(owner: "A", match: match(.trusted, id: 603)) }
        try await bed.waitForTitleCall()
        bed.assign(match(.trusted, id: 700), owner: "B")
        bed.assign(match(.trusted, id: 605), owner: "A")
        await bed.gate.release()
        await run.value
        #expect(bed.state.value.ratings(for: "A") == nil)
        #expect(bed.state.value.ratings(for: "B") == nil)
    }

    @Test func theSeparateKeyRunNeverShowsAnAnswerForADiscardedMatch() async throws {
        let bed = try Bed(connected: false)
        await bed.finish(match: match(.trusted), generation: 0)
        bed.keychain.put(ratingsTestKey)
        await bed.service.reconcile()
        await bed.gate.close()
        let run = Task { await bed.keyChanged(to: 1) }
        try await bed.waitForTitleCall()
        // Der Hauptlauf verwirft den Treffer; die Auslöse-Identität des eigenen Laufs ändert sich damit.
        let before = bed.runID(match: bed.screenMatch.value, generation: 1)
        bed.assign(nil, generation: 1)
        #expect(bed.runID(match: bed.screenMatch.value, generation: 1) != before)
        await bed.gate.release()
        await run.value
        #expect(bed.state.value.ratings(for: "A") == nil)
    }

    /// Was einen laufenden Auftrag ersetzt. Jeder Fall wird nur am Screen umgestellt: kein Abbruch, und der Nachfolger hat noch
    /// nichts geschrieben — das Fenster, bevor SwiftUI den Lauf ersetzt.
    enum Replacement: CaseIterable { case retry, keyChange, title, match }

    @Test(arguments: Replacement.allCases)
    func aLateAnswerOfAReplacedOrderNeitherShowsNorSettles(replacement: Replacement) async throws {
        let bed = try Bed()
        await bed.gate.close()
        let old = bed.runID(match: match(.trusted))
        let run = Task { await bed.finish(match: match(.trusted)) }
        try await bed.waitForTitleCall()
        switch replacement {
        case .retry: bed.screenRun.value.loadKey = "1"
        case .keyChange: bed.screenRun.value.generation = 1
        case .title: bed.drawn.note("B") // die Kopie der Ansicht liest weiter A, wie in der App
        case .match: bed.screenMatch.value = match(.trusted, id: 604)
        }
        await bed.gate.release()
        await run.value
        #expect(bed.state.value.ratings(for: "A") == nil && bed.state.value.ratings(for: "B") == nil, "\(replacement)")
        #expect(!bed.state.value.isReady(for: bed.run()), "\(replacement): der neue Auftrag ist unbeantwortet")
        #expect(!bed.state.value.isReady(for: old), "\(replacement): auch der alte ist nicht beantwortet")
    }

    /// Zwischen Übernahme des neuen Schlüssels und Antwort gilt die alte Reihe nicht als dessen Wertung.
    @Test(arguments: [true, false])
    func theRowOfTheOldKeyIsNoAnswerForTheNewOne(staysConnected: Bool) async throws {
        let bed = try Bed()
        await bed.finish(match: match(.trusted))
        #expect(bed.state.value.ratings(for: bed.run()) != nil)
        // Neuer Schlüssel: Der Nachweis wechselt zuerst, gelesen ist noch nichts.
        bed.assign(match(.trusted), generation: 1)
        #expect(bed.state.value.ratings(for: bed.run()) == nil)
        #expect(!bed.state.value.isReady(for: bed.run()), "der Kopf darf die alte Reihe nicht festschreiben")
        if !staysConnected { _ = await bed.service.disconnect() }
        await bed.keyChanged(to: 1)
        #expect(bed.state.value.isReady(for: bed.run()))
        #expect((bed.state.value.ratings(for: bed.run()) != nil) == staysConnected)
    }

    /// Ein vor seinem ersten Schritt ersetzter Auftrag fragt nichts.
    @Test(arguments: Replacement.allCases)
    func aReplacedOrderNeverLeavesTheDevice(replacement: Replacement) async throws {
        let bed = try Bed()
        bed.screenMatch.value = match(.trusted)
        let old = bed.run()
        let context = bed.context()
        switch replacement {
        case .retry: bed.screenRun.value.loadKey = "1"
        case .keyChange: bed.screenRun.value.generation = 1
        case .title: bed.drawn.note("B") // die Kopie der Ansicht liest weiter A, wie in der App
        case .match: bed.screenMatch.value = match(.trusted, id: 604)
        }
        await DetailRatingsLoading.load(old, in: context, releaseYear: 1999)
        #expect(bed.calls.titles == 0)
        #expect(bed.state.value == .empty)
    }

    /// Der Offline-Kopf liest nur den Speicher und wartet auf nichts.
    @Test func anOrderWithoutFetchReadsOnlyTheStore() async throws {
        let bed = try Bed()
        let offline = DetailRatingsRunID(owner: "A", loadKey: "0", keyGeneration: 0, match: match(.trusted), mayFetch: false)
        let context = DetailRatingsContext(service: bed.service, state: bed.state.binding, drawn: drawnA(), owner: "A", readRun: { offline })
        await DetailRatingsLoading.load(offline, in: context, releaseYear: nil)
        #expect(bed.calls.titles == 0)
        #expect(bed.state.value.isReady(for: offline))
    }

    @Test func theRunIdentityChangesWithTitleAttemptKeyAndMatch() async throws {
        let bed = try Bed()
        let base = bed.runID(match: match(.trusted, id: 603))
        #expect(bed.runID(match: match(.trusted, id: 603)) == base)
        #expect(bed.runID(match: match(.trusted, id: 604)) != base)
        #expect(bed.runID(match: match(.weak, id: 603)) != base)
        #expect(bed.runID(owner: "B", match: match(.trusted, id: 603)) != base)
        #expect(bed.runID(match: match(.trusted, id: 603), generation: 1) != base)
        #expect(bed.runID(match: match(.trusted, id: 603), loadKey: "1") != base)
    }

    // MARK: - Offline-Kopf der Xtream-Serie

    private func offlineFlow(store: TMDBTitleStore) -> SeriesEnrichmentFlow {
        SeriesEnrichmentFlow(
            store: store, makeAccess: { nil }, rejectionMemo: nil, catalogTitle: "Breaking Bad", detailTitle: nil,
            detailYear: nil, providerTMDBID: 1_396, sourceID: UUID(), contentLanguage: .german
        )
    }

    @Test func theOfflineHeadShowsStoredRatingsForALocallyTrustedMatchWithoutANetworkCall() async throws {
        let bed = try Bed()
        let tv = TMDBMatch(details: TMDBTitleDetails(tmdbID: 1_396, mediaType: .tv, year: 2008), quality: .trusted)
        await bed.finish(match: tv)
        #expect(bed.calls.titles == 1, "Vorbereitung: der Stand liegt im Speicher")

        let store = TMDBTitleStore.make(modelContainer: try ModelContainerFactory.makeInMemoryContainer())
        let identity = try #require(EnrichmentIdentity(title: "Breaking Bad", mediaType: .tv))
        try await store.store(
            TMDBTitleDetails(
                tmdbID: 1_396, mediaType: .tv, matchedTitle: "Breaking Bad", hasFullDetails: false,
                artworkLanguage: MetadataContentLanguage.german.rawValue
            ),
            searchKey: identity.searchKey
        )
        // Eine frische Seite ohne Folgenliste: nur die Katalogidentität, kein Panel, kein Netz.
        let fresh = Box(DetailRatingsState.empty)
        let pageMatch = Box<TMDBMatch?>(nil)
        let context = DetailRatingsContext(
            service: bed.service, state: fresh.binding, drawn: drawnA(), owner: "A", readRun: { bed.runID(match: pageMatch.value) }
        )
        let known = await offlineFlow(store: store).knownMatch()
        pageMatch.value = known
        await DetailRatingsLoading.adoptStored(context, releaseYear: nil)

        let chips = DetailRatingComposer.chips(
            ratingText: nil, origin: nil, external: fresh.value.ratings(for: bed.runID(match: pageMatch.value))
        )
        #expect(known?.quality == .trusted)
        #expect(!chips.isEmpty, "gespeicherte Kapseln im Offline-Kopf")
        #expect(bed.calls.titles == 1, "null weitere Transportaufrufe")
    }

    @Test func theScreensMatchAloneDecidesWhatIsShownAndWhetherALateAnswerLands() async throws {
        let bed = try Bed()
        await bed.finish(match: match(.trusted, id: 603))
        #expect(bed.state.value.ratings(for: bed.runID(match: match(.trusted, id: 603))) != nil)
        // Die Seite setzt einen anderen Treffer, ohne den Wertungsnachweis nachzuziehen (etwa über die Sitzung).
        bed.screenMatch.value = match(.trusted, id: 604)
        #expect(bed.state.value.ratings(for: bed.runID(match: bed.screenMatch.value)) == nil, "keine Zahlen des vorigen Treffers")
        bed.screenMatch.value = match(.weak, id: 603)
        #expect(bed.state.value.ratings(for: bed.runID(match: bed.screenMatch.value)) == nil, "schwache Zuordnung zeigt nichts")
        // Ein laufender Abruf zum alten Treffer setzt nichts, wenn die Seite inzwischen anders zugeordnet hat.
        await bed.gate.close()
        bed.screenMatch.value = match(.trusted, id: 605)
        let run = Task { await bed.finish(match: match(.trusted, id: 605)) }
        for _ in 0..<400 where bed.calls.titles < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(bed.calls.titles == 2, "der Abruf für 605 hängt am Tor")
        bed.screenMatch.value = match(.trusted, id: 606)
        await bed.gate.release()
        await run.value
        #expect(bed.state.value.ratings(for: "A") == nil, "die späte Antwort für 605 landet nicht")
    }

    @Test func aRebindToAnotherMatchHidesTheShownChipsAtOnce() async throws {
        let bed = try Bed()
        await bed.finish(match: match(.trusted, id: 603))
        #expect(bed.state.value.ratings(for: "A") != nil)
        // Die Seite ordnet sichtbar neu zu — synchron, ohne auf einen Abruf für den neuen Treffer zu warten.
        bed.assign(match(.trusted, id: 604))
        #expect(bed.state.value.ratings(for: "A") == nil, "alte Zahlen verschwinden sofort")
        #expect(bed.state.value.subject(for: "A")?.tmdbID == 604, "der neue Treffer gilt sofort als Nachweis")
        bed.assign(nil)
        #expect(bed.state.value.subject(for: "A") == nil, "ein verworfener Treffer hinterlässt keinen Nachweis")
    }

    @Test func aRebindWithTheSameMatchKeepsTheChips() async throws {
        let bed = try Bed()
        await bed.finish(match: match(.trusted, id: 603))
        let shown = bed.state.value.ratings(for: "A")
        bed.assign(match(.trusted, id: 603))
        #expect(bed.state.value.ratings(for: "A") == shown)
    }

    @Test func aMissingMatchOnALaterOfflineVisitClearsTheShownChips() async throws {
        let bed = try Bed()
        await bed.finish(match: match(.trusted, id: 603))
        #expect(bed.state.value.ratings(for: "A") != nil)
        // Neuer Offline-Versuch desselben Titels ohne verwertbaren lokalen Treffer.
        bed.screenMatch.value = nil
        await DetailRatingsLoading.adoptStored(bed.context(), releaseYear: nil)
        #expect(bed.state.value.ratings(for: "A") == nil)
    }

    @Test func theOfflineHeadStaysAsItWasWithoutALocalMatch() async throws {
        let bed = try Bed()
        await bed.finish(match: TMDBMatch(details: TMDBTitleDetails(tmdbID: 1_396, mediaType: .tv, year: 2008), quality: .trusted))
        let store = TMDBTitleStore.make(modelContainer: try ModelContainerFactory.makeInMemoryContainer())
        let fresh = Box(DetailRatingsState.empty)
        let pageMatch = Box<TMDBMatch?>(nil)
        let context = DetailRatingsContext(
            service: bed.service, state: fresh.binding, drawn: drawnA(), owner: "A", readRun: { bed.runID(match: pageMatch.value) }
        )
        let known = await offlineFlow(store: store).knownMatch()
        pageMatch.value = known
        await DetailRatingsLoading.adoptStored(context, releaseYear: nil)
        #expect(known == nil)
        #expect(fresh.value.ratings(for: "A") == nil)
        let weak = TMDBMatch(details: TMDBTitleDetails(tmdbID: 1_396, mediaType: .tv, year: 2008), quality: .weak)
        pageMatch.value = weak
        await DetailRatingsLoading.adoptStored(context, releaseYear: nil)
        #expect(fresh.value.ratings(for: "A") == nil, "schwacher Treffer: kein gespeicherter Stand")
    }

    // MARK: - Offline-Kopf nur mit Verbindung

    @Test func theOfflineHeadAdoptsALocalMatchOnlyWithAnExistingConnection() async throws {
        #expect(await DetailRatingsLoading.hasConnection(nil) == false, "kein Dienst: Kopf wie vor PR 3")
        let unconnected = try Bed(connected: false)
        #expect(await DetailRatingsLoading.hasConnection(unconnected.service) == false, "ohne Schlüssel: Kopf wie vor PR 3")
        #expect(unconnected.calls.titles == 0, "kein Transportaufruf")
        let connected = try Bed()
        #expect(await DetailRatingsLoading.hasConnection(connected.service))
        // Der Schlüssel wird entfernt: die Verbindung endet, der Kopf fällt zurück.
        connected.keychain.put(nil)
        await connected.service.reconcile()
        #expect(await DetailRatingsLoading.hasConnection(connected.service) == false)
        #expect(connected.calls.titles == 0)
    }
}

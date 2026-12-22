import Foundation
import SwiftUI
import Testing
import IPTVDesignSystem
@testable import IPTVMetadata
import IPTVModels
@testable import IPTVPlayer_iOS

/// B-972 (E4): Die Start-Bühne lädt im Voraus — die erste Folie unter der Startanimation, danach die jeweils nächste.
/// Gezählt wird an den Transporten, was wann hinausgeht, und wie viele Titel es höchstens sind.
@Suite @MainActor struct HomeStagePreloadHostedTests {
    fileprivate typealias Bed = StartStageEnrichmentHostedTests.Bed

    // MARK: - Was ein Vorauslauf holt

    @Test(arguments: [HomeStageLoadOccasion.underLaunchAnimation, .next])
    func aPreloadFetchesOnceWithoutDwellAndTheShownSlideFindsItReady(occasion: HomeStageLoadOccasion) async throws {
        let bed = try Bed()
        await bed.run(occasion: occasion)
        #expect(bed.ratingCalls.count == 1 && bed.panelCalls.count == 1)
        #expect(bed.waited.count == 0, "ein Vorauslauf wartet nicht noch einmal")
        #expect(bed.ledger.preloadedSlides == ["a"], "TMDB und MDBList sind ein Titel")
        let tmdb = bed.fake.requestCount
        await bed.run()
        #expect(bed.fake.requestCount == tmdb && bed.ratingCalls.count == 1 && bed.panelCalls.count == 1)
    }

    @Test func aDisallowedPreloadSendsNothingAndCostsNoPlace() async throws {
        let bed = try Bed()
        bed.activeAnswers = 0
        await bed.run(occasion: .next)
        #expect(bed.panelCalls.count == 0 && bed.fake.requestCount == 0 && bed.ratingCalls.count == 0)
        #expect(bed.ledger.preloadedSlides.isEmpty)
    }

    /// Sperrwechsel, Quellenwechsel und Hintergrund enden alle in derselben Prüfung unmittelbar vor dem Abruf.
    @Test func aPermitLostBetweenTMDBAndMDBListStopsBeforeMDBList() async throws {
        let bed = try Bed()
        bed.activeAnswers = 3
        await bed.run(occasion: .next)
        #expect(bed.fake.requestCount > 0 && bed.ratingCalls.count == 0 && bed.delivered.count == 0)
    }

    @Test func withoutAConnectionMDBListIsNeverAskedAndNoPlaceIsTakenForIt() async throws {
        let bed = try Bed(connected: false)
        await bed.run(occasion: .next)
        #expect(bed.ratingCalls.count == 0)
        #expect(!(await bed.ratings.needsFetch(tmdbID: 169, mediaType: .movie, releaseYear: 1999, quality: .trusted)))
    }

    @Test func aWeakMatchIsNeverPreloadedFromMDBList() async throws {
        let bed = try Bed(weak: true)
        await bed.run(occasion: .next)
        #expect(bed.ratingCalls.count == 0)
    }

    /// Das Werk steht fest, nur Laufzeit und FSK fehlen: TMDB und MDBList warten nicht auf den Anbieter — auch nicht auf
    /// einen, der gar nicht antwortet.
    @Test(arguments: [HomeStageLoadOccasion.underLaunchAnimation, .next, .shown])
    func aKnownTitleNeverWaitsForTheProvider(occasion: HomeStageLoadOccasion) async throws {
        let bed = try Bed()
        try await bed.storeKnownRow()
        bed.outage.isOn = true
        bed.mdblistIgnoresOutage.isOn = true
        await bed.run(occasion: occasion)
        #expect(bed.panelCalls.count == 0)
        #expect(bed.fake.requestCount > 0 && bed.ratingCalls.count == 1 && bed.delivered.count == 1)
        #expect(bed.enriched.count == 1)
    }

    // MARK: - Deckel

    @Test func theSeventhTitleIsNotPreloadedButStillLoadsWhenShown() async throws {
        let ledger = HomeStageFetchLedger()
        for index in 0..<HomeStageFetchLedger.preloadLimit { #expect(ledger.bookPreload("tmdb:\(index)", of: "\(index)")) }
        let bed = try Bed(ledger: ledger)
        #expect(!ledger.admitsPreload(of: "a"))
        await bed.run(occasion: .next)
        #expect(bed.panelCalls.count == 0 && bed.fake.requestCount == 0 && bed.ratingCalls.count == 0)
        #expect(ledger.preloadedSlides.count == HomeStageFetchLedger.preloadLimit)
        #expect(ledger.admitsPreload(of: "0"), "ein schon gezählter Titel darf seinen zweiten Dienst fragen")
        await bed.run()
        #expect(bed.ratingCalls.count == 1, "die sichtbare Folie braucht keinen Vorausplatz")
    }

    @Test func aStoredTitleCostsNoPlace() async throws {
        let bed = try Bed()
        await bed.run()
        await bed.run(slide: "b", occasion: .next)
        #expect(bed.ledger.preloadedSlides.isEmpty, "alles gespeichert: kein Abruf, kein Platz")
        #expect(bed.ratingCalls.count == 1 && bed.panelCalls.count == 1)
    }

    // MARK: - Offline und Abbruch

    /// Scheitert der Vorausabruf, versucht es die Bühne nicht noch einmal im Voraus — die sichtbare Folie schon.
    @Test(arguments: [HomeStageLoadOccasion.underLaunchAnimation, .next])
    func afterAFailedPreloadOnlyTheShownSlideTriesAgain(occasion: HomeStageLoadOccasion) async throws {
        let bed = try Bed()
        bed.outage.isOn = true
        await bed.run(occasion: occasion)
        await bed.run(occasion: occasion)
        #expect(bed.panelCalls.count == 1)
        #expect(bed.ratingCalls.count == 0)
        bed.outage.isOn = false
        await bed.run()
        #expect(bed.panelCalls.count == 2 && bed.ratingCalls.count == 1 && bed.delivered.count >= 1)
    }

    /// TMDB oder MDBList antworten im Voraus nicht: genau ein sichtbarer Versuch, danach keiner mehr.
    @Test(arguments: [HomeStageLoadOccasion.underLaunchAnimation, .next])
    func anIncompletePreloadGetsExactlyOneShownRetry(occasion: HomeStageLoadOccasion) async throws {
        let bed = try Bed()
        bed.ratingsOutage.isOn = true
        await bed.run(occasion: occasion)
        #expect(bed.ratingCalls.count == 1)
        bed.ratingsOutage.isOn = false
        await bed.run()
        #expect(bed.ratingCalls.count == 1, "die Fehlerpause des Dienstes gilt auch für die sichtbare Folie")
        for _ in 0..<16 { bed.clockAhead.increment() }
        await bed.run()
        #expect(bed.ratingCalls.count == 2, "nach der Pause genau ein neuer Versuch")
        await bed.run()
        #expect(bed.ratingCalls.count == 2)

        let teil = try Bed()
        teil.fake.fail(withStatus: 500)
        await teil.run(occasion: occasion)
        let asked = teil.panelCalls.count
        teil.fake.fail(withStatus: nil)
        await teil.run()
        #expect(teil.panelCalls.count == asked + 1 && teil.ratingCalls.count == 1)
        await teil.run()
        #expect(teil.panelCalls.count == asked + 1)
    }

    /// Die Animation endet, während der Lauf darunter noch auf TMDB wartet: Der sichtbare Lauf übernimmt dessen Ergebnis,
    /// ohne etwas doppelt zu holen.
    @Test func theShownRunWaitsForTheOneUnderTheAnimation() async throws {
        let bed = try Bed()
        let under = Task { await bed.run(occasion: .underLaunchAnimation) }
        let shown = Task { await bed.run() }
        await under.value
        await shown.value
        #expect(bed.panelCalls.count == 1 && bed.ratingCalls.count == 1)
        #expect(bed.waited.count == 0, "der sichtbare Lauf findet alles fertig vor")
    }

    /// Der Schlüsselbund ist beim Erscheinen gerade nicht lesbar: Es geht nichts hinaus, und der Platz bleibt offen. Derselbe
    /// Schlüssel wieder lesbar heißt genau ein Abruf; danach ist Schluss, auch bei „unbekannt“.
    @Test(arguments: [HomeStageLoadOccasion.underLaunchAnimation, .shown])
    func anUnreadableKeychainDoesNotUseUpTheRatingsOfTheSession(occasion: HomeStageLoadOccasion) async throws {
        let bed = try Bed()
        bed.keychainLock.isOn = true
        await bed.run(occasion: occasion)
        await bed.run()
        #expect(bed.ratingCalls.count == 0)
        bed.keychainLock.isOn = false
        await bed.run()
        #expect(bed.ratingCalls.count == 1)
        await bed.run()
        #expect(bed.ratingCalls.count == 1)
        #expect(await bed.ledger.claim("mdblist:a:0") == .done)
    }

    @Test func aTitleUnknownToMDBListIsAskedOnce() async throws {
        let bed = try Bed()
        bed.isUnknownToMDBList.isOn = true
        await bed.run()
        await bed.run()
        #expect(bed.ratingCalls.count == 1)
        #expect(await bed.ledger.claim("mdblist:a:0") == .done)
    }

    /// Ein neuer Schlüssel ist ein neuer Auftrag: Die sichtbare Folie wartet wieder ihre halbe Sekunde, auch wenn der Titel
    /// früher im Voraus geladen wurde.
    @Test func aShownRunUnderANewKeyKeepsItsDwellDespiteAnEarlierPreload() async throws {
        let bed = try Bed()
        bed.ratingsOutage.isOn = true
        await bed.run(occasion: .underLaunchAnimation)
        #expect(bed.ledger.preloadedSlides == ["a"] && bed.waited.count == 0)
        await bed.run(generation: 1)
        #expect(bed.waited.count == 1)
    }

    /// Die Folie wechselt, während ihr Vorausabruf läuft: Der Nachfolger übernimmt und fragt MDBList genau einmal.
    @Test func aPreloadCancelledBySlideChangeHandsOverToTheShownRun() async throws {
        let bed = try Bed()
        let preload = Task { await bed.run(occasion: .next) }
        preload.cancel()
        await preload.value
        #expect(bed.delivered.count == 0)
        await bed.run()
        #expect(bed.ratingCalls.count == 1 && bed.delivered.count == 1)
    }

    // MARK: - Wann geladen werden darf

    @Test func onlyTheLaunchAnimationMayCoverALoadingStage() {
        let covered = HomeStageGate(
            isOnScreen: true, isAppeared: true, isForeground: true, isInteractive: false,
            isUnderLaunchAnimationOnly: true, isUncovered: true, isDataPermitted: true
        )
        #expect(covered.mayLoad && !covered.isActive, "laden ja, drehen nein")
        let paths: [WritableKeyPath<HomeStageGate, Bool>] = [
            \.isOnScreen, \.isAppeared, \.isForeground, \.isUnderLaunchAnimationOnly, \.isUncovered, \.isDataPermitted
        ]
        for path in paths {
            var gate = covered
            gate[keyPath: path] = false
            #expect(!gate.mayLoad, "\(path) fehlt")
        }
        #expect(!HomeStageGate().mayLoad)
        #expect(!EnvironmentValues().isUnderLaunchAnimationOnly, "ohne Ansage gilt die Startseite als verdeckt")
    }

    @Test func theNextSlideIsTheOneTheStageTurnsTo() {
        let slides = ["a", "b", "c"].map { Self.slide($0) }
        #expect(slides.slide(after: "a")?.id == "b")
        #expect(slides.slide(after: "c")?.id == "a")
        #expect(slides.slide(after: "weg") == nil)
        #expect([slides[0]].slide(after: "a") == nil)
    }

}

// MARK: - Was auf der sichtbaren Folie stehen bleibt

extension HomeStagePreloadHostedTests {
    private static func slide(
        _ id: String, title: String = "Film (2010)", poster: String? = nil, _ change: (inout HomeContent.HeroSlide) -> Void = { _ in }
    ) -> HomeContent.HeroSlide {
        let item = CatalogItem(
            title: title, year: "", genre: "", kind: .film, gradientTop: .gray, gradientBottom: .black, posterURLString: poster
        )
        let channel = CachedChannel(streamID: id, name: title, logoURL: nil, kind: .vod, sourceID: nil)
        var slide = HomeContent.HeroSlide(id: id, content: .movie(channel), item: item)
        change(&slide)
        return slide
    }

    private static func full(_ id: String = "a") -> HomeContent.HeroSlide {
        slide(id, title: "Film") {
            $0.item.backdropURLString = "https://bild.test/szene.jpg"
            $0.ratingText = "8.8"
            $0.yearText = "2011"
            $0.runtimeMinutes = 148
            $0.externalRatings = ExternalRatings(imdb: .init(value: 8.8))
            $0.externalRatingsGeneration = 1
        }
    }

    private func draw(_ display: HomeStageDisplay, _ slide: HomeContent.HeroSlide, held: Bool = true) -> HomeContent.HeroSlide {
        display.draw(slide, isHeld: held, ratingsGeneration: 1, showsImage: { $0.posterURLString != nil || $0.backdropURLString != nil })
    }

    @Test func aLateValueFillsGapsButNeverReplacesWhatIsShown() {
        let display = HomeStageDisplay()
        _ = draw(display, Self.slide("a", poster: "https://bild.test/plakat.jpg") { $0.ratingText = "7.1"; $0.yearText = "2010" })
        let drawn = draw(display, Self.full())
        #expect(drawn.item.title == "Film (2010)")
        #expect(drawn.item.posterURLString == "https://bild.test/plakat.jpg" && drawn.item.backdropURLString == nil)
        #expect(drawn.yearText == "2010")
        #expect(drawn.runtimeMinutes == 148, "leere Stelle wird gefüllt")
        #expect(drawn.ratingText == "7.1" && drawn.externalRatings == nil, "der Stern wird nicht gegen die Reihe getauscht")
    }

    /// Ein Neuaufbau ohne Anlass für die Bühne: Gezeigte Folien behalten ihren Platz, auch wenn die neue Auswahl sie nicht
    /// mehr enthält; ohne Bild fallen sie weg, freie Plätze füllen die Neuen.
    @Test func aRebuildKeepsTheShownSlidesInPlaceAndFillsFreeSlots() {
        let image = "https://bild.test/plakat.jpg"
        let shown = [Self.slide("a", poster: image), Self.slide("b", poster: image), Self.slide("tot")]
        let new = ["x", "b", "y", "z"].map { Self.slide($0, title: "neu", poster: image) }
        let merged = new.keepingStage(of: shown, limit: 4) { $0.posterURLString != nil }
        #expect(merged.map(\.id) == ["a", "b", "x", "y"])
        #expect(merged[1].item.title == "neu", "gezeigte Folie mit neuem Inhalt")
        #expect(new.keepingStage(of: [], limit: 6) { _ in true }.map(\.id) == ["x", "b", "y", "z"])
    }

    @Test func emptyRatingsAndAMissingImageAreFilled() {
        let display = HomeStageDisplay()
        _ = draw(display, Self.slide("a"))
        let drawn = draw(display, Self.full())
        #expect(drawn.externalRatings != nil && drawn.item.backdropURLString != nil)
    }

    @Test func theNextShowingTakesTheNewState() {
        let display = HomeStageDisplay()
        _ = draw(display, Self.slide("a") { $0.ratingText = "7.1" })
        #expect(draw(display, Self.slide("b")).id == "b")
        #expect(draw(display, Self.full()).item.title == "Film", "nach einem Folienwechsel")

        _ = draw(display, Self.slide("a"))
        _ = draw(display, Self.slide("b"))
        _ = draw(display, Self.slide("a") { $0.ratingText = "7.1" })
        #expect(draw(display, Self.full(), held: false).ratingText == "8.8", "unter der Startanimation oder verdeckt")
        #expect(draw(display, Self.full()).externalRatings != nil)
    }

    /// Nach dem Besuch der Detailseite liest die Startseite neu; was dabei ankommt, ist kein später Wert.
    @Test func theRereadOnAppearingIsAdoptedEvenIfDrawnAfterItEnded() {
        let display = HomeStageDisplay()
        _ = draw(display, Self.slide("a") { $0.ratingText = "7.1" })
        display.homeLeft()
        display.finishReread(latest: [Self.full()])
        #expect(draw(display, Self.full()).item.title == "Film")
        #expect(!display.awaitsReread)
    }

    /// Ein abgebrochenes Neulesen lässt die Anzeige nicht offen: Das nächste beendet sie.
    @Test func anInterruptedRereadIsFinishedByTheNextOne() {
        let display = HomeStageDisplay()
        _ = draw(display, Self.slide("a") { $0.ratingText = "7.1" })
        display.homeLeft()
        display.homeLeft()
        display.finishReread(latest: [Self.full()])
        let later = Self.slide("a", title: "Später")
        #expect(draw(display, later).item.title == "Film", "danach wird wieder festgehalten")
    }

    /// Der Schlüssel wechselt, während man die Folie sieht: Titel und Bild bleiben, nur alte Fremdwertungen gehen.
    @Test func aKeyChangeWhileTheSlideIsInSightChangesOnlyTheRatings() {
        let display = HomeStageDisplay()
        let image = "https://bild.test/plakat.jpg"
        _ = draw(display, Self.slide("a", poster: image) {
            $0.externalRatings = ExternalRatings(imdb: .init(value: 6))
            $0.externalRatingsGeneration = 1
        })
        display.finishReread(latest: [Self.full()])
        let drawn = display.draw(Self.full(), isHeld: true, ratingsGeneration: 2, showsImage: { $0.posterURLString != nil })
        #expect(drawn.item.title == "Film (2010)" && drawn.item.posterURLString == image)
        #expect(drawn.ratingText == "8.8", "die Zeile der alten Verbindung weicht der eigenen Wertung")
        #expect(drawn.externalRatingsGeneration == 1, "und gilt unter dem neuen Schlüssel nicht")
    }
}

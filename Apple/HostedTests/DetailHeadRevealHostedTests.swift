import Foundation
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import SwiftUI
import Testing
@testable import IPTVPlayer_iOS

/// B-972: Der Kopf einer Detailseite erscheint **einmal vollständig**, spätestens mit der Frist; danach füllt sich nur
/// noch Leeres. Geprüft wird die Auswertung über alle Reihenfolgen von TMDB, MDBList, Frist, Abbruch und Titelwechsel.
@Suite struct DetailHeadRevealHostedTests {
    private let provider = DetailHeadContent(title: "Anbieter-Titel", plot: "Anbietertext")
    private let star = DetailRating(id: "rating", value: "7.6")
    private let imdb = DetailRating(id: "imdb", value: "8,7", source: "IMDb")
    private let providerImages = DetailHeadImages(posterURL: "https://provider.example/p.jpg")
    private let tmdbImages = DetailHeadImages(sceneURL: "https://t.example/s.jpg", posterURL: "https://t.example/p.jpg")

    private func tmdb(_ ratings: [DetailRating]) -> DetailHeadContent {
        DetailHeadContent(
            title: "TMDB-Titel", meta: .init(year: 1999, runtimeMinutes: 136), ratings: ratings, plot: "TMDB-Text",
            director: "Regie"
        )
    }

    private func work(_ id: Int) -> DetailHeadReveal.Work? {
        .init(TMDBMatch(details: TMDBTitleDetails(tmdbID: id, mediaType: .movie), quality: .trusted))
    }

    /// Ein Screen im Kleinen: Er zeichnet nach jedem Ereignis und hält das Gezeigte fest, wie `detailHeadReveal`.
    private struct Page {
        var reveal = DetailHeadReveal()
        var owner = "A"
        var attempt = 0
        var keyGeneration = 0
        var work: DetailHeadReveal.Work?
        var content: DetailHeadContent
        var images = DetailHeadImages()
        var hasFinalImages = false
        var ratingsReady = true
        var dead: Set<String> = []
        private(set) var frames: [DetailHeadReveal.Frame] = []

        init(_ content: DetailHeadContent) { self.content = content }

        var loadKey: String { "\(owner)-\(attempt)" }
        var opening: DetailHeadReveal.Opening { .init(owner: owner, loadKey: loadKey, ratingsKeyGeneration: keyGeneration) }

        @discardableResult mutating func draw() -> DetailHeadReveal.Frame {
            let frame = reveal.frame(
                for: .init(
                    opening: opening, work: work,
                    content: content, images: images, hasFinalImages: hasFinalImages, ratingsReady: ratingsReady
                ),
                isUnavailable: { [dead] in dead.contains($0) }
            )
            reveal.adopt(frame)
            if frames.last != frame { frames.append(frame) }
            return frame
        }

        mutating func begin() -> DetailHeadReveal.Run { reveal.begin(loadKey) }
        mutating func passDeadline() { reveal.passDeadline(of: opening) }

        /// Die sichtbaren Kapselreihen in ihrer Reihenfolge, ohne Wiederholung.
        var shownRows: [[String]] {
            frames.filter { !$0.isHeld }.map { $0.content.ratings.map(\.id) }.reduce(into: []) { if $0.last != $1 { $0.append($1) } }
        }
        var shownTitles: [String] {
            frames.filter { !$0.isHeld }.map(\.content.title).reduce(into: []) { if $0.last != $1 { $0.append($1) } }
        }
    }

    // MARK: - Reihenfolgen

    private enum Event: String, CaseIterable { case tmdb, mdblist, deadline }

    private static let orders: [[String]] = [
        ["tmdb", "mdblist", "deadline"], ["tmdb", "deadline", "mdblist"], ["mdblist", "tmdb", "deadline"],
        ["mdblist", "deadline", "tmdb"], ["deadline", "tmdb", "mdblist"], ["deadline", "mdblist", "tmdb"]
    ]

    /// Jede Reihenfolge von TMDB-Ende, MDBList-Antwort und Frist, mit und ohne MDBList-Verbindung und mit und ohne
    /// Anbieterwertung: Kein gezeigter Titel und keine gezeigte Wertungsreihe wird je ersetzt, und der Kopf erscheint
    /// spätestens mit der Frist.
    @Test(arguments: orders, [true, false])
    func noShownValueIsEverReplaced(order: [String], connected: Bool) throws {
        for baseRating in [true, false] {
            var page = Page(provider)
            page.content.ratings = baseRating ? [star] : []
            page.ratingsReady = true // noch kein Treffer: nichts, worauf zu warten wäre
            let run = page.begin()
            #expect(page.draw().isHeld)
            for name in order {
                switch try #require(Event(rawValue: name)) {
                case .tmdb:
                    page.work = work(1)
                    let hasAnswer = page.content.ratings.contains(imdb)
                    page.content = tmdb(hasAnswer ? [imdb] : baseRating ? [star] : [])
                    page.ratingsReady = !connected || hasAnswer
                    page.reveal.finish(run)
                case .mdblist:
                    // Antwort zum vorläufigen oder endgültigen Treffer.
                    page.work = work(1)
                    if connected { page.content.ratings = [imdb] }
                    page.ratingsReady = true
                case .deadline:
                    page.passDeadline()
                    #expect(!page.draw().isHeld, "\(order): spätestens jetzt steht der Kopf")
                }
                page.draw()
            }
            let last = page.draw()
            #expect(!last.isHeld && last.content.meta.year == 1999 && last.content.director == "Regie", "\(order): Leeres gefüllt")
            #expect(page.shownTitles.count == 1, "\(order): \(page.shownTitles)")
            let rows = page.shownRows
            #expect(rows.filter { !$0.isEmpty }.count == (connected || baseRating ? 1 : 0), "\(order): \(rows)")
            // Vor der Frist vollständig beantwortet: Es stehen die Werte von TMDB und MDBList.
            if order.last == "deadline" {
                #expect(last.content.title == "TMDB-Titel" && last.content.plot == "TMDB-Text")
                #expect(rows == [connected ? ["imdb"] : baseRating ? ["rating"] : []])
            }
        }
    }

    @Test func theHeadWaitsForTheRatingAndAppearsInOneStep() {
        var page = Page(provider)
        let run = page.begin()
        page.draw()
        page.work = work(1)
        page.content = tmdb([star])
        page.ratingsReady = false
        page.reveal.finish(run)
        #expect(page.draw().isHeld, "der Stern erschiene sonst und würde gleich ersetzt")
        page.content.ratings = [imdb]
        page.ratingsReady = true
        #expect(page.draw().content == tmdb([imdb]))
    }

    @Test func aHeldHeadCarriesOnlyTheTitle() {
        var page = Page(tmdb([star]))
        page.images = tmdbImages
        _ = page.begin()
        let frame = page.draw()
        #expect(frame.content == DetailHeadContent(title: "TMDB-Titel"))
        #expect(frame.images.isEmpty)
    }

    // MARK: - Abbruch und abgelöste Läufe

    @Test func aReplacedRunNeverEndsTheHold() {
        var page = Page(provider)
        let old = page.begin()
        _ = page.begin()
        page.reveal.finish(old)
        #expect(page.draw().isHeld)
    }

    @Test func theDeadlineOfAnotherOpeningSetsNothing() {
        var page = Page(provider)
        _ = page.begin()
        let old = page.opening
        page.owner = "B"
        #expect(page.draw().isHeld, "B hat noch nicht begonnen")
        _ = page.begin()
        page.reveal.passDeadline(of: old)
        #expect(page.draw().isHeld)
        page.passDeadline()
        #expect(!page.draw().isHeld)
    }

    /// Die Seite erscheint wieder (Tab-Wechsel): Der Lauf beginnt neu und leert kurz seinen Stand — sichtbar ändert sich
    /// nichts, auch wenn die Wertung inzwischen im Speicher liegt.
    @Test func reappearingKeepsWhatWasShown() {
        var page = Page(provider)
        _ = page.begin()
        page.passDeadline()
        page.work = work(1)
        page.content = tmdb([star])
        let shown = page.draw()
        let run = page.begin()
        page.work = nil
        page.content = DetailHeadContent(title: "Anbieter-Titel")
        #expect(page.draw() == shown, "noch nicht wieder gelesen ist nicht verworfen")
        page.work = work(1)
        page.content = tmdb([imdb])
        page.reveal.finish(run)
        #expect(page.draw() == shown)
    }

    // MARK: - Titelwechsel in derselben Ansicht (B-608)

    /// Der Treffer von A gilt für B auch dann nicht, wenn B schon gezeichnet, sein Ladelauf aber noch nicht begonnen hat.
    @Test func theStateOfTheScreenBelongsToTheTitleWhoseRunHasBegun() {
        var reveal = DetailHeadReveal()
        #expect(reveal.current("Treffer A", for: "A-0") == nil, "noch kein Lauf")
        _ = reveal.begin("A-0")
        #expect(reveal.current("Treffer A", for: "A-0") == "Treffer A")
        #expect(reveal.current("Treffer A", for: "B-0") == nil, "B ist gezeichnet, der Zustand ist noch der von A")
        _ = reveal.begin("B-0")
        #expect(reveal.current("Treffer B", for: "B-0") == "Treffer B")
        #expect(reveal.current("Treffer B", for: "A-0") == nil, "ein alter Lauf von A liest nichts mehr")
    }

    @Test func anotherTitleNeverSeesTheHeadOfThePreviousOne() {
        var page = Page(tmdb([imdb]))
        page.work = work(1)
        page.images = tmdbImages
        page.reveal.finish(page.begin())
        #expect(!page.draw().isHeld)
        page.owner = "B"
        page.content = provider
        page.work = nil
        page.images = providerImages
        let frame = page.draw()
        #expect(frame.isHeld && frame.content.title == "Anbieter-Titel" && frame.images.isEmpty)
        // Zurück zu A vor der Frist von B: ein neues Öffnen, wieder gehalten.
        _ = page.begin()
        page.draw()
        page.owner = "A"
        #expect(page.draw().isHeld)
    }

    // MARK: - Verworfenes oder anderes Werk

    @Test func aDiscardedWorkDisappearsWithTheResultOfTheRun() {
        var page = Page(provider)
        let run = page.begin()
        page.work = work(1)
        page.content = tmdb([imdb])
        page.images = tmdbImages
        page.passDeadline()
        #expect(page.draw().content.title == "TMDB-Titel")
        page.work = nil
        page.content = provider
        page.images = providerImages
        page.reveal.finish(run)
        let frame = page.draw()
        #expect(frame.content == provider && frame.images == providerImages)
    }

    @Test func anotherWorkReplacesEverythingAtOnce() {
        var page = Page(tmdb([imdb]))
        _ = page.begin()
        page.work = work(1)
        page.passDeadline()
        page.draw()
        page.work = work(2)
        page.content = DetailHeadContent(title: "Anderes Werk", ratings: [star])
        #expect(page.draw().content == page.content, "nie Zahlen oder Texte des alten Werks neben dem neuen")
    }

}

/// Erneutes Öffnen und Bilder.
extension DetailHeadRevealHostedTests {
    // MARK: - Erneutes Öffnen

    /// Neuversuch und Schlüsselwechsel: Der alte Stand bleibt, bis der neue vollständig ist, und wird dann ersetzt.
    @Test(arguments: [true, false])
    func aRetryOrAKeyChangeReplacesTheHeadInOneStep(byRetry: Bool) {
        var page = Page(tmdb([star]))
        page.work = work(1)
        page.reveal.finish(page.begin())
        let shown = page.draw().content
        page.ratingsReady = false
        if byRetry { page.attempt += 1 } else { page.keyGeneration += 1 }
        #expect(page.draw().content == shown)
        if byRetry { page.reveal.finish(page.begin()) }
        page.content = tmdb([imdb])
        #expect(page.draw().content == shown, "die Wertung steht noch aus")
        page.ratingsReady = true
        #expect(page.draw().content == tmdb([imdb]))
    }

    /// Steht eine Antwort nach der Frist noch aus, gilt der Stand von jetzt; die verspätete Antwort ersetzt ihn nicht mehr.
    @Test(arguments: [true, false])
    func aReopenedHeadIsReplacedAtItsOwnDeadline(byRetry: Bool) {
        var page = Page(tmdb([imdb]))
        page.work = work(1)
        page.reveal.finish(page.begin())
        page.draw()
        let first = page.opening
        page.ratingsReady = false
        if byRetry { page.attempt += 1; _ = page.begin() } else { page.keyGeneration += 1 }
        page.content = tmdb([star])
        page.content.plot = "Neuer Text"
        page.content.director = nil
        page.reveal.passDeadline(of: first)
        #expect(page.draw().content.plot == "TMDB-Text", "die Frist des vorigen Öffnens ändert nichts")
        page.passDeadline()
        let replaced = page.draw().content
        #expect(replaced.plot == "Neuer Text" && replaced.ratings == [star])
        #expect(replaced.director == "Regie", "was der neue Stand noch nicht kennt, bleibt vom selben Werk stehen")
        page.content.ratings = [imdb]
        page.ratingsReady = true
        #expect(page.draw().content.ratings == [star], "nach der Frist nur noch Leeres")
    }

    /// Beim Schlüsselwechsel kehrt an der Frist keine Reihe des alten Schlüssels zurück; die Antwort des neuen
    /// füllt die leere Reihe.
    @Test func theRowOfTheOldKeyDoesNotReturnAtTheDeadline() {
        var page = Page(tmdb([imdb]))
        page.work = work(1)
        page.reveal.finish(page.begin())
        page.draw()
        let first = page.opening
        page.keyGeneration = 1
        page.ratingsReady = false
        page.content.ratings = []
        #expect(page.draw().content.ratings == [imdb], "bis zur Frist überbrückt der alte Kopf")
        page.passDeadline()
        page.reveal.passDeadline(of: first)
        #expect(page.draw().content.ratings.isEmpty, "auch eine verspätete Frist des alten Schlüssels ändert nichts")
        let other = DetailRating(id: "imdb", value: "8,8", source: "IMDb")
        page.content.ratings = [other]
        page.ratingsReady = true
        #expect(page.draw().content.ratings == [other])
    }

    /// Alle Lagen des alten Kopfes an der Frist: mit und ohne Neuversuch × Werk schon wieder
    /// zugeordnet oder nicht × Schlüssel gewechselt oder nicht × Lauf entschieden oder nicht. Nach der Frist steht nie eine
    /// Fremdwertung des alten Schlüssels; Beschreibung und Bild bleiben.
    @Test func noRowOfAnOldKeySurvivesTheDeadlineOnAnyPath() {
        for retries in [true, false] {
            for hasWork in [true, false] {
                for changesKey in [true, false] where retries || changesKey {
                    let label = "Neuversuch \(retries), Werk \(hasWork), Schlüsselwechsel \(changesKey)"
                    // Ohne Neuversuch bleibt das Werk zugeordnet: Es gibt keinen Lauf, der es zurücksetzt.
                    guard retries || hasWork else { continue }
                    var page = Page(tmdb([imdb]))
                    page.content.baseRatings = [star]
                    page.images = tmdbImages
                    page.work = work(1)
                    page.reveal.finish(page.begin())
                    page.draw()
                    if retries { page.attempt += 1 }
                    if changesKey { page.keyGeneration += 1 }
                    let run = retries ? page.begin() : nil
                    page.ratingsReady = false
                    page.work = hasWork ? work(1) : nil
                    // Ohne Schlüsselwechsel gilt die gespeicherte Reihe weiter; danach ist sie geleert.
                    page.content = hasWork ? tmdb(changesKey ? [star] : [imdb]) : provider
                    if !hasWork { page.images = DetailHeadImages() }
                    #expect(page.draw().content.ratings == [imdb], "\(label): bis zur Frist überbrückt der alte Kopf")
                    page.passDeadline()
                    let frame = page.draw()
                    #expect(frame.content.ratings == (changesKey ? [star] : [imdb]), "\(label)")
                    #expect(frame.content.plot == "TMDB-Text" && frame.images == tmdbImages, "\(label): der übrige Kopf bleibt")
                    // Die Antworten des neuen Öffnens: „getrennt“ lässt den Stern, eine neue Reihe erscheint, wo Platz ist.
                    page.work = work(1)
                    page.content = tmdb([star])
                    page.ratingsReady = true
                    if let run { page.reveal.finish(run) }
                    #expect(!page.draw().content.ratings.contains(imdb) || !changesKey, "\(label): keine Rückkehr")
                }
            }
        }
    }

    /// Ab der ersten Zeichnung eines anderen Titels gilt kein Auftrag des vorigen mehr.
    @Test @MainActor func drawingTheViewNotesItsTitle() {
        let drawn = DetailDrawnTitle()
        let page = Page(provider)
        let frame = page.reveal.frame(for: .init(
            opening: page.opening, work: nil, content: provider, images: .init(), hasFinalImages: false, ratingsReady: true
        ))
        for owner in ["A", "B"] {
            _ = EmptyView().detailHeadReveal(
                .constant(page.reveal), frame: frame, opening: .init(owner: owner, loadKey: owner, ratingsKeyGeneration: 0),
                drawn: drawn
            )
            #expect(drawn.owner == owner)
        }
    }

    /// Ein Neuversuch ohne neue Zuordnung zeigt auch nach der Frist keinen ärmeren Stand; sein Ende entscheidet.
    @Test func aRetryWithoutAMatchYetKeepsTheHeadUntilItsResult() {
        var page = Page(tmdb([imdb]))
        page.work = work(1)
        page.reveal.finish(page.begin())
        let shown = page.draw().content
        page.attempt += 1
        let run = page.begin()
        page.work = nil
        page.content = provider
        page.passDeadline()
        #expect(page.draw().content == shown)
        page.reveal.finish(run)
        #expect(page.draw().content == provider, "bestätigt verworfen")
    }

    /// Ein anderes Werk verdrängt den alten Kopf sofort, auch wenn seine Wertung noch aussteht.
    @Test func aRetryThatFindsAnotherWorkReplacesTheHeadAtOnce() {
        var page = Page(tmdb([imdb]))
        page.work = work(1)
        page.reveal.finish(page.begin())
        page.draw()
        page.attempt += 1
        _ = page.begin()
        page.work = work(2)
        page.content = DetailHeadContent(title: "Anderes Werk", ratings: [star])
        page.ratingsReady = false
        #expect(page.draw().content == page.content)
    }

    // MARK: - Bilder

    @Test func aFinalImageNeedsNoWaitingAndAProviderImageWaits() {
        var page = Page(provider)
        _ = page.begin()
        page.images = providerImages
        #expect(page.draw().images.isEmpty, "TMDB könnte gleich ein anderes liefern")
        page.images = tmdbImages
        page.hasFinalImages = true
        let frame = page.draw()
        #expect(frame.isHeld && frame.images == tmdbImages)
    }

    @Test func aShownPosterIsNotReplacedByALateScene() {
        var page = Page(provider)
        _ = page.begin()
        page.images = providerImages
        page.passDeadline()
        #expect(page.draw().images == providerImages)
        page.images = tmdbImages
        #expect(page.draw().images == providerImages)
    }

    @Test func aDeadImageMakesRoomForTheNextOne() {
        var page = Page(provider)
        _ = page.begin()
        page.images = providerImages
        page.passDeadline()
        page.draw()
        page.dead = ["https://provider.example/p.jpg"]
        page.images = tmdbImages
        #expect(page.draw().images == tmdbImages)
        page.dead = Set([tmdbImages.sceneURL, tmdbImages.posterURL].compactMap { $0 })
        page.images = DetailHeadImages()
        #expect(page.draw().images.isEmpty)
    }

    @Test func anImageThatComesAfterTheDeadlineFillsTheEmptySpace() {
        var page = Page(provider)
        _ = page.begin()
        page.passDeadline()
        #expect(page.draw().images.isEmpty)
        page.images = tmdbImages
        #expect(page.draw().images == tmdbImages)
    }
}

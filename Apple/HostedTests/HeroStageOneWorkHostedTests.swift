import Foundation
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync
import SwiftUI
import Testing
@testable import IPTVPlayer_iOS

/// B-972: Eine Folie der Start-Bühne zeigt ein Werk — nach einem Detailbesuch, bei späten Werten und beim Aufbau.
@Suite @MainActor
struct HeroStageOneWorkHostedTests {
    private func graf() -> CachedChannel {
        CachedChannel(streamID: "graf", name: "The Count", kind: .vod, sourceID: UUID())
    }

    private func werk(_ id: Int, _ guete: TMDBMatchQuality = .trusted) -> MovieTMDBState {
        MovieTMDBState(match: TMDBMatch(details: TMDBTitleDetails(
            tmdbID: id, mediaType: .movie, posterURL: "https://bild.test/p\(id).jpg", backdropURL: "https://bild.test/b\(id).jpg",
            genre: "Genre \(id)", year: 2000 + id, matchedTitle: "Werk \(id)", hasFullDetails: true,
            artworkLanguage: MetadataContentLanguage.current.rawValue
        ), quality: guete), rich: nil)
    }

    /// Eine Folie aus Werk 1, deren Karte auch Werk 1 zeigt.
    private func folie() -> HomeContent.HeroSlide {
        let inhalt = HomeContent.HeroContent.movie(graf())
        let felder = HeroStageFields.showing(werk(1), for: inhalt, provider: HeroProviderValues())
        var folie = HomeContent.HeroSlide(id: "a", content: inhalt, item: CatalogItem(
            title: felder.title, year: "", genre: "", kind: .film, gradientTop: .red, gradientBottom: .black,
            posterURLString: "https://bild.test/p1.jpg", posterIsArtwork: true
        ).withBackdrop("https://bild.test/b1.jpg"))
        folie.adopt(felder)
        return folie
    }

    @Test func aVisitMovesTheWholeStageSlideToTheOtherWork() {
        func gezeigt(_ tmdb: MovieTMDBState?, titel: String, tot: Bool = false) -> HomeContent.HeroSlide {
            folie().showingOneWork(
                visited: VisitedDetailTitle(title: titel, tmdb: tmdb, catalogGeneration: 0),
                provider: .init(cover: "https://anbieter.test/p.jpg"), isUnavailable: { _ in tot }
            )
        }
        let anderes = gezeigt(werk(2), titel: "Werk 2")
        #expect(anderes.item.title == "Werk 2" && anderes.genreText == "Genre 2" && anderes.yearText == "2002")
        #expect(anderes.item.posterURLString == "https://bild.test/p2.jpg")
        #expect(anderes.item.backdropURLString == "https://bild.test/b2.jpg" && anderes.workID == 2)
        #expect(gezeigt(werk(2), titel: "Werk 2", tot: true).item.posterURLString == "https://anbieter.test/p.jpg")

        for (tmdb, titel) in [(werk(1), "Werk 1"), (werk(2, .weak), "The Count"), (nil, "The Count")] {
            let gleiches = gezeigt(tmdb, titel: titel)
            #expect(gleiches.item.title == titel && gleiches.genreText == "Genre 1" && gleiches.workID == 1)
            #expect(gleiches.item.posterURLString == "https://bild.test/p1.jpg")
        }
    }

    /// Späte Werte eines anderen Werks füllen auf der sichtbaren Folie keine Lücke; das alte Szenenbild bleibt nicht stehen.
    @Test func aLateOtherWorkNeverFillsGapsOfTheShownSlide() throws {
        var gezeigt = folie()
        gezeigt.genreText = nil
        let ohneBild = HeroStageFields(title: "Werk 2", genreText: "Genre 2", workID: 2)
        let neu = try #require([gezeigt].resolvedReplacement(
            for: "a", fields: ohneBild, resolvedWith: gezeigt.providerValues, loadsBackdrops: true, isPermitted: { true }
        )).slide
        #expect(neu.item.backdropURLString == nil && neu.genreText == "Genre 2")

        let gehalten = neu.keepingShown(from: gezeigt, ratingsGeneration: 0, showsImage: { _ in true })
        #expect(gehalten.genreText == nil && gehalten.workID == 1 && gehalten.item.title == "Werk 1")
    }

    /// Die Karte zeigt ein anderes Werk als die Detailseite: Das Plakat der Folie kommt vom Werk der Folie.
    @Test func aCardOfAnotherWorkLosesItsPosterOnTheStage() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let ablage = TMDBTitleStore.make(modelContainer: container)
        for (id, vor) in [(1, 100.0), (2, 1.0)] {
            try await ablage.store(
                werk(id).match.details,
                searchKey: try #require(TitleSearchKey.make(title: "The Count", mediaType: .movie, year: 2000 + id * 10)),
                alternateSearchKey: try #require(TitleSearchKey.make(title: "The Count", mediaType: .movie, year: nil)),
                fetchedAt: Date(timeIntervalSinceNow: -vor)
            )
        }
        let speicher = RailArtworkStore(loader: TMDBHostedFake().makeLoader(container: container, store: ablage))
        let ohne = await HeroStageFields.resolve(for: graf(), store: speicher, provider: HeroProviderValues())
        #expect(ohne.workID == 2 && ohne.workPosterURL == "https://bild.test/p2.jpg")
        let mit = await HeroStageFields.resolve(for: graf(), store: speicher, provider: HeroProviderValues(tmdbID: 1))
        #expect(mit.workID == 1 && mit.workPosterURL == "https://bild.test/p1.jpg")
    }

    private func gezeichnet(_ folie: HomeContent.HeroSlide, cover: String? = nil) -> HomeContent.HeroSlide {
        folie.showingOneWork(visited: nil, provider: .init(cover: cover), isUnavailable: { _ in false })
    }

    /// Der Kartenspeicher stellt ein Plakat zu, dessen Werk nicht das der Folie ist: Es erscheint nicht allein.
    @Test func aDeliveredPosterOfAnotherWorkNeverStandsAlone() {
        var folie = folie()
        folie.item = folie.item.withPoster("https://bild.test/p2.jpg")
        #expect(gezeichnet(folie).item.posterURLString == "https://bild.test/p1.jpg")
        folie.tmdbMatchIsWeak = true
        #expect(gezeichnet(folie, cover: "https://anbieter.test/p.jpg").item.posterURLString == "https://anbieter.test/p.jpg")
        folie.workPosterURL = nil
        #expect(gezeichnet(folie).item.posterURLString == nil)
    }

    /// Erst das Kartenplakat von Werk 1 ohne Werknummer, dann die Auflösung: Dasselbe Werk füllt die Lücken, ein anderes
    /// wartet ganz bis zum nächsten Erscheinen. Ein Anbieterbild lässt jedes Werk füllen.
    @Test(arguments: [(1, nil as String?), (2, nil), (2, "https://bild.test/p1.jpg")])
    func aPosterWithoutAWorkWaitsForItsWork(id: Int, cover: String?) {
        var vorher = folie()
        vorher.adopt(HeroStageFields(title: "The Count"))
        vorher.item = vorher.item.withTitle("The Count")
        let gezeigt = gezeichnet(vorher, cover: cover)
        #expect((gezeigt.unassignedPosterURL != nil) == (cover == nil))

        var nachher = vorher
        nachher.adopt(HeroStageFields.showing(werk(id), for: nachher.content, provider: HeroProviderValues()))
        let gehalten = gezeichnet(nachher, cover: cover).keepingShown(
            from: gezeigt, ratingsGeneration: 0, showsImage: { $0.posterURLString != nil }
        )
        #expect(gehalten.item.posterURLString == "https://bild.test/p1.jpg" && gehalten.item.title == "The Count")
        let fuellt = id == 1 || cover != nil
        #expect(gehalten.genreText == (fuellt ? "Genre \(id)" : nil) && gehalten.workID == (fuellt ? id : nil))
    }
}

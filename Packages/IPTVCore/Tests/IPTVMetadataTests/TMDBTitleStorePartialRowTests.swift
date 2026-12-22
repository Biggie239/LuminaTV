import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Teil- gegen Volldetails, Sprachwechsel, Güte beim Lesen und Szenenbild-Abfrage im TMDB-Speicher (B-902).
@Suite struct TMDBTitleStorePartialRowTests {
    private typealias Fixture = TMDBStoreFixture
    private let day: TimeInterval = 24 * 60 * 60

    // MARK: - Teil- gegen Volldetails

    @Test func aFullRowIsNotOverwrittenByPartialData() async throws {
        let (store, _) = try Fixture.makeStore()
        let identity = try Fixture.identity(id: 603)
        try await store.store(Fixture.details(plotDeu: "Voll", full: true))
        try await store.store(Fixture.details(plotDeu: "Teil", full: false))

        let cached = try #require(try await store.cached(identity, contentLanguage: .german))
        #expect(cached.hasFullDetails)
        #expect(cached.plotDeu == "Voll")
        #expect(cached.plotEng == "English plot")
    }

    @Test func aPartialRowIsUpgradedByFullData() async throws {
        let (store, _) = try Fixture.makeStore()
        let identity = try Fixture.identity(id: 603)
        try await store.store(Fixture.details(full: false))
        #expect(try await store.cached(identity, contentLanguage: .german)?.hasFullDetails == false)

        try await store.store(Fixture.details(full: true))
        #expect(try await store.cached(identity, contentLanguage: .german)?.hasFullDetails == true)
    }

    @Test func anExpiredFullRowIsReplacedByPartialData() async throws {
        let (store, _) = try Fixture.makeStore()
        let identity = try Fixture.identity(id: 603)
        let now = Date()
        try await store.store(Fixture.details(plotDeu: "Voll", full: true), fetchedAt: now.addingTimeInterval(-40 * day))
        try await store.store(Fixture.details(plotDeu: "Frisch", full: false), fetchedAt: now)

        let cached = try #require(try await store.cached(identity, now: now, contentLanguage: .german))
        #expect(cached.hasFullDetails == false)
        #expect(cached.plotDeu == "Frisch")
    }

    @Test func aFullRowWithPicturesOfAnotherLanguageIsReplacedByPartialData() async throws {
        let (store, _) = try Fixture.makeStore()
        let identity = try Fixture.identity(id: 603)
        try await store.store(Fixture.details(plotDeu: "Voll", full: true, artworkLanguage: "en-US"))
        try await store.store(Fixture.details(plotDeu: "Deutsch", full: false, artworkLanguage: "de-DE"))

        let cached = try #require(try await store.cached(identity, contentLanguage: .german))
        #expect(cached.hasFullDetails == false)
        #expect(cached.plotDeu == "Deutsch")
        #expect(cached.artworkLanguage == "de-DE")
    }

    @Test func theIMDbIDSurvivesPartialData() async throws {
        let (store, _) = try Fixture.makeStore()
        let identity = try Fixture.identity(id: 603)
        let now = Date()
        try await store.store(Fixture.details(imdbID: "tt0133093", full: true), fetchedAt: now.addingTimeInterval(-40 * day))
        // Die Zeile ist abgelaufen, also darf die Teil-Zeile sie ersetzen — die Nummer bleibt.
        try await store.store(Fixture.details(full: false), fetchedAt: now)

        let cached = try #require(try await store.cached(identity, now: now, contentLanguage: .german))
        #expect(cached.hasFullDetails == false)
        #expect(cached.imdbID == "tt0133093")
    }

    @Test func aNewIMDbIDReplacesTheOldOne() async throws {
        let (store, _) = try Fixture.makeStore()
        try await store.store(Fixture.details(imdbID: "tt0000001"))
        try await store.store(Fixture.details(imdbID: "tt0000002"))
        #expect(try await store.cached(try Fixture.identity(id: 603), contentLanguage: .german)?.imdbID == "tt0000002")
    }

    // MARK: - Sprachwechsel

    /// Bilder in einer anderen Inhaltssprache machen die Volldetail-Zeile zur Teil-Zeile — die Texte bleiben.
    @Test func aLanguageSwitchMakesAFullRowPartialButKeepsTheTexts() async throws {
        let (store, _) = try Fixture.makeStore()
        let identity = try Fixture.identity(id: 603)
        try await store.store(Fixture.details(full: true, artworkLanguage: "de-DE"))

        let german = try #require(try await store.cached(identity, contentLanguage: .german))
        let english = try #require(try await store.cached(identity, contentLanguage: .english))

        #expect(german.hasFullDetails)
        #expect(english.hasFullDetails == false)
        #expect(english.plotDeu == "Deutscher Plot")
        #expect(english.plotEng == "English plot")
        #expect(english.imdbID == "tt0133093")
    }

    @Test func aMissingArtworkLanguageDefaultsToTheCurrentOne() async throws {
        let (store, _) = try Fixture.makeStore()
        try await store.store(Fixture.details(artworkLanguage: nil))
        let current = MetadataContentLanguage.current
        let cached = try await store.cached(try Fixture.identity(id: 603), contentLanguage: current)
        #expect(cached?.artworkLanguage == current.rawValue)
        #expect(cached?.hasFullDetails == true)
    }

    // MARK: - Güte beim Lesen

    @Test func cachedMatchComputesTheQualityAtReadTime() async throws {
        let (store, _) = try Fixture.makeStore()
        try await store.store(Fixture.details(603, year: 1999), searchKey: try Fixture.identity().searchKey)

        let byID = try await store.cachedMatch(try Fixture.identity(id: 603), catalogYear: nil, contentLanguage: .german)
        let byNameNoYear = try await store.cachedMatch(try Fixture.identity(), catalogYear: nil, contentLanguage: .german)
        let byNameYear = try await store.cachedMatch(try Fixture.identity(), catalogYear: 2000, contentLanguage: .german)

        #expect(byID?.quality == .trusted)
        #expect(byNameNoYear?.quality == .weak)
        #expect(byNameYear?.quality == .trusted)
    }

    @Test func cachedMatchOfAnExpiredRowIsNil() async throws {
        let (store, _) = try Fixture.makeStore()
        try await store.store(Fixture.details(), fetchedAt: Date(timeIntervalSinceNow: -40 * day))
        #expect(try await store.cachedMatch(try Fixture.identity(id: 603), catalogYear: 1999, contentLanguage: .german) == nil)
    }

    // MARK: - Szenenbild-Abfrage

    @Test func identitiesWithBackdropUsesTheSameRowAsTheReader() async throws {
        let (store, _) = try Fixture.makeStore()
        let withBackdrop = try Fixture.identity("Mit Bild", id: 1)
        let noBackdrop = try Fixture.identity("Ohne Bild", id: 2)
        let otherLanguage = try Fixture.identity("Andere Sprache", id: 3)
        let expired = try Fixture.identity("Abgelaufen", id: 4)
        let unknown = try Fixture.identity("Unbekannt", id: 5)
        let now = Date()
        try await store.store(Fixture.details(1), fetchedAt: now)
        try await store.store(Fixture.details(2, backdrop: nil), fetchedAt: now)
        try await store.store(Fixture.details(3, artworkLanguage: "en-US"), fetchedAt: now)
        try await store.store(Fixture.details(4), fetchedAt: now.addingTimeInterval(-40 * day))

        let found = try await store.identitiesWithBackdrop(
            [withBackdrop, noBackdrop, otherLanguage, expired, unknown], now: now, contentLanguage: .german
        )

        #expect(found == [withBackdrop])
    }
}

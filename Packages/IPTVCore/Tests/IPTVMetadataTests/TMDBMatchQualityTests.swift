import Testing
import IPTVModels
@testable import IPTVMetadata

/// Die Zuordnungsgüte (B-902, Plan 5.2): eine reine Funktion aus Katalogeintrag und Zeile.
@Suite struct TMDBMatchQualityTests {
    private typealias Fixture = TMDBStoreFixture

    private func quality(
        id: Int? = nil, mediaType: TitleMediaType = .movie, catalogYear: Int? = nil,
        rowID: Int = 603, rowMediaType: TitleMediaType = .movie, rowYear: Int? = 1999, droppingKey: Bool = false
    ) throws -> TMDBMatchQuality {
        var identity = try Fixture.identity("The Matrix", mediaType, id: id)
        if droppingKey { identity = identity.droppingProviderID }
        return TMDBMatchQuality.evaluate(
            identity: identity, catalogYear: catalogYear,
            details: Fixture.details(rowID, mediaType: rowMediaType, year: rowYear)
        )
    }

    @Test func theProviderIDEqualToTheRowIsTrustedWithoutAnyYear() throws {
        #expect(try quality(id: 603, catalogYear: nil, rowYear: nil) == .trusted)
        #expect(try quality(id: 603, catalogYear: nil, rowYear: 1999) == .trusted)
    }

    @Test func theProviderIDWinsEvenWhenTheYearsDisagree() throws {
        #expect(try quality(id: 603, catalogYear: 2021, rowYear: 1984) == .trusted)
    }

    @Test func aDifferentProviderIDAloneIsNotTrust() throws {
        #expect(try quality(id: 604, catalogYear: nil) == .weak)
    }

    @Test func theSameNumberOfAnotherMediaTypeIsNotTheSameWork() throws {
        #expect(try quality(id: 603, mediaType: .tv, catalogYear: nil, rowMediaType: .movie) == .weak)
    }

    @Test(arguments: [(1999, true), (2000, true), (1998, true), (2001, false), (1997, false), (2021, false)])
    func theYearToleranceIsOne(_ catalogYear: Int, _ trusted: Bool) throws {
        #expect(try quality(catalogYear: catalogYear, rowYear: 1999) == (trusted ? .trusted : .weak))
    }

    @Test func theToleranceIsTheDocumentedOne() {
        #expect(TMDBMatchQuality.yearTolerance == 1)
    }

    @Test func aMissingYearOnTheEntryIsWeak() throws {
        #expect(try quality(catalogYear: nil, rowYear: 1999) == .weak)
    }

    @Test func aMissingYearOnTheRowIsWeak() throws {
        #expect(try quality(catalogYear: 1999, rowYear: nil) == .weak)
    }

    @Test func noYearAtAllIsWeak() throws {
        #expect(try quality(catalogYear: nil, rowYear: nil) == .weak)
    }

    @Test func aDifferentIDWithTheSameYearIsTrusted() throws {
        #expect(try quality(id: 604, catalogYear: 1999, rowYear: 1999) == .trusted)
    }

    /// Eine für die Sitzung zurückgewiesene Kennung ist an der Identität schon entfernt und zählt nicht.
    @Test func aDroppedProviderIDDoesNotCount() throws {
        #expect(try quality(id: 603, catalogYear: nil, rowYear: 1999, droppingKey: true) == .weak)
        #expect(try quality(id: 603, catalogYear: 2021, rowYear: 1999, droppingKey: true) == .weak)
        #expect(try quality(id: 603, catalogYear: 1999, rowYear: 1999, droppingKey: true) == .trusted)
    }

    @Test func aMatchCarriesDetailsAndQuality() throws {
        let details = Fixture.details()
        let match = TMDBMatch(details: details, quality: .weak)
        #expect(match.details == details)
        #expect(match.quality == .weak)
    }
}

import Foundation
import Testing
@testable import IPTVMetadata

/// Frische gespeicherter MDBList-Wertungen (B-909, Plan Abschnitt 5).
@Suite struct MDBListFreshnessTests {
    private let day: TimeInterval = 24 * 60 * 60
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }
    /// 2026-11-23 12:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_795_435_200)

    private func fresh(
        age: TimeInterval, unknown: Bool = false, year: Int? = 1999
    ) -> Bool {
        MDBListFreshness.isFresh(
            fetchedAt: now.addingTimeInterval(-age), isUnknown: unknown, releaseYear: year, now: now, calendar: calendar
        )
    }

    @Test func theConstants() {
        #expect(MDBListFreshness.standardMaxAge == 7 * day)
        #expect(MDBListFreshness.currentYearMaxAge == 1 * day)
        #expect(MDBListFreshness.unknownMaxAge == 3 * day)
    }

    @Test func standardTitlesAreFreshForSevenDays() {
        #expect(fresh(age: 0))
        #expect(fresh(age: 7 * day - 1))
        #expect(!fresh(age: 7 * day), "genau sieben Tage ist nicht mehr jünger")
        #expect(!fresh(age: 7 * day + 1))
        #expect(!fresh(age: 30 * day))
    }

    @Test func titlesWithoutAYearUseSevenDays() {
        #expect(fresh(age: 6 * day, year: nil))
        #expect(!fresh(age: 8 * day, year: nil))
    }

    @Test func titlesOfTheCurrentYearAreFreshForOneDay() {
        #expect(fresh(age: day - 1, year: 2026))
        #expect(!fresh(age: day, year: 2026))
        #expect(!fresh(age: 2 * day, year: 2026))
    }

    @Test func otherYearsKeepSevenDays() {
        #expect(fresh(age: 3 * day, year: 2025))
        #expect(fresh(age: 3 * day, year: 2027), "ein künftiges Erscheinungsjahr ist nicht das laufende")
    }

    @Test func theUnknownMarkerLastsThreeDays() {
        #expect(fresh(age: 3 * day - 1, unknown: true))
        #expect(!fresh(age: 3 * day, unknown: true))
        #expect(!fresh(age: 4 * day, unknown: true))
        #expect(fresh(age: 2 * day, unknown: true, year: 2026), "unbekannt schlägt die Jahresregel (3 statt 1 Tag)")
    }

    @Test func aFetchDateInTheFutureIsNotFresh() {
        #expect(!fresh(age: -1))
        #expect(!fresh(age: -30 * day))
        #expect(!fresh(age: -1, unknown: true))
    }

    @Test func theCurrentYearFollowsTheCalendar() {
        // 2026-12-31 23:30 UTC ist in Tokio schon 2027.
        let lateNew = Date(timeIntervalSince1970: 1_798_759_800)
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo") ?? .gmt
        let fetched = lateNew.addingTimeInterval(-2 * day)
        #expect(MDBListFreshness.isFresh(fetchedAt: fetched, isUnknown: false, releaseYear: 2026, now: lateNew, calendar: calendar) == false)
        #expect(MDBListFreshness.isFresh(fetchedAt: fetched, isUnknown: false, releaseYear: 2026, now: lateNew, calendar: tokyo) == true)
    }
}

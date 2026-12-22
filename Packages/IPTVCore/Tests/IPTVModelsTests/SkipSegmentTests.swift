import Foundation
import Testing
@testable import IPTVModels

/// B-907 — Werttypen für überspringbare Abschnitte: Kanonisierung statt Vertrauen in Eingaben.
@Suite struct SkipSegmentTests {
    @Test func validSegmentIsKept() {
        let segment = SkipSegment(kind: .intro, start: 12, end: 70)
        #expect(segment?.start == 12)
        #expect(segment?.end == 70)
        #expect(segment?.kind == .intro)
    }

    @Test func startAtZeroIsAllowed() {
        #expect(SkipSegment(kind: .recap, start: 0, end: 30) != nil)
    }

    @Test func invalidNumbersAreRejected() {
        #expect(SkipSegment(kind: .intro, start: -1, end: 10) == nil)
        #expect(SkipSegment(kind: .intro, start: 10, end: 10) == nil)
        #expect(SkipSegment(kind: .intro, start: 20, end: 10) == nil)
        #expect(SkipSegment(kind: .intro, start: .nan, end: 10) == nil)
        #expect(SkipSegment(kind: .intro, start: 0, end: .infinity) == nil)
        #expect(SkipSegment(kind: .intro, start: -.infinity, end: 10) == nil)
    }

    @Test func episodeSegmentsDropsWrongKindInSlot() {
        let recap = SkipSegment(kind: .recap, start: 0, end: 20)
        let segments = EpisodeSegments(intro: recap)
        #expect(segments.intro == nil)
        #expect(segments.isEmpty)
    }

    @Test func episodeSegmentsKeepsSlotsAndCounts() {
        let intro = SkipSegment(kind: .intro, start: 5, end: 60)
        let outro = SkipSegment(kind: .outro, start: 2400, end: 2700)
        let segments = EpisodeSegments(intro: intro, outro: outro, introSubmissionCount: 3, outroSubmissionCount: -2)
        #expect(segments.intro == intro)
        #expect(segments.outro == outro)
        #expect(segments.recap == nil)
        #expect(segments.introSubmissionCount == 3)
        #expect(segments.outroSubmissionCount == nil)
        #expect(segments.all.count == 2)
        #expect(!segments.isEmpty)
    }

    @Test func numberingRequiresPositiveValues() {
        #expect(EpisodeNumbering(season: 1, episode: 1) != nil)
        #expect(EpisodeNumbering(season: 0, episode: 1) == nil)
        #expect(EpisodeNumbering(season: 1, episode: 0) == nil)
        #expect(EpisodeNumbering(season: -1, episode: 3) == nil)
    }

    @Test func referenceAcceptsSevenAndEightDigitIDs() {
        #expect(EpisodeSegmentReference(imdbID: "tt0944947", season: 1, episode: 2) != nil)
        #expect(EpisodeSegmentReference(imdbID: "tt1234567", season: 1, episode: 2) != nil)
        #expect(EpisodeSegmentReference(imdbID: "tt12345678", season: 1, episode: 2) != nil)
    }

    @Test(arguments: [
        "", "tt", "tt123456", "tt123456789", "TT1234567", "1234567", "tt12a4567",
        "tt1234567\n", " tt1234567", "tt١٢٣٤٥٦٧", "nm1234567"
    ])
    func referenceRejectsMalformedIDs(_ id: String) {
        #expect(EpisodeSegmentReference(imdbID: id, season: 1, episode: 1) == nil)
    }

    @Test func referenceRejectsBadNumbering() {
        #expect(EpisodeSegmentReference(imdbID: "tt1234567", season: 0, episode: 1) == nil)
    }

    @Test func referenceEqualityNeedsAllThreeParts() throws {
        let a = try #require(EpisodeSegmentReference(imdbID: "tt1234567", season: 1, episode: 2))
        #expect(a == EpisodeSegmentReference(imdbID: "tt1234567", season: 1, episode: 2))
        #expect(a != EpisodeSegmentReference(imdbID: "tt1234568", season: 1, episode: 2))
        #expect(a != EpisodeSegmentReference(imdbID: "tt1234567", season: 2, episode: 2))
        #expect(a != EpisodeSegmentReference(imdbID: "tt1234567", season: 1, episode: 3))
    }
}

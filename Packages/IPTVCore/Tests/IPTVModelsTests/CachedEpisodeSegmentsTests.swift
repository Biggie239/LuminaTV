import Foundation
import Testing
@testable import IPTVModels

/// B-907 — die lokale Zeile der Abschnittsmarken: Kanonisierung beim Lesen, Rohwerte, Referenz.
@Suite struct CachedEpisodeSegmentsTests {
    @Test func aNewRowIsEmptyAndTrustedWithAnUnreadableReference() {
        let row = CachedEpisodeSegments()
        #expect(row.segments.isEmpty)
        #expect(row.resultKind == .notFound)
        #expect(row.boundFromTrustedContext)
        #expect(row.reference == nil)
        #expect(row.noIntro == nil && row.noRecap == nil && row.noOutro == nil)
    }

    @Test func setSegmentsRoundTripsThroughTheValueTypes() {
        let row = CachedEpisodeSegments(
            streamID: "e", imdbID: "tt0123456", season: 1, episode: 2, resultKind: .found
        )
        let segments = EpisodeSegments(
            intro: SkipSegment(kind: .intro, start: 5, end: 60),
            outro: SkipSegment(kind: .outro, start: 2400, end: 2700),
            introSubmissionCount: 3, outroSubmissionCount: 1
        )
        row.setSegments(segments)
        #expect(row.segments == segments)
        row.setSegments(EpisodeSegments())
        #expect(row.segments.isEmpty)
        #expect(row.introStart == nil && row.outroEnd == nil)
    }

    @Test func brokenStoredNumbersReadBackAsNoSegment() {
        let row = CachedEpisodeSegments()
        row.introStart = 90
        row.introEnd = 10
        row.recapStart = -1
        row.recapEnd = 5
        row.outroStart = 100
        #expect(row.segments.isEmpty)
    }

    @Test func theReferenceNeedsAValidIMDbIDAndNumbering() {
        #expect(CachedEpisodeSegments(imdbID: "tt0123456", season: 1, episode: 1).reference != nil)
        #expect(CachedEpisodeSegments(imdbID: "0123456", season: 1, episode: 1).reference == nil)
        #expect(CachedEpisodeSegments(imdbID: "tt0123456", season: 0, episode: 1).reference == nil)
        #expect(CachedEpisodeSegments(imdbID: "tt0123456", season: 1, episode: 0).reference == nil)
    }

    @Test func anUnknownRawKindReadsAsNotFound() {
        let row = CachedEpisodeSegments(resultKind: .found)
        row.resultKindRawValue = "spaeter"
        #expect(row.resultKind == .notFound)
        for kind in EpisodeSegmentsResultKind.allCases {
            row.resultKind = kind
            #expect(row.resultKind == kind)
        }
    }
}

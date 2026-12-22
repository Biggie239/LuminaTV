import Foundation
import IPTVModels
import Testing
@testable import IPTVPlayback

/// B-898 R9-7 (PR A): Die Beruhigung der Anteile ändert nie die Auswahl; diese gilt immer gegen die
/// aktuelle Dauer, genau wie beim Knopf.
@Suite struct EpisodeSegmentMarksCalmingTests {
    private static func seg(_ kind: SkipSegmentKind, _ start: TimeInterval, _ end: TimeInterval) -> SkipSegment {
        guard let segment = SkipSegment(kind: kind, start: start, end: end) else {
            preconditionFailure("Testsegment ungültig")
        }
        return segment
    }

    /// Was der Knopf an `position` bei dieser Dauer anbietet.
    private static func button(_ segments: EpisodeSegments, position: TimeInterval, duration: TimeInterval) -> SkipOffer {
        var state = SkipOfferState(segments: segments)
        return state.evaluate(SkipOfferInput(
            position: position, duration: duration, isPlaying: true, hasNextEpisode: true, autoplayEnabled: false
        ))
    }

    private static let borderline = EpisodeSegments(intro: seg(.intro, 10, 90), recap: seg(.recap, 0, 8))

    @Test("Dauer 99,8 auf 100,2 (Intro rückt unter die 90-%-Grenze): Marken und Knopf stimmen überein")
    func selectionGrowsAcrossTheNinetyPercentBorder() {
        let before = EpisodeSegmentMarks(segments: Self.borderline, duration: 99.8)
        #expect(before.marks.map(\.kind) == [.recap], "Intro-Ziel 90 liegt über 90 % von 99,8")
        let after = before.updated(segments: Self.borderline, duration: 100.2)
        #expect(after == EpisodeSegmentMarks(segments: Self.borderline, duration: 100.2))
        #expect(after.marks.map(\.kind) == [.recap, .intro])
        #expect(Self.button(Self.borderline, position: 20, duration: 100.2) == .skip(kind: .intro, target: 90))
    }

    @Test("Dauer 100,2 auf 99,8 (Intro fällt über die 90-%-Grenze): die Intro-Marke bleibt nicht stehen")
    func selectionShrinksAcrossTheNinetyPercentBorder() {
        let before = EpisodeSegmentMarks(segments: Self.borderline, duration: 100.2)
        #expect(before.marks.map(\.kind) == [.recap, .intro])
        let after = before.updated(segments: Self.borderline, duration: 99.8)
        #expect(after == EpisodeSegmentMarks(segments: Self.borderline, duration: 99.8))
        #expect(after.marks.map(\.kind) == [.recap])
        #expect(Self.button(Self.borderline, position: 20, duration: 99.8) == .none)
    }

    @Test("Abspann, dessen Start durch eine kleine Dauerkorrektur hinter das Ende fällt, verschwindet")
    func outroFallingBehindTheEndAfterASmallCorrectionDisappears() {
        let set = EpisodeSegments(outro: Self.seg(.outro, 2_700.3, 2_705))
        let before = EpisodeSegmentMarks(segments: set, duration: 2_700.6)
        #expect(before.marks.map(\.kind) == [.outro])
        #expect(before.updated(segments: set, duration: 2_700.2) == .none)
    }

    @Test("Gekappter Abspann-Endpunkt bleibt exakt 1, in beiden Richtungen der Beruhigung",
          arguments: [(2_700.499, 2_700.501), (2_700.501, 2_700.499)])
    func clippedOutroEndStaysExactlyOne(from: TimeInterval, to: TimeInterval) {
        let set = EpisodeSegments(outro: Self.seg(.outro, 2_500, 2_708))
        let first = EpisodeSegmentMarks(segments: set, duration: from)
        let second = first.updated(segments: set, duration: to)
        #expect(second.marks.map(\.kind) == [.outro], "gleiche Auswahl")
        let outro = second.marks.first
        #expect((outro?.end ?? 0) > (outro?.start ?? 1), "positives Intervall")
        #expect(outro?.end == 1, "gekappt: exakt Anteil 1")
        #expect(second == first, "ruhig: keine neue Veröffentlichung")
    }

    @Test("Dieselbe Auswahl bei kleiner Dauerabweichung bleibt ruhig, auch mit Kappung am Ende")
    func sameSelectionStaysCalmEvenWhenClippedAtTheEnd() {
        let set = EpisodeSegments(intro: Self.seg(.intro, 10, 70), outro: Self.seg(.outro, 2_500, 2_708))
        let first = EpisodeSegmentMarks(segments: set, duration: 2_700.499)
        #expect(first.marks.last?.end == 1)
        let second = first.updated(segments: set, duration: 2_700.501)
        #expect(second == first)
        #expect(second.marks.allSatisfy { $0.end <= 1 })
    }
}

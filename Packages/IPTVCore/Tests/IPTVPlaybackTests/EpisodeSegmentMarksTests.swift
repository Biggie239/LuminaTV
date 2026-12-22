import Foundation
import IPTVModels
import Testing
@testable import IPTVPlayback

/// B-898 R9-7 (PR A): Normierung der geprüften Abschnitte auf Anteile der Dauer, ohne Uhr.
@Suite struct EpisodeSegmentMarksTests {
    private static let duration: TimeInterval = 2_700

    private static func seg(_ kind: SkipSegmentKind, _ start: TimeInterval, _ end: TimeInterval) -> SkipSegment {
        guard let segment = SkipSegment(kind: kind, start: start, end: end) else {
            preconditionFailure("Testsegment ungültig")
        }
        return segment
    }

    private static func marks(
        intro: SkipSegment? = nil, recap: SkipSegment? = nil, outro: SkipSegment? = nil,
        duration: TimeInterval? = EpisodeSegmentMarksTests.duration
    ) -> EpisodeSegmentMarks {
        EpisodeSegmentMarks(segments: EpisodeSegments(intro: intro, recap: recap, outro: outro), duration: duration)
    }

    private static let full = EpisodeSegments(
        intro: seg(.intro, 10, 70), recap: seg(.recap, 70, 100), outro: seg(.outro, 2_500, 2_700)
    )

    // MARK: - Leere Fälle

    @Test("Dauer fehlt, 0, negativ oder nicht endlich: leer", arguments: [
        nil, 0, -1, TimeInterval.nan, TimeInterval.infinity, -TimeInterval.infinity
    ] as [TimeInterval?])
    func unknownDurationIsEmpty(duration: TimeInterval?) {
        let marks = EpisodeSegmentMarks(segments: Self.full, duration: duration)
        #expect(marks.isEmpty)
        #expect(marks == .none)
        #expect(marks.spans.isEmpty)
    }

    @Test("keine Abschnitte: leer")
    func noSegmentsIsEmpty() {
        #expect(Self.marks() == .none)
    }

    @Test("Dauer unter einer halben Sekunde: kein Absturz, nur endliche Anteile in 0 bis 1")
    func tinyDurationStaysFinite() {
        for duration in [0.000_001, 0.1, 0.3, 0.49, 0.5] {
            let marks = EpisodeSegmentMarks(segments: Self.full, duration: duration)
            for mark in marks.marks {
                #expect(mark.start.isFinite && mark.end.isFinite)
                #expect(0 <= mark.start && mark.start < mark.end && mark.end <= 1)
            }
            // Ein Intro von 60 s passt in so eine Folge nie (zu lang für die Hälfte-Regel): nie ein Intro.
            #expect(!marks.marks.contains { $0.kind == .intro })
        }
    }

    // MARK: - Normierung

    @Test("nur Intro: ein Anteilsbereich gegen die Dauer")
    func introOnly() throws {
        let marks = Self.marks(intro: Self.seg(.intro, 10, 70))
        let mark = try #require(marks.marks.first)
        #expect(marks.marks.count == 1)
        #expect(mark.kind == .intro)
        #expect(mark.start == 10 / Self.duration)
        #expect(mark.end == 70 / Self.duration)
        #expect(marks.spans == [mark.start..<mark.end])
    }

    @Test("alle drei: aufsteigend, höchstens drei, Art je Marke")
    func allThreeAscending() {
        let marks = EpisodeSegmentMarks(segments: Self.full, duration: Self.duration)
        #expect(marks.marks.map(\.kind) == [.intro, .recap, .outro])
        #expect(marks.marks.count <= 3)
        #expect(marks.marks.map(\.start) == marks.marks.map(\.start).sorted())
    }

    @Test("Rückblick und Intro überlappen: der frühere gewinnt, der spätere beginnt, wo der frühere endet")
    func overlapEarlierWins() throws {
        let marks = Self.marks(intro: Self.seg(.intro, 10, 70), recap: Self.seg(.recap, 40, 120))
        #expect(marks.marks.map(\.kind) == [.intro, .recap])
        let intro = try #require(marks.marks.first)
        let recap = try #require(marks.marks.last)
        #expect(intro.end == 70 / Self.duration)
        #expect(recap.start == 70 / Self.duration)
        #expect(recap.end == 120 / Self.duration)
        #expect(intro.end <= recap.start)
    }

    @Test("Rückblick vor dem Intro: der frühere gewinnt unabhängig von der Art")
    func overlapEarlierWinsWhenRecapIsFirst() throws {
        let marks = Self.marks(intro: Self.seg(.intro, 50, 120), recap: Self.seg(.recap, 10, 80))
        #expect(marks.marks.map(\.kind) == [.recap, .intro])
        let recap = try #require(marks.marks.first)
        let intro = try #require(marks.marks.last)
        #expect(recap.end == 80 / Self.duration)
        #expect(intro.start == 80 / Self.duration)
    }

    @Test("ganz verdeckter Abschnitt fällt weg")
    func fullyCoveredSegmentDisappears() {
        let marks = Self.marks(intro: Self.seg(.intro, 10, 200), recap: Self.seg(.recap, 50, 100))
        #expect(marks.marks.map(\.kind) == [.intro])
    }

    @Test("Intro und Rückblick beginnen gleichzeitig: genau eine Marke je Art, keine Überlappung")
    func sameStartHasNoOverlap() {
        let marks = Self.marks(intro: Self.seg(.intro, 10, 70), recap: Self.seg(.recap, 10, 40))
        for pair in zip(marks.marks, marks.marks.dropFirst()) { #expect(pair.0.end <= pair.1.start) }
        #expect(!marks.isEmpty)
    }

    @Test("angrenzende Abschnitte bleiben getrennt")
    func adjacentStaysSeparate() {
        let marks = Self.marks(intro: Self.seg(.intro, 10, 70), recap: Self.seg(.recap, 70, 130))
        #expect(marks.marks.count == 2)
        #expect(marks.marks[0].end == marks.marks[1].start)
    }

    @Test("Abspann über das Ende hinaus (bis 10 s erlaubt): Ende wird auf 1 gekappt")
    func outroBeyondTheEndIsClamped() throws {
        let marks = Self.marks(outro: Self.seg(.outro, 2_500, 2_710))
        let outro = try #require(marks.marks.first)
        #expect(outro.end == 1)
        #expect(outro.start == 2_500 / Self.duration)
    }

    @Test("Abspann beginnt hinter dem Ende: fällt weg")
    func outroStartingBehindTheEndDisappears() {
        let marks = Self.marks(outro: Self.seg(.outro, 2_701, 2_705), duration: 2_700.4)
        #expect(marks.isEmpty)
    }

    @Test("Abspann bis 10 s hinter dem Ende bekommt nicht plötzlich Breite, wenn die Dauer um Zehntel wächst")
    func outroBehindTheEndGrowsContinuously() {
        let outro = Self.seg(.outro, 2_700.5, 2_708)
        let before = EpisodeSegmentMarks(segments: EpisodeSegments(outro: outro), duration: 2_700.4)
        let after = EpisodeSegmentMarks(segments: EpisodeSegments(outro: outro), duration: 2_700.6)
        #expect(before.isEmpty)
        let outroMark = after.marks.first { $0.kind == .outro }
        let width = (outroMark?.end ?? 0) - (outroMark?.start ?? 0)
        #expect(width > 0, "nach der Verlängerung gibt es eine Abspannmarke mit Breite")
        #expect(width < 0.000_1, "stetig klein statt eines Sprungs auf sichtbare Breite")
    }

    @Test("Abspann auch ohne nächste Folge: markiert (E4)")
    func outroIsMarkedRegardlessOfAnyNextEpisode() {
        #expect(Self.marks(outro: Self.seg(.outro, 2_500, 2_700)).marks.map(\.kind) == [.outro])
    }

    // MARK: - Unplausible Abschnitte

    @Test("unplausible Abschnitte fallen weg: zu kurz, zu lang, falsche Hälfte, Ziel über 90 %")
    func implausibleSegmentsAreDropped() {
        #expect(Self.marks(intro: Self.seg(.intro, 10, 14)).isEmpty, "zu kurz")
        #expect(Self.marks(intro: Self.seg(.intro, 10, 700)).isEmpty, "zu lang")
        #expect(Self.marks(intro: Self.seg(.intro, 1_400, 1_460)).isEmpty, "Intro in der zweiten Hälfte")
        #expect(Self.marks(outro: Self.seg(.outro, 100, 200)).isEmpty, "Abspann in der ersten Hälfte")
        #expect(Self.marks(intro: Self.seg(.intro, 10, 560), duration: 600).isEmpty, "Ziel über 90 %")
        #expect(Self.marks(outro: Self.seg(.outro, 2_500, 2_711)).isEmpty, "Abspann mehr als 10 s hinter dem Ende")
    }

    @Test("alle Anteile liegen in 0 bis 1, Beginn vor Ende, endlich")
    func everyShareIsInRange() {
        let segments = [
            Self.full,
            EpisodeSegments(intro: Self.seg(.intro, 0, 45), outro: Self.seg(.outro, 2_690, 2_710)),
            EpisodeSegments(recap: Self.seg(.recap, 5, 600))
        ]
        for duration in [60.0, 1_000, 2_700, 7_200.7] {
            for set in segments {
                for mark in EpisodeSegmentMarks(segments: set, duration: duration).marks {
                    #expect(mark.start.isFinite && mark.end.isFinite)
                    #expect(0 <= mark.start && mark.start < mark.end && mark.end <= 1)
                }
            }
        }
    }

    // MARK: - Beruhigung des Nenners (F4)

    @Test("Dauer 2700,0 und 2700,4: dieselben Marken über die Beruhigung")
    func smallDurationJitterGivesTheSameMarks() {
        let first = EpisodeSegmentMarks(segments: Self.full, duration: 2_700)
        #expect(first.updated(segments: Self.full, duration: 2_700.4) == first)
    }

    @Test("an der Rundungsgrenze 2700,499 und 2700,501: keine neue Veröffentlichung")
    func noRepublicationAtTheRoundingBoundary() {
        let first = EpisodeSegmentMarks(segments: Self.full, duration: 2_700.499)
        let second = first.updated(segments: Self.full, duration: 2_700.501)
        #expect(second == first)
        #expect(second.updated(segments: Self.full, duration: 2_700.499) == first)
    }

    @Test("eine wirklich andere Dauer rechnet neu")
    func aDifferentDurationRenormalises() throws {
        let first = EpisodeSegmentMarks(segments: Self.full, duration: 2_700)
        let other = first.updated(segments: Self.full, duration: 3_000)
        #expect(other != first)
        #expect(other == EpisodeSegmentMarks(segments: Self.full, duration: 3_000))
        let intro = try #require(other.marks.first)
        #expect(intro.end == 70.0 / 3_000)
    }

    @Test("andere Abschnitte bei fast gleicher Dauer rechnen neu")
    func otherSegmentsRecomputeEvenWithSettledDuration() {
        let first = EpisodeSegmentMarks(segments: Self.full, duration: 2_700)
        let intro = EpisodeSegments(intro: Self.seg(.intro, 20, 100))
        #expect(first.updated(segments: intro, duration: 2_700.2).marks.count == 1)
    }

    @Test("fehlende Dauer in updated: leer; danach andere Dauer rechnet frisch")
    func missingDurationEmptiesAndNextDurationStartsFresh() {
        let first = EpisodeSegmentMarks(segments: Self.full, duration: 2_700)
        #expect(first.updated(segments: Self.full, duration: nil) == .none)
        #expect(first.updated(segments: Self.full, duration: .nan) == .none)
        let fresh = EpisodeSegmentMarks.none.updated(segments: Self.full, duration: 2_700.4)
        #expect(fresh == EpisodeSegmentMarks(segments: Self.full, duration: 2_700.4))
    }

    // MARK: - Gleichwertigkeit mit dem Knopf

    @Test("Raster: Bietet der Automat einen Knopf an, liegt die Position in einer Marke derselben Art")
    func everyOfferedButtonLiesInsideAMarkOfTheSameKind() {
        let sets = [
            Self.full,
            EpisodeSegments(intro: Self.seg(.intro, 10, 120), recap: Self.seg(.recap, 60, 200)),
            EpisodeSegments(intro: Self.seg(.intro, 0, 45), outro: Self.seg(.outro, 2_400, 2_710)),
            EpisodeSegments(recap: Self.seg(.recap, 30, 90), outro: Self.seg(.outro, 1_500, 2_650))
        ]
        for set in sets {
            let marks = EpisodeSegmentMarks(segments: set, duration: Self.duration)
            var state = SkipOfferState(segments: set)
            var offered = 0
            for step in 0...Int(Self.duration) {
                let position = Double(step)
                let offer = state.evaluate(SkipOfferInput(
                    position: position, duration: Self.duration, isPlaying: true,
                    hasNextEpisode: true, autoplayEnabled: false
                ))
                let kind: SkipSegmentKind
                switch offer {
                case .none: continue
                case let .skip(skipKind, _): kind = skipKind
                case .nextEpisode: kind = .outro
                }
                offered += 1
                let inside = marks.marks.contains {
                    $0.kind == kind && $0.start * Self.duration <= position + 1e-9
                        && position < $0.end * Self.duration + 1e-9
                }
                #expect(inside, "Position \(position) mit Knopf \(kind) liegt in keiner Marke")
            }
            #expect(offered > 0)
        }
    }

    @Test("ohne nächste Folge: kein Abspann-Knopf, die Marke bleibt (E4); Intro-Knopf wie zuvor")
    func withoutNextEpisodeTheButtonIsGoneButTheMarkStays() {
        let set = EpisodeSegments(
            intro: Self.seg(.intro, 10, 70), recap: Self.seg(.recap, 10, 40), outro: Self.seg(.outro, 2_500, 2_700)
        )
        var state = SkipOfferState(segments: set)
        let intro = state.evaluate(SkipOfferInput(
            position: 20, duration: Self.duration, isPlaying: true, hasNextEpisode: false, autoplayEnabled: false
        ))
        let credits = state.evaluate(SkipOfferInput(
            position: 2_550, duration: Self.duration, isPlaying: true, hasNextEpisode: false, autoplayEnabled: false
        ))
        #expect(intro == .skip(kind: .intro, target: 70))
        #expect(credits == .none)
        #expect(EpisodeSegmentMarks(segments: set, duration: Self.duration).marks.last?.kind == .outro)
    }
}

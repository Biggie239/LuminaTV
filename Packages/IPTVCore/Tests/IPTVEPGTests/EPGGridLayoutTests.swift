import Testing
import Foundation
@testable import IPTVEPG

/// Die reine Raster-Rechnung (B-878 B2): Fenster, Koordinaten, Segmente, Laufzustand, Zeitplan, Tage.
/// Alle Zeiten fest und in UTC — keine Wanduhr (B-887).
@Suite struct EPGGridLayoutTests {
    /// 2023-11-15 00:00:00 UTC.
    private let midnight = Date(timeIntervalSince1970: 1_700_006_400)
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func at(_ minutes: Double) -> Date { midnight.addingTimeInterval(minutes * 60) }
    private func range(_ from: Double, _ to: Double) -> Range<Date> { at(from)..<at(to) }
    private func programme(_ title: String, _ from: Double, _ to: Double) -> GridProgramme {
        GridProgramme(title: title, start: at(from), stop: at(to))
    }
    /// Fenster 00:00 ..< 06:00 — klein genug zum Rechnen im Kopf.
    private var small: Range<Date> { range(0, 360) }

    // MARK: - Fenster

    @Test func anchorFloorsToTheHalfHour() {
        #expect(EPGGridLayout.anchor(for: at(12 * 60 + 47), calendar: utc) == at(12 * 60 + 30))
        #expect(EPGGridLayout.anchor(for: at(12 * 60 + 30), calendar: utc) == at(12 * 60 + 30))
        #expect(EPGGridLayout.anchor(for: at(12 * 60 + 29.99), calendar: utc) == at(12 * 60))
    }

    @Test func anchorRoundsInLocalTimeForQuarterHourZones() {
        var nepal = Calendar(identifier: .gregorian)
        nepal.timeZone = TimeZone(secondsFromGMT: 5 * 3600 + 45 * 60)!
        // Ortszeit 12:47 -> Anker 12:30 Ortszeit, also UTC 06:45.
        let now = at(7 * 60 + 2)
        #expect(EPGGridLayout.anchor(for: now, calendar: nepal) == at(6 * 60 + 45))
    }

    @Test func windowReachesTwelveHoursBackAndTwentyFourForward() {
        let window = EPGGridLayout.window(anchor: at(12 * 60))
        #expect(window.lowerBound == at(0))
        #expect(window.upperBound == at(36 * 60))
        #expect(EPGGridLayout.pastSpan == 12 * 3600)
    }

    @Test func fetchLimitForTheDefaultWindowIs440() {
        #expect(EPGGridLayout.fetchLimit(for: range(0, 36 * 60)) == 440)
        #expect(EPGGridLayout.fetchLimit(for: range(0, 60)) == 12 + 8)
        #expect(EPGGridLayout.fetchLimit(for: range(60, 60)) == 8)
    }

    // MARK: - Koordinaten

    @Test func xAndWidthScaleWithPointsPerMinute() {
        let window = small
        #expect(EPGGridLayout.x(for: at(0), in: window, pointsPerMinute: 4) == 0)
        #expect(EPGGridLayout.x(for: at(90), in: window, pointsPerMinute: 4) == 360)
        #expect(EPGGridLayout.x(for: at(-10), in: window, pointsPerMinute: 4) == -40)
        #expect(EPGGridLayout.width(of: range(30, 60), pointsPerMinute: 5) == 150)
        #expect(EPGGridLayout.contentWidth(of: window, pointsPerMinute: 4) == 1440)
    }

    // MARK: - Segmente

    @Test func aChannelWithoutProgrammesIsOneGap() {
        #expect(EPGGridLayout.segments(programmes: [], window: small) == [.gap(small)])
    }

    @Test func anEmptyWindowYieldsNoSegments() {
        #expect(EPGGridLayout.segments(programmes: [programme("A", 0, 60)], window: range(10, 10)).isEmpty)
    }

    @Test func gapsFillTheSpacesBetweenProgrammesAndAtBothEnds() {
        let a = programme("A", 60, 120)
        let b = programme("B", 150, 210)
        let result = EPGGridLayout.segments(programmes: [b, a], window: small)
        #expect(result == [
            .gap(range(0, 60)), .programme(a, range: range(60, 120)), .gap(range(120, 150)),
            .programme(b, range: range(150, 210)), .gap(range(210, 360))
        ])
    }

    @Test func clippingKeepsTheRealTimesOnBothEdges() {
        let early = programme("Früh", -60, 30)
        let late = programme("Spät", 330, 420)
        let result = EPGGridLayout.segments(programmes: [early, late], window: small)
        #expect(result == [
            .programme(early, range: range(0, 30)), .gap(range(30, 330)),
            .programme(late, range: range(330, 360))
        ])
        #expect(result.first?.programme?.start == at(-60))
        #expect(result.last?.programme?.stop == at(420))
    }

    @Test func programmesCompletelyOutsideTheWindowAreDropped() {
        let result = EPGGridLayout.segments(
            programmes: [programme("Davor", -120, -10), programme("Danach", 400, 460)], window: small
        )
        #expect(result == [.gap(small)])
    }

    @Test func theEarlierStartWinsAnOverlap() {
        let long = programme("Lang", 0, 120)
        let overlapping = programme("Überlappt", 60, 180)
        let inside = programme("Innen", 30, 60)
        let result = EPGGridLayout.segments(programmes: [overlapping, inside, long], window: small)
        // `Innen` liegt vollständig in `Lang` und entfällt; `Überlappt` behält nur den Rest.
        #expect(result == [
            .programme(long, range: range(0, 120)),
            .programme(overlapping, range: range(120, 180)),
            .gap(range(180, 360))
        ])
    }

    @Test func equalStartsKeepTheFirstListedProgramme() {
        let first = programme("Erste", 0, 60)
        let second = programme("Zweite", 0, 90)
        let result = EPGGridLayout.segments(programmes: [first, second], window: small)
        #expect(result.first == .programme(first, range: range(0, 60)))
        #expect(result[1] == .programme(second, range: range(60, 90)))
    }

    @Test func zeroAndNegativeDurationProgrammesAreIgnored() {
        let result = EPGGridLayout.segments(
            programmes: [programme("Null", 60, 60), programme("Negativ", 90, 80)], window: small
        )
        #expect(result == [.gap(small)])
    }

    @Test func aGapUnderOneMinuteMergesIntoTheLongerNeighbour() {
        let a = programme("A", 0, 100)
        let b = programme("B", 100.5, 160)
        let result = EPGGridLayout.segments(programmes: [a, b], window: range(0, 160))
        // Nachbarn: A (100 min) ist länger als B (59,5 min) -> A wächst bis 100:30.
        #expect(result == [
            .programme(a, range: at(0)..<at(100.5)), .programme(b, range: range(100.5, 160))
        ])
    }

    @Test func aProgrammeUnderOneMinuteIsAbsorbedAndKeepsNoSegment() {
        let a = programme("A", 0, 60)
        let blink = programme("Blitz", 60, 60.5)
        let b = programme("B", 60.5, 120)
        let result = EPGGridLayout.segments(programmes: [a, blink, b], window: range(0, 120))
        #expect(result.count == 2)
        #expect(result.allSatisfy { $0.programme?.title != "Blitz" })
        // Gleichstand der Nachbarn nicht gegeben (A 60 min, B 59,5 min) -> A.
        #expect(result[0].range == at(0)..<at(60.5))
    }

    @Test func aShortFirstSegmentMergesForward() {
        let blink = programme("Blitz", 0, 0.5)
        let a = programme("A", 0.5, 60)
        let result = EPGGridLayout.segments(programmes: [blink, a], window: range(0, 60))
        #expect(result == [.programme(a, range: range(0, 60))])
    }

    @Test func segmentsAreGaplessNonOverlappingAndCoverTheWindow() {
        // Deterministische Pseudo-Zufallsfolge, damit der Test ohne Zufall reproduzierbar bleibt.
        var seed: UInt64 = 42
        func next(_ upper: Double) -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(seed >> 33).truncatingRemainder(dividingBy: upper * 10) / 10
        }
        for round in 0..<50 {
            let programmes = (0..<12).map { index -> GridProgramme in
                let start = next(400) - 20
                return programme("P\(round)-\(index)", start, start + next(120))
            }
            let result = EPGGridLayout.segments(programmes: programmes, window: small)
            #expect(result.first?.range.lowerBound == small.lowerBound)
            #expect(result.last?.range.upperBound == small.upperBound)
            for (left, right) in zip(result, result.dropFirst()) {
                #expect(left.range.upperBound == right.range.lowerBound)
            }
            #expect(result.allSatisfy { $0.range.lowerBound < $0.range.upperBound })
            #expect(result.dropLast().allSatisfy {
                $0.range.upperBound.timeIntervalSince($0.range.lowerBound) >= 60
            } || result.count == 1)
        }
    }

    // MARK: - Laufzustand

    @Test func stateAtTheBoundaries() {
        let start = at(60)
        let stop = at(120)
        #expect(EPGGridLayout.state(start: start, stop: stop, at: at(59.99)) == .upcoming)
        #expect(EPGGridLayout.state(start: start, stop: stop, at: start) == .running)
        #expect(EPGGridLayout.state(start: start, stop: stop, at: at(119.99)) == .running)
        #expect(EPGGridLayout.state(start: start, stop: stop, at: stop) == .past)
        #expect(EPGGridLayout.state(of: programme("A", 60, 120), at: at(90)) == .running)
    }

    // MARK: - Zeitplan der Spur

    @Test func timelineBoundariesStartAtTheWindowLowerBound() {
        // Nur künftige Grenzen: ohne den ersten Eintrag wäre der Erstzustand unbestimmt.
        let future = programme("Später", 200, 260)
        let segments = EPGGridLayout.segments(programmes: [future], window: small)
        let boundaries = EPGGridLayout.timelineBoundaries(segments: segments, window: small)
        #expect(boundaries == [at(0), at(200), at(260)])
    }

    @Test func timelineBoundariesAreSortedUniqueAndIncludeRealTimesInsideTheWindow() {
        let a = programme("A", -30, 60)
        let b = programme("B", 60, 120)
        let segments = EPGGridLayout.segments(programmes: [a, b], window: small)
        let boundaries = EPGGridLayout.timelineBoundaries(segments: segments, window: small)
        #expect(boundaries == [at(0), at(60), at(120)])
        #expect(boundaries == boundaries.sorted())
        #expect(Set(boundaries).count == boundaries.count)
    }

    @Test func aLaneWithoutProgrammesHasOnlyTheStartBoundary() {
        let segments = EPGGridLayout.segments(programmes: [], window: small)
        #expect(EPGGridLayout.timelineBoundaries(segments: segments, window: small) == [at(0)])
    }

    // MARK: - Gerenderte Segmente deckeln

    private func manySegments() -> [EPGGridLayout.Segment] {
        // 36 Sendungen à 10 Minuten im 6-Stunden-Fenster.
        let programmes = (0..<36).map { programme("P\($0)", Double($0) * 10, Double($0) * 10 + 10) }
        return EPGGridLayout.segments(programmes: programmes, window: small)
    }

    @Test func underTheCapEverythingIsRendered() {
        let segments = manySegments()
        let rendered = EPGGridLayout.renderedSegments(segments, visible: range(60, 120), maxCount: 40)
        #expect(rendered.segments == segments)
        #expect(rendered.leading == nil && rendered.trailing == nil)
    }

    @Test func overTheCapEverythingTouchingTheViewportStays() {
        let segments = manySegments()
        let visible = range(100, 160) // sechs Sendungen P10...P15
        let rendered = EPGGridLayout.renderedSegments(segments, visible: visible, maxCount: 10)
        #expect(rendered.segments.count == 10)
        let titles = Set(rendered.segments.compactMap { $0.programme?.title })
        for index in 10...15 { #expect(titles.contains("P\(index)")) }
        #expect(rendered.leading == range(0, rendered.segments[0].range.lowerBound.timeIntervalSince(midnight) / 60))
        #expect(rendered.trailing?.upperBound == small.upperBound)
    }

    @Test func renderedSegmentsAndPlaceholdersCoverTheLaneWithoutOverlap() {
        let segments = manySegments()
        let rendered = EPGGridLayout.renderedSegments(segments, visible: range(300, 330), maxCount: 5)
        let leading = rendered.leading
        let trailing = rendered.trailing
        #expect(leading?.lowerBound == small.lowerBound)
        #expect(leading?.upperBound == rendered.segments.first?.range.lowerBound)
        #expect(rendered.segments.last?.range.upperBound == trailing?.lowerBound)
        #expect(trailing?.upperBound == small.upperBound)
    }

    @Test func aViewportBroaderThanTheCapIsTrimmedAroundItsCenter() {
        let segments = manySegments()
        let rendered = EPGGridLayout.renderedSegments(segments, visible: range(0, 360), maxCount: 6)
        #expect(rendered.segments.count == 6)
        // Die Mitte (03:00) bleibt im gebauten Teil.
        #expect(rendered.segments.contains { $0.range.contains(at(180)) })
    }

    @Test func anEmptyLaneRendersNothing() {
        let rendered = EPGGridLayout.renderedSegments([], visible: small, maxCount: 4)
        #expect(rendered.segments.isEmpty && rendered.leading == nil && rendered.trailing == nil)
    }

    // MARK: - Tag, Mitternacht, Striche

    @Test func dayOffsetsAreRelativeToToday() {
        let now = at(12 * 60)
        #expect(EPGGridLayout.day(containing: at(12 * 60), now: now, calendar: utc).offsetFromToday == 0)
        #expect(EPGGridLayout.day(containing: at(-60), now: now, calendar: utc).offsetFromToday == -1)
        #expect(EPGGridLayout.day(containing: at(25 * 60), now: now, calendar: utc).offsetFromToday == 1)
        #expect(EPGGridLayout.day(containing: at(49 * 60), now: now, calendar: utc).offsetFromToday == 2)
        #expect(EPGGridLayout.day(containing: at(13 * 60), now: now, calendar: utc).start == midnight)
    }

    @Test func midnightMarkersLieStrictlyInsideTheWindow() {
        // Fenster 00:00 ..< 36:00: Mitternacht am linken Rand zählt nicht, die bei 24:00 schon.
        let window = EPGGridLayout.window(anchor: at(12 * 60))
        #expect(EPGGridLayout.midnightMarkers(in: window, calendar: utc) == [at(24 * 60)])
        // Fenster 18:00 ..< 06:00 des Folgetags -> eine Marke.
        #expect(EPGGridLayout.midnightMarkers(in: range(18 * 60, 30 * 60), calendar: utc) == [at(24 * 60)])
        #expect(EPGGridLayout.midnightMarkers(in: range(60, 120), calendar: utc).isEmpty)
    }

    @Test func tickDatesAlignToLocalMultiples() {
        let ticks = EPGGridLayout.tickDates(in: range(20, 200), step: 3600, calendar: utc)
        #expect(ticks == [at(60), at(120), at(180)])
        let halves = EPGGridLayout.tickDates(in: range(0, 90), step: 1800, calendar: utc)
        #expect(halves == [at(0), at(30), at(60)])
        #expect(EPGGridLayout.tickDates(in: small, step: 0, calendar: utc).isEmpty)
    }
}

import Testing
import Foundation
@testable import IPTVEPG

/// Bauplan einer Spur: Bei durchgehenden 5-Minuten-Sendungen muss der echte
/// sichtbare Ausschnitt immer vollständig gebaut sein — unmittelbar vor und nach jeder Stufengrenze
/// des Vorrats und nach einer Breitenänderung (Drehen, Fenstergröße). Feste Zeiten, keine Wanduhr.
@Suite struct EPGGridRenderPlanTests {
    /// 2023-11-15 12:00:00 UTC als Anker — Fenster 00:00 ..< +36 h.
    private let anchor = Date(timeIntervalSince1970: 1_700_006_400 + 12 * 3600)
    private var window: Range<Date> { EPGGridLayout.window(anchor: anchor) }

    /// Sichtbare Dauern in Minuten, abgeleitet aus den Maßen der App: iPhone AX (76), iPhone (122),
    /// iPad AX quer (180), schmales Fenster unter 700 pt (237), iPad quer (277), iPhone quer (304).
    private let spans: [Double] = [76, 122, 180, 237, 277, 304]

    /// Durchgehende 5-Minuten-Sendungen über das ganze Fenster.
    private var fiveMinuteSegments: [EPGGridLayout.Segment] {
        var programmes: [GridProgramme] = []
        var cursor = window.lowerBound
        var index = 0
        while cursor < window.upperBound {
            let stop = cursor.addingTimeInterval(5 * 60)
            programmes.append(GridProgramme(title: "S\(index)", start: cursor, stop: stop))
            cursor = stop
            index += 1
        }
        return EPGGridLayout.segments(programmes: programmes, window: window)
    }

    /// Wie die App: Der linke Rand wird als Viertelstunde verfolgt.
    private func quarter(of leading: Date) -> Date {
        let offset = leading.timeIntervalSince(window.lowerBound)
        return window.lowerBound.addingTimeInterval((offset / (15 * 60)).rounded(.down) * 15 * 60)
    }

    private func missing(
        _ segments: [EPGGridLayout.Segment], leading: Date, span: TimeInterval
    ) -> [Range<Date>] {
        let plan = EPGGridLayout.renderPlan(leadingTime: quarter(of: leading), visibleSpan: span, window: window)
        let rendered = EPGGridLayout.renderedSlice(
            segments, plan: plan, maxCount: EPGGridLayout.renderBudget(visibleSpan: span)
        )
        let built = Set(rendered.map(\.range.lowerBound))
        let viewport = leading..<min(window.upperBound, leading.addingTimeInterval(span))
        return segments
            .filter { $0.range.overlaps(viewport) && !built.contains($0.range.lowerBound) }
            .map(\.range)
    }

    @Test func theRealViewportIsFullyBuiltAroundEveryBucketBoundary() {
        let segments = fiveMinuteSegments
        #expect(segments.count == 432)
        let nudges: [TimeInterval] = [-15, -14, -1, -0.5, 0, 0.5, 1, 14, 15, 29].map { $0 * 60 }
        for spanMinutes in spans {
            let span = spanMinutes * 60
            var boundary = window.lowerBound.addingTimeInterval(EPGGridLayout.buildStep)
            while boundary.addingTimeInterval(span + 30 * 60) < window.upperBound {
                for nudge in nudges {
                    let leading = boundary.addingTimeInterval(nudge)
                    let gaps = missing(segments, leading: leading, span: span)
                    #expect(gaps.isEmpty, "Lücke bei \(spanMinutes) min, \(nudge / 60) min um die Grenze: \(gaps.count)")
                }
                boundary = boundary.addingTimeInterval(EPGGridLayout.buildStep)
            }
        }
    }

    @Test func aWiderViewportAtTheSameLeadingEdgeIsFullyBuilt() {
        let segments = fiveMinuteSegments
        // Hochformat → Querformat und zurück, am selben linken Rand kurz vor einer Stufengrenze.
        let leading = window.lowerBound.addingTimeInterval(2 * EPGGridLayout.buildStep - 7 * 60)
        for span in [122.0, 304, 277, 76].map({ $0 * 60 }) {
            #expect(missing(segments, leading: leading, span: span).isEmpty)
        }
    }

    @Test func theBudgetGrowsWithTheViewport() {
        // Die bisherige feste 64 reicht für 304 Minuten in 5-Minuten-Sendungen nicht (62 sichtbar).
        #expect(EPGGridLayout.renderBudget(visibleSpan: 122 * 60) == 64)
        #expect(EPGGridLayout.renderBudget(visibleSpan: 304 * 60) >= 61 + 16)
        #expect(EPGGridLayout.renderBudget(visibleSpan: 277 * 60) >= 56 + 16)
    }

    @Test func thePlanOnlyChangesInSteps() {
        let span: TimeInterval = 122 * 60
        let base = window.lowerBound.addingTimeInterval(5 * 3600)
        let first = EPGGridLayout.renderPlan(leadingTime: base, visibleSpan: span, window: window)
        // Innerhalb derselben Viertelstunde: identisch.
        #expect(EPGGridLayout.renderPlan(leadingTime: base.addingTimeInterval(14 * 60), visibleSpan: span, window: window) == first)
        // Nächste Viertelstunde: nur der sichtbare Teil wandert, der Vorrat bleibt.
        let next = EPGGridLayout.renderPlan(leadingTime: base.addingTimeInterval(15 * 60), visibleSpan: span, window: window)
        #expect(next.build == first.build)
        #expect(next.visible != first.visible)
        // Der Vorrat enthält den sichtbaren Teil immer.
        for minutes in stride(from: 0.0, to: 30 * 60, by: 7) {
            let plan = EPGGridLayout.renderPlan(
                leadingTime: window.lowerBound.addingTimeInterval(minutes * 60), visibleSpan: 304 * 60, window: window
            )
            #expect(plan.build.lowerBound <= plan.visible.lowerBound && plan.visible.upperBound <= plan.build.upperBound)
        }
    }

    /// Belegt den Befund: Der alte Weg (Vorrat als „sichtbar“, Deckel 64) ließ den Ausschnitt nahe
    /// der Stufengrenze leer.
    @Test func theOldBuildRangeAsVisibleLeftTheViewportEmptyNearTheBoundary() {
        let segments = fiveMinuteSegments
        let span: TimeInterval = 122 * 60
        let leading = window.lowerBound.addingTimeInterval(2 * EPGGridLayout.buildStep - 15 * 60)
        let bucketStart = window.lowerBound.addingTimeInterval(EPGGridLayout.buildStep)
        let oldRange = bucketStart.addingTimeInterval(-2 * 3600)..<bucketStart.addingTimeInterval(6 * 3600)
        let old = EPGGridLayout.renderedSegments(
            segments.filter { $0.range.overlaps(oldRange) }, visible: oldRange, maxCount: 64
        ).segments
        let built = Set(old.map(\.range.lowerBound))
        let viewport = leading..<leading.addingTimeInterval(span)
        #expect(segments.contains { $0.range.overlaps(viewport) && !built.contains($0.range.lowerBound) })
        #expect(missing(segments, leading: leading, span: span).isEmpty)
    }

    /// B-878 D: Nach einer langen Sendung am Vorratsrand muss die nächste Sendung gebaut sein —
    /// sonst hat der tvOS-Fokus rechts kein Ziel (Fokusweg-Protokoll, Sechs-Stunden-Sendung).
    @Test func theNextShowBeyondTheBuildRangeIsBuiltOnBothSides() {
        let start = window.lowerBound
        func at(_ hours: Double) -> Date { start.addingTimeInterval(hours * 3600) }
        let programmes = [
            GridProgramme(title: "Vorher", start: at(0), stop: at(2)),
            GridProgramme(title: "Kurz", start: at(12), stop: at(13)),
            GridProgramme(title: "Sechs Stunden", start: at(13), stop: at(19)),
            GridProgramme(title: "Danach", start: at(19), stop: at(20)),
            GridProgramme(title: "Weit danach", start: at(25), stop: at(26))
        ]
        let segments = EPGGridLayout.segments(programmes: programmes, window: window)
        let plan = EPGGridLayout.RenderPlan(build: at(12)..<at(18), visible: at(12)..<at(15))
        let titles = EPGGridLayout.renderedSlice(segments, plan: plan, maxCount: 64).compactMap(\.programme?.title)
        #expect(titles == ["Vorher", "Kurz", "Sechs Stunden", "Danach"])
        // Vor „Kurz" liegt eine Lücke und davor „Vorher": beide gehören dazu, nichts darüber hinaus.
        let rangeFromLater = EPGGridLayout.RenderPlan(build: at(19.5)..<at(24), visible: at(20)..<at(23))
        let later = EPGGridLayout.renderedSlice(segments, plan: rangeFromLater, maxCount: 64).compactMap(\.programme?.title)
        #expect(later == ["Sechs Stunden", "Danach", "Weit danach"])
    }
}

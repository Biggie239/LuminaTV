import Testing
import Foundation
@testable import IPTVEPG

/// Das Zeit-Cursor-Modell für den tvOS-Fokus (B-878).
@Suite struct EPGFocusCursorTests {
    private let midnight = Date(timeIntervalSince1970: 1_700_006_400)
    private func at(_ minutes: Double) -> Date { midnight.addingTimeInterval(minutes * 60) }
    private func range(_ from: Double, _ to: Double) -> Range<Date> { at(from)..<at(to) }
    /// 12-Stunden-Fenster, damit eine Sechs-Stunden-Sendung hineinpasst.
    private var window: Range<Date> { range(0, 720) }

    private struct Item {
        let title: String
        let from: Double
        let to: Double
        init(_ title: String, _ from: Double, _ to: Double) {
            self.title = title
            self.from = from
            self.to = to
        }
    }

    private func lane(_ items: [Item]) -> [EPGGridLayout.Segment] {
        EPGGridLayout.segments(
            programmes: items.map { GridProgramme(title: $0.title, start: at($0.from), stop: at($0.to)) },
            window: window
        )
    }

    private func title(_ segments: [EPGGridLayout.Segment], _ index: Int?) -> String? {
        index.flatMap { segments[$0].programme?.title }
    }

    @Test func verticalMoveLandsOnTheSegmentContainingTheCursor() {
        let shortLane = lane([Item("A", 0, 30), Item("B", 30, 60), Item("C", 60, 90), Item("D", 90, 720)])
        let target = EPGFocusCursor.focusTarget(in: shortLane, cursor: at(65), now: at(65))
        #expect(title(shortLane, target) == "C")
    }

    @Test func aSixHourProgrammeNextToShortOnesKeepsTheCursorTime() {
        let long = lane([Item("Film", 0, 360), Item("Nachrichten", 360, 420)])
        let short = lane([Item("A", 0, 30), Item("B", 30, 60), Item("C", 60, 90), Item("D", 90, 120),
                          Item("E", 120, 150), Item("F", 150, 180), Item("G", 180, 210), Item("H", 210, 720)])
        // Der Cursor steht bei 03:10 im Film. Runter: Spur mit kurzen Sendungen -> G (03:00-03:30).
        let cursor = at(190)
        #expect(title(short, EPGFocusCursor.focusTarget(in: short, cursor: cursor, now: at(10))) == "G")
        // Und wieder hoch: derselbe Cursor trifft den Film, nicht dessen Beginn.
        #expect(title(long, EPGFocusCursor.focusTarget(in: long, cursor: cursor, now: at(10))) == "Film")
    }

    @Test func movingRightSetsTheCursorToTheNextProgrammesStart() throws {
        let segments = lane([Item("A", 0, 60), Item("B", 60, 90)])
        let move = try #require(EPGFocusCursor.horizontalMove(
            from: 0, direction: .right, in: segments, now: at(10)
        ))
        #expect(segments[move.index].programme?.title == "B")
        #expect(move.cursor == at(60))
    }

    @Test func movingLeftIntoAProgrammeThatStartsLeftOfTheViewportUsesTheViewportEdge() throws {
        let segments = lane([Item("Film", 0, 360), Item("B", 360, 420)])
        let visible = range(120, 300) // Bild beginnt mitten im Film
        let move = try #require(EPGFocusCursor.horizontalMove(
            from: 1, direction: .left, in: segments, now: at(10), visible: visible
        ))
        #expect(segments[move.index].programme?.title == "Film")
        #expect(move.cursor == at(120))
    }

    @Test func movingIntoAProgrammeEntirelyLeftOfTheViewportUsesItsStart() throws {
        let segments = lane([Item("Alt", 0, 60), Item("Jetzt", 60, 120)])
        let move = try #require(EPGFocusCursor.horizontalMove(
            from: 1, direction: .left, in: segments, now: at(70), visible: range(90, 200)
        ))
        #expect(move.cursor == at(0))
    }

    @Test func movingSkipsQuietFillersButStopsAtTheGapContainingNow() throws {
        // Lücke 30-60 liegt in der Vergangenheit (now = 100): übersprungen.
        let segments = lane([Item("A", 0, 30), Item("B", 60, 90)])
        let right = try #require(EPGFocusCursor.horizontalMove(
            from: 0, direction: .right, in: segments, now: at(100)
        ))
        #expect(segments[right.index].programme?.title == "B")
        // Die Lücke 90-720 enthält now = 100: rechts von B fokussierbar.
        let beyond = try #require(EPGFocusCursor.horizontalMove(
            from: right.index, direction: .right, in: segments, now: at(100)
        ))
        #expect(segments[beyond.index].programme == nil)
        #expect(segments[beyond.index].range.contains(at(100)))
    }

    @Test func movingBeyondTheLaneEndsReturnsNil() {
        let segments = lane([Item("A", 0, 720)])
        #expect(EPGFocusCursor.horizontalMove(from: 0, direction: .right, in: segments, now: at(10)) == nil)
        #expect(EPGFocusCursor.horizontalMove(from: 0, direction: .left, in: segments, now: at(10)) == nil)
        #expect(EPGFocusCursor.horizontalMove(from: 5, direction: .left, in: segments, now: at(10)) == nil)
    }

    @Test func aLaneWithoutProgrammesAlwaysHasATarget() {
        let empty = lane([])
        #expect(EPGFocusCursor.focusTarget(in: empty, cursor: at(100), now: at(100)) == 0)
        // Auch wenn `now` außerhalb des Fensters liegt, bleibt ein Ziel.
        #expect(EPGFocusCursor.focusTarget(in: empty, cursor: at(100), now: at(5000)) == 0)
    }

    @Test func noSegmentsMeansNoTarget() {
        #expect(EPGFocusCursor.focusTarget(in: [], cursor: at(0), now: at(0)) == nil)
    }

    @Test func aCursorInAQuietFillerFallsBackToTheNearestFocusableSegment() {
        // now = 400 (Lücke 90-720 enthält now nicht -> nur A und B fokussierbar, jetzt 0-720?).
        let segments = lane([Item("A", 0, 30), Item("B", 60, 90), Item("C", 600, 720)])
        // Cursor 100 liegt in der Lücke 90-600: näher an B (10 min) als an C (500 min).
        let target = EPGFocusCursor.focusTarget(in: segments, cursor: at(100), now: at(650))
        #expect(title(segments, target) == "B")
    }

    @Test func theCursorAtASegmentBoundaryBelongsToTheLaterSegment() {
        let segments = lane([Item("A", 0, 60), Item("B", 60, 120), Item("C", 120, 720)])
        #expect(title(segments, EPGFocusCursor.focusTarget(in: segments, cursor: at(60), now: at(10))) == "B")
    }

    @Test func focusabilityFollowsTheRules() {
        let gapNow = EPGGridLayout.Segment.gap(range(0, 100))
        let gapLater = EPGGridLayout.Segment.gap(range(200, 300))
        let programme = EPGGridLayout.Segment.programme(
            GridProgramme(title: "P", start: at(0), stop: at(10)), range: range(0, 10)
        )
        #expect(EPGFocusCursor.isFocusable(gapNow, now: at(50)))
        #expect(!EPGFocusCursor.isFocusable(gapLater, now: at(50)))
        #expect(EPGFocusCursor.isFocusable(programme, now: at(50)))
    }

    // MARK: - tvOS: Cursor und Zeitachse nach einem Fokuswechsel (B-878 D)

    @Test func movingRightKeepsTheCursorAtTheVisibleLeftEdgeForAShowThatBeganEarlier() {
        let visible = range(120, 300)
        #expect(EPGFocusCursor.cursor(afterMovingTo: range(60, 480), direction: .right, visible: visible) == at(120))
        #expect(EPGFocusCursor.cursor(afterMovingTo: range(200, 230), direction: .right, visible: visible) == at(200))
        // Ganz rechts vom Bild: Beginn der Sendung, die Achse folgt über `leadingTime`.
        #expect(EPGFocusCursor.cursor(afterMovingTo: range(320, 350), direction: .right, visible: visible) == at(320))
    }

    @Test func movingLeftIntoAShowFullyLeftOfTheViewTargetsItsLastStretch() {
        let visible = range(420, 600)
        // Sechs-Stunden-Sendung ganz links vom Bild: nur ihre letzte halbe Stunde, nicht ihr Beginn.
        #expect(EPGFocusCursor.cursor(afterMovingTo: range(30, 390), direction: .left, visible: visible) == at(360))
        // Kurze Sendung: ihr Beginn (das letzte Stück ist die ganze Sendung).
        #expect(EPGFocusCursor.cursor(afterMovingTo: range(380, 400), direction: .left, visible: visible) == at(380))
        // Ragt ins Bild: der erste sichtbare Zeitpunkt.
        #expect(EPGFocusCursor.cursor(afterMovingTo: range(300, 450), direction: .left, visible: visible) == at(420))
    }

    @Test func theAxisStaysWhenTheFocusedShowIsAlreadyVisible() {
        // Sechs-Stunden-Sendung in der Nachbarspur, Cursor mitten im Bild: kein Sprung.
        let leading = EPGFocusCursor.leadingTime(
            current: at(120), visibleSpan: 180 * 60, focusing: range(0, 360), cursor: at(150),
            window: window
        )
        #expect(leading == at(120))
    }

    @Test func theAxisShiftsOnlyAsFarAsNeededToRevealTheNextShow() {
        // Nächste Sendung beginnt rechts vom Bild: so weit, dass 30 Minuten davon plus Rand sichtbar sind.
        let leading = EPGFocusCursor.leadingTime(
            current: at(120), visibleSpan: 180 * 60, focusing: range(320, 440), cursor: at(320),
            window: window
        )
        #expect(leading == at(320 + 30 + 15 - 180))
        // Nach links: der Fokuspunkt steht mit Rand rechts vom linken Bildrand.
        let back = EPGFocusCursor.leadingTime(
            current: at(420), visibleSpan: 180 * 60, focusing: range(30, 390), cursor: at(360),
            window: window
        )
        #expect(back == at(345))
    }

    @Test func theAxisIsClampedToTheWindow() {
        let start = EPGFocusCursor.leadingTime(
            current: at(60), visibleSpan: 180 * 60, focusing: range(0, 30), cursor: at(0),
            window: window
        )
        #expect(start == at(0))
        let end = EPGFocusCursor.leadingTime(
            current: at(300), visibleSpan: 180 * 60, focusing: range(690, 720), cursor: at(690),
            window: window
        )
        #expect(end == at(540))
    }

    @Test func aLongShowSeenFromAVerticalMoveIsClampedToItsRange() {
        // Cursor liegt hinter dem Ende der fokussierten Sendung (nächstgelegenes Ziel): der
        // Fokuspunkt ist ihr letzter Zeitpunkt, die Achse rückt nur bis dorthin.
        let leading = EPGFocusCursor.leadingTime(
            current: at(300), visibleSpan: 180 * 60, focusing: range(100, 200), cursor: at(400),
            window: window
        )
        #expect(leading < at(300))
        #expect(leading > at(100))
    }
}

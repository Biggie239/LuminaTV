import Testing
import Foundation
@testable import IPTVEPG

/// B-1006: Die waagerechte Zeitachse hält ihre Randzeit über Größen-, Maßstabs- und Fensterwechsel
/// stabil — unabhängig davon, in welcher Reihenfolge Geometrie- und Maßwechsel eintreffen.
@Suite("EPGGridHorizontalAxis")
struct EPGGridHorizontalAxisTests {
    /// 2023-11-15 15:00:00 UTC als Anker -> Fenster 03:00 ..< +36 h.
    private let anchor = Date(timeIntervalSince1970: 1_700_006_400 + 15 * 3600)
    private var window: Range<Date> { EPGGridLayout.window(anchor: anchor) }

    private func atMinutesFromWindowStart(_ minutes: Double) -> Date {
        window.lowerBound.addingTimeInterval(minutes * 60)
    }

    private func narrowFrame(window: Range<Date>? = nil) -> EPGGridHorizontalAxis.Frame {
        let targetWindow = window ?? self.window
        return EPGGridHorizontalAxis.Frame(
            pointsPerMinute: 2.6,
            contentWidth: 88 + EPGGridLayout.contentWidth(of: targetWindow, pointsPerMinute: 2.6),
            window: targetWindow
        )
    }

    private func wideFrame(window: Range<Date>? = nil) -> EPGGridHorizontalAxis.Frame {
        let targetWindow = window ?? self.window
        return EPGGridHorizontalAxis.Frame(
            pointsPerMinute: 4.5,
            contentWidth: 104 + EPGGridLayout.contentWidth(of: targetWindow, pointsPerMinute: 4.5),
            window: targetWindow
        )
    }

    private func accessibilityNarrowFrame() -> EPGGridHorizontalAxis.Frame {
        EPGGridHorizontalAxis.Frame(
            pointsPerMinute: 2.6 * 1.5,
            contentWidth: 112 + EPGGridLayout.contentWidth(of: window, pointsPerMinute: 2.6 * 1.5),
            window: window
        )
    }

    private func settledNarrowAxis(atMinutes minutes: Double) -> EPGGridHorizontalAxis {
        let narrow = narrowFrame()
        let start = atMinutesFromWindowStart(minutes)
        var axis = EPGGridHorizontalAxis()
        let initial = axis.frameChanged(to: narrow, fallbackNow: start)
        #expect(initial.scrollToX == narrow.offset(for: start))
        let landed = axis.receive(
            geometry: .init(offsetX: narrow.offset(for: start), contentWidth: narrow.contentWidth, containerWidth: 402),
            in: narrow
        )
        #expect(landed == .none)
        #expect(!axis.isRepositioning)
        return axis
    }

    @Test func staleGeometryBeforeFrameChangeDoesNotCorruptLeadingTimeOnUnfold() {
        // Exaktes B-1006-Szenario: 14:30 = 690 min ab 03:00 -> schmal 1794 pt, breit 3105 pt.
        var axis = settledNarrowAxis(atMinutes: 690)
        let wide = wideFrame()
        let oldOffset = narrowFrame().offset(for: atMinutesFromWindowStart(690)) // 1794 pt

        // Weg 1: onScrollGeometryChange feuert VOR onChange(of: metrics) mit alter Breite UND neuem Rahmen.
        #expect(axis.receive(
            geometry: .init(offsetX: oldOffset, contentWidth: narrowFrame().contentWidth, containerWidth: 800),
            in: wide
        ) == .none)
        // Weg 2: onScrollGeometryChange feuert VOR onChange(of: metrics) mit bereits neuer Breite, aber altem Versatz!
        #expect(axis.receive(
            geometry: .init(offsetX: oldOffset, contentWidth: wide.contentWidth, containerWidth: 800),
            in: wide
        ) == .none)
        #expect(axis.leadingTime == atMinutesFromWindowStart(690))

        // Erst jetzt läuft frameChanged: Ziel muss 3105 pt sein, nicht 1755 pt (09:30).
        let reposition = axis.frameChanged(to: wide, fallbackNow: atMinutesFromWindowStart(0))
        #expect(reposition.scrollToX == wide.offset(for: atMinutesFromWindowStart(690)))
        #expect(!reposition.animated)
        #expect(axis.isRepositioning)

        // Landung am neuen Ziel schließt die Neupositionierung ab.
        let settled = axis.receive(
            geometry: .init(offsetX: wide.offset(for: atMinutesFromWindowStart(690)), contentWidth: wide.contentWidth, containerWidth: 800),
            in: wide
        )
        #expect(settled == .none)
        #expect(!axis.isRepositioning)
        #expect(axis.leadingTime == atMinutesFromWindowStart(690))
    }

    @Test func foldingBackFromWideToNarrowPreservesLeadingTime() {
        var axis = settledNarrowAxis(atMinutes: 697) // 14:37 — nicht auf Viertelstunde gerundet!
        let narrow = narrowFrame()
        let wide = wideFrame()

        let unfold = axis.frameChanged(to: wide, fallbackNow: atMinutesFromWindowStart(0))
        #expect(unfold.scrollToX == wide.offset(for: atMinutesFromWindowStart(697)))
        _ = axis.receive(
            geometry: .init(offsetX: wide.offset(for: atMinutesFromWindowStart(697)), contentWidth: wide.contentWidth, containerWidth: 800),
            in: wide
        )
        #expect(axis.leadingTime == atMinutesFromWindowStart(697))

        // Zuklappen: alter breiter Versatz (3136,5 pt) darf unter schmalem Maßstab nicht als ~23:00 gedeutet werden.
        let wideOffset = wide.offset(for: atMinutesFromWindowStart(697))
        #expect(axis.receive(
            geometry: .init(offsetX: wideOffset, contentWidth: narrow.contentWidth, containerWidth: 402),
            in: narrow
        ) == .none)
        let fold = axis.frameChanged(to: narrow, fallbackNow: atMinutesFromWindowStart(0))
        #expect(fold.scrollToX == narrow.offset(for: atMinutesFromWindowStart(697)))
        _ = axis.receive(
            geometry: .init(offsetX: narrow.offset(for: atMinutesFromWindowStart(697)), contentWidth: narrow.contentWidth, containerWidth: 402),
            in: narrow
        )
        #expect(axis.leadingTime == atMinutesFromWindowStart(697))
    }

    @Test func clampedFirstScrollToNearWindowEndRetriesOnceNewContentWidthArrives() {
        // Nutzer steht bei 31 Stunden (1860 min): schmal 4836 pt, breit 8370 pt (> schmale Gesamtbreite 5704 pt!).
        var axis = settledNarrowAxis(atMinutes: 1860)
        let narrow = narrowFrame()
        let wide = wideFrame()
        let targetX = wide.offset(for: atMinutesFromWindowStart(1860)) // 8370 pt

        let first = axis.frameChanged(to: wide, fallbackNow: atMinutesFromWindowStart(0))
        #expect(first.scrollToX == targetX)

        // Der erste Sprung traf noch die alte Inhaltsbreite (5704) und wurde auf 4904 pt geklemmt.
        let whileOldWidth = axis.receive(
            geometry: .init(offsetX: 4904, contentWidth: narrow.contentWidth, containerWidth: 800),
            in: wide
        )
        #expect(whileOldWidth == .none)
        #expect(axis.isRepositioning)

        // Sobald die neue Inhaltsbreite (9824) anliegt, liegt der Versatz noch bei 4904 -> Nachsprung auf 8370!
        let retry = axis.receive(
            geometry: .init(offsetX: 4904, contentWidth: wide.contentWidth, containerWidth: 800),
            in: wide
        )
        #expect(retry.scrollToX == targetX)
        #expect(!retry.animated)

        // Landung bei 8370 schließt ab.
        let done = axis.receive(
            geometry: .init(offsetX: targetX, contentWidth: wide.contentWidth, containerWidth: 800),
            in: wide
        )
        #expect(done == .none)
        #expect(!axis.isRepositioning)
        #expect(axis.leadingTime == atMinutesFromWindowStart(1860))
    }

    @Test func rightEdgeClampSettlesCleanlyWithoutInfiniteRetries() {
        // Ganz rechts im schmalen Fenster: 2040 min -> im breiten Fenster (9824 - 800 = 9024) ist maxOffsetX kleiner als 9180!
        var axis = settledNarrowAxis(atMinutes: 2040)
        let wide = wideFrame()
        let maxWideOffset = wide.contentWidth - 800 // 9024 pt < 9180 pt

        let unfold = axis.frameChanged(to: wide, fallbackNow: atMinutesFromWindowStart(0))
        #expect(unfold.scrollToX == wide.offset(for: atMinutesFromWindowStart(2040)))

        // Der ScrollView klemmt auf maxOffsetX (9024): gilt als angekommen und übernimmt die geklemmte Randzeit.
        let settled = axis.receive(
            geometry: .init(offsetX: maxWideOffset, contentWidth: wide.contentWidth, containerWidth: 800),
            in: wide
        )
        #expect(settled.scrollToX == nil)
        #expect(!axis.isRepositioning)
        #expect(axis.leadingTime == wide.date(for: maxWideOffset))
    }

    @Test func leftEdgeZeroOffsetSettlesCleanlyOnUnfold() {
        var axis = settledNarrowAxis(atMinutes: 0)
        let wide = wideFrame()

        // Vor frameChanged verwirft receive jede Meldung ohne Seiteneffekt.
        #expect(axis.receive(
            geometry: .init(offsetX: 0, contentWidth: wide.contentWidth, containerWidth: 800),
            in: wide
        ) == .none)

        let unfold = axis.frameChanged(to: wide, fallbackNow: atMinutesFromWindowStart(690))
        #expect(unfold.scrollToX == 0)
        #expect(axis.isRepositioning)

        // Die erste Messung nach frameChanged bei Versatz 0 schließt sofort ab.
        let settled = axis.receive(
            geometry: .init(offsetX: 0, contentWidth: wide.contentWidth, containerWidth: 800),
            in: wide
        )
        #expect(settled == .none)
        #expect(!axis.isRepositioning)
        #expect(axis.leadingTime == atMinutesFromWindowStart(0))
    }

    @Test func accessibilityScaleChangePreservesLeadingTime() {
        var axis = settledNarrowAxis(atMinutes: 712)
        let ax = accessibilityNarrowFrame()

        let grow = axis.frameChanged(to: ax, fallbackNow: atMinutesFromWindowStart(0))
        #expect(grow.scrollToX == ax.offset(for: atMinutesFromWindowStart(712)))
        _ = axis.receive(
            geometry: .init(offsetX: ax.offset(for: atMinutesFromWindowStart(712)), contentWidth: ax.contentWidth, containerWidth: 402),
            in: ax
        )
        #expect(!axis.isRepositioning)
        #expect(axis.leadingTime == atMinutesFromWindowStart(712))
    }

    @Test func animatedScrollToNowIsNotInterruptedByIntermediateFramesAndSurvivesMidAnimationUnfold() {
        var axis = settledNarrowAxis(atMinutes: 300) // 08:00
        let narrow = narrowFrame()
        let wide = wideFrame()
        let nowLeading = atMinutesFromWindowStart(690) // 14:30

        let jump = axis.position(to: nowLeading, in: narrow, animated: true)
        #expect(jump.scrollToX == narrow.offset(for: nowLeading))
        #expect(jump.animated)
        #expect(jump.planLeadingTime == nowLeading)

        // Zwischenbild der Animation darf keinen abbrechenden Nachsprung auslösen.
        let mid = axis.receive(
            geometry: .init(offsetX: narrow.offset(for: atMinutesFromWindowStart(480)), contentWidth: narrow.contentWidth, containerWidth: 402),
            in: narrow
        )
        #expect(mid == .none)
        #expect(axis.leadingTime == nowLeading)

        // Aufklappen mitten in der Animation positioniert direkt aufs Ziel (14:30), nicht auf 11:00.
        let unfold = axis.frameChanged(to: wide, fallbackNow: atMinutesFromWindowStart(0))
        #expect(unfold.scrollToX == wide.offset(for: nowLeading))
        #expect(!unfold.animated)
    }

    @Test func userTouchCancelsPendingRepositionImmediately() {
        var axis = settledNarrowAxis(atMinutes: 690)
        let wide = wideFrame()
        _ = axis.frameChanged(to: wide, fallbackNow: atMinutesFromWindowStart(0))
        #expect(axis.isRepositioning)

        // Neue Breite liegt an, Nutzer fasst den ScrollView bei 2400 pt an.
        _ = axis.receive(
            geometry: .init(offsetX: 2400, contentWidth: wide.contentWidth, containerWidth: 800),
            in: wide
        )
        let cancel = axis.userInteractionStarted(in: wide)
        #expect(cancel.scrollToX == nil)
        #expect(!axis.isRepositioning)
        #expect(axis.leadingTime == wide.date(for: 2400))
    }

    @Test func normalScrollingTracksExactTimeButOnlyEmitsPlanOnQuarterChange() {
        var axis = settledNarrowAxis(atMinutes: 690) // 14:30 (Viertelstunde 46)
        let narrow = narrowFrame()

        // +7 Minuten (14:37): bleibt in Viertelstunde 46 -> kein Plan-Update, aber exakte leadingTime gemerkt.
        let withinQuarter = axis.receive(
            geometry: .init(offsetX: narrow.offset(for: atMinutesFromWindowStart(697)), contentWidth: narrow.contentWidth, containerWidth: 402),
            in: narrow
        )
        #expect(withinQuarter.planLeadingTime == nil)
        #expect(axis.leadingTime == atMinutesFromWindowStart(697))

        // +16 Minuten (14:46): Viertelstunde 47 -> Plan-Update mit 14:45.
        let nextQuarter = axis.receive(
            geometry: .init(offsetX: narrow.offset(for: atMinutesFromWindowStart(706)), contentWidth: narrow.contentWidth, containerWidth: 402),
            in: narrow
        )
        #expect(nextQuarter.planLeadingTime == atMinutesFromWindowStart(705))
        #expect(axis.leadingTime == atMinutesFromWindowStart(706))
    }

    @Test func retriesAreBoundedWhenScrollViewRefusesToMove() {
        var axis = settledNarrowAxis(atMinutes: 690)
        let wide = wideFrame()
        _ = axis.frameChanged(to: wide, fallbackNow: atMinutesFromWindowStart(0))

        for _ in 0..<EPGGridHorizontalAxis.maxRepositionRetries {
            let retry = axis.receive(
                geometry: .init(offsetX: 100, contentWidth: wide.contentWidth, containerWidth: 800),
                in: wide
            )
            #expect(retry.scrollToX == wide.offset(for: atMinutesFromWindowStart(690)))
        }
        // Nach dem Limit gibt die Achse auf statt endlos nachzuspringen.
        let exhausted = axis.receive(
            geometry: .init(offsetX: 100, contentWidth: wide.contentWidth, containerWidth: 800),
            in: wide
        )
        #expect(exhausted == .none)
        #expect(!axis.isRepositioning)
    }

    @Test func windowShiftRepositionsPreservingTimeAndIgnoresStaleOffset() {
        var axis = settledNarrowAxis(atMinutes: 690) // 14:30 im Fenster 03:00..
        let shiftedWindow = EPGGridLayout.window(anchor: anchor.addingTimeInterval(3600)) // 04:00..
        let shiftedFrame = narrowFrame(window: shiftedWindow)

        // Alter Versatz (1794 pt) darf im verschobenen Fenster nicht als 15:30 gedeutet werden.
        #expect(axis.receive(
            geometry: .init(offsetX: 1794, contentWidth: shiftedFrame.contentWidth, containerWidth: 402),
            in: shiftedFrame
        ) == .none)
        let move = axis.frameChanged(to: shiftedFrame, fallbackNow: atMinutesFromWindowStart(750))
        // 14:30 im neuen Fenster ab 04:00 = 630 min * 2,6 = 1638 pt.
        #expect(move.scrollToX == shiftedFrame.offset(for: atMinutesFromWindowStart(690)))
    }
}

extension EPGGridHorizontalAxisTests {
    @Test func phaseChangesWithUnsyncedShiftedWindowDoNotCorruptTimeOrSkipReposition() {
        let narrow = narrowFrame()
        let shiftedWindow = EPGGridLayout.window(anchor: anchor.addingTimeInterval(30 * 60)) // +30 min, gleiche Breite
        let shiftedFrame = narrowFrame(window: shiftedWindow)
        let targetTime = atMinutesFromWindowStart(690) // 14:30

        // Fall 1: Bedienbeginn vor frameChanged während eines offenen animierten Sprungs.
        var onTouch = settledNarrowAxis(atMinutes: 300)
        _ = onTouch.position(to: targetTime, in: narrow, animated: true)
        #expect(onTouch.userInteractionStarted(in: shiftedFrame) == .none)
        #expect(onTouch.leadingTime == targetTime)
        #expect(onTouch.isRepositioning)
        let repositionAfterTouch = onTouch.frameChanged(to: shiftedFrame, fallbackNow: atMinutesFromWindowStart(720))
        #expect(repositionAfterTouch.scrollToX == shiftedFrame.offset(for: targetTime))
        #expect(!repositionAfterTouch.animated)

        // Fall 2: Animationsende (idle) vor frameChanged mit gleich breitem, um 30 min verschobenem Fenster.
        var onIdle = settledNarrowAxis(atMinutes: 300)
        _ = onIdle.position(to: targetTime, in: narrow, animated: true)
        #expect(onIdle.scrollBecameIdle(in: shiftedFrame) == .none)
        #expect(onIdle.leadingTime == targetTime)
        #expect(onIdle.isRepositioning)
        let repositionAfterIdle = onIdle.frameChanged(to: shiftedFrame, fallbackNow: atMinutesFromWindowStart(720))
        #expect(repositionAfterIdle.scrollToX == shiftedFrame.offset(for: targetTime))
        #expect(!repositionAfterIdle.animated)
    }

    @Test func phaseChangesWithUnsyncedWidthChangeDoNotSkipReposition() {
        let narrow = narrowFrame()
        let wide = wideFrame()
        let targetTime = atMinutesFromWindowStart(690) // 14:30

        // Bedienbeginn vor frameChanged bei geänderter Inhaltsbreite.
        var onTouch = settledNarrowAxis(atMinutes: 300)
        _ = onTouch.position(to: targetTime, in: narrow, animated: true)
        #expect(onTouch.userInteractionStarted(in: wide) == .none)
        #expect(onTouch.leadingTime == targetTime)
        let repositionTouch = onTouch.frameChanged(to: wide, fallbackNow: atMinutesFromWindowStart(0))
        #expect(repositionTouch.scrollToX == wide.offset(for: targetTime))

        // Animationsende (idle) vor frameChanged bei geänderter Inhaltsbreite.
        var onIdle = settledNarrowAxis(atMinutes: 300)
        _ = onIdle.position(to: targetTime, in: narrow, animated: true)
        #expect(onIdle.scrollBecameIdle(in: wide) == .none)
        #expect(onIdle.leadingTime == targetTime)
        let repositionIdle = onIdle.frameChanged(to: wide, fallbackNow: atMinutesFromWindowStart(0))
        #expect(repositionIdle.scrollToX == wide.offset(for: targetTime))
    }

    @Test func scrollBecameIdleInSyncedFrameSettlesAnimatedJumpToMeasuredOffset() {
        var axis = settledNarrowAxis(atMinutes: 300)
        let narrow = narrowFrame()
        let targetTime = atMinutesFromWindowStart(690)
        _ = axis.position(to: targetTime, in: narrow, animated: true)

        // Animation stoppt leicht vor dem Ziel (z. B. bei 685 min) und geht in idle.
        let stoppedAt = atMinutesFromWindowStart(685)
        _ = axis.receive(
            geometry: .init(offsetX: narrow.offset(for: stoppedAt), contentWidth: narrow.contentWidth, containerWidth: 402),
            in: narrow
        )
        let settled = axis.scrollBecameIdle(in: narrow)
        #expect(settled.scrollToX == nil)
        #expect(!axis.isRepositioning)
        #expect(axis.leadingTime == stoppedAt)
    }

    @Test func userInteractionRightAfterWindowShiftDoesNotAdoptStaleSampleFromOldFrame() {
        var axis = settledNarrowAxis(atMinutes: 690) // lastSample gehört zu narrow (window ab 03:00, offset 1794)
        let shiftedWindow = EPGGridLayout.window(anchor: anchor.addingTimeInterval(30 * 60)) // +30 min, gleiche Breite
        let shiftedFrame = narrowFrame(window: shiftedWindow)

        let move = axis.frameChanged(to: shiftedFrame, fallbackNow: atMinutesFromWindowStart(720))
        #expect(move.scrollToX == shiftedFrame.offset(for: atMinutesFromWindowStart(690)))

        // Nutzer fasst sofort an, bevor ein frisches Geometry-Sample für shiftedFrame ankam:
        // Abbruch greift sofort, aber das alte Sample aus dem alten Fenster wird nicht unter shiftedFrame gedeutet.
        let cancel = axis.userInteractionStarted(in: shiftedFrame)
        #expect(cancel == .none)
        #expect(!axis.isRepositioning)
        #expect(axis.leadingTime == atMinutesFromWindowStart(690))
    }

    @Test func unsyncedGeometryBeforeWindowShiftIsNotStoredOrAdoptedOnTouch() {
        // Rahmen A bei 14:30 (690 min, Versatz 1794 pt), dann meldet SwiftUI
        // den alten Versatz (1794 pt) bereits unter dem gleich breiten, um 30 min verschobenen Rahmen B
        // noch VOR frameChanged. Ein anschließender Bedienbeginn vor einer frischen Messung darf diesen
        // verworfenen Versatz nicht als 15:00 übernehmen — 14:30 bleibt erhalten.
        var axis = settledNarrowAxis(atMinutes: 690)
        let shiftedWindow = EPGGridLayout.window(anchor: anchor.addingTimeInterval(30 * 60))
        let shiftedFrame = narrowFrame(window: shiftedWindow)

        #expect(axis.receive(
            geometry: .init(offsetX: 1794, contentWidth: shiftedFrame.contentWidth, containerWidth: 402),
            in: shiftedFrame
        ) == .none)

        let move = axis.frameChanged(to: shiftedFrame, fallbackNow: atMinutesFromWindowStart(720))
        #expect(move.scrollToX == shiftedFrame.offset(for: atMinutesFromWindowStart(690)))
        #expect(axis.isRepositioning)

        let cancel = axis.userInteractionStarted(in: shiftedFrame)
        #expect(cancel == .none)
        #expect(!axis.isRepositioning)
        #expect(axis.leadingTime == atMinutesFromWindowStart(690))
    }

    @Test func rapidNarrowToWideToNarrowStillIssuesCorrectionJumpAndKeepsLeadingTime() {
        // Schmal bei 14:30 bestätigt -> auf breit wechseln -> Zwischenversatz
        // mit noch schmaler Inhaltsbreite -> vor erster gültiger breiter Messung zurück auf schmal.
        // Die alte schmale Messung darf den Korrektursprung nicht unterdrücken.
        let narrow = narrowFrame()
        let wide = wideFrame()
        let targetTime = atMinutesFromWindowStart(690) // 14:30 (1794 pt schmal, 3105 pt breit)
        var axis = settledNarrowAxis(atMinutes: 690)

        let unfold = axis.frameChanged(to: wide, fallbackNow: atMinutesFromWindowStart(0))
        #expect(unfold.scrollToX == wide.offset(for: targetTime))

        // ScrollView hat sich schon verschoben (3105 pt), trägt aber noch nicht die breite Inhaltsbreite.
        #expect(axis.receive(
            geometry: .init(offsetX: 3105, contentWidth: narrow.contentWidth, containerWidth: 800),
            in: wide
        ) == .none)

        // Schnelles Zurückfalten auf schmal vor jeder gültigen breiten Messung: Korrektursprung nötig!
        let refold = axis.frameChanged(to: narrow, fallbackNow: atMinutesFromWindowStart(0))
        #expect(refold.scrollToX == narrow.offset(for: targetTime))
        #expect(axis.isRepositioning)
        #expect(axis.leadingTime == targetTime)

        // Erste abweichende schmale Messung (noch bei 3105 pt) darf 14:30 nicht überschreiben, sondern korrigiert nach.
        let retry = axis.receive(
            geometry: .init(offsetX: 3105, contentWidth: narrow.contentWidth, containerWidth: 402),
            in: narrow
        )
        #expect(retry.scrollToX == narrow.offset(for: targetTime))
        #expect(axis.leadingTime == targetTime)

        // Erst die Landung auf 1794 pt schließt ab.
        let settled = axis.receive(
            geometry: .init(offsetX: narrow.offset(for: targetTime), contentWidth: narrow.contentWidth, containerWidth: 402),
            in: narrow
        )
        #expect(settled == .none)
        #expect(!axis.isRepositioning)
        #expect(axis.leadingTime == targetTime)
    }
}

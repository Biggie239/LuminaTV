import SwiftUI
import Testing
import UIKit
import IPTVEPG
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-1006 (Hosted): Die waagerechte Zeitposition des echten `EPGGridView` bleibt über Größen- und
/// Maßwechsel stabil — beim Auf- und Zuklappen über die 700-pt-Schwelle (iPhone Duo / iPad-Fenster),
/// nach manuellem Scrollen (auch abseits voller Viertelstunden und nahe dem Fensterende), beim
/// Schriftgrößenwechsel sowie bei schrittweisen Breitenänderungen.
@Suite("EPGGridView · Zeitposition über Größenwechsel")
@MainActor struct EPGGridPositionStabilityHostedTests {
    @MainActor @Observable
    final class Box {
        var width: CGFloat
        var size: DynamicTypeSize = .large
        var scrollToNowRequest = 0
        init(width: CGFloat) { self.width = width }
    }

    private struct Harness: View {
        let box: Box
        let rows: [EPGGridRow]
        let window: Range<Date>

        var body: some View {
            EPGGridView(
                rows: rows,
                window: window,
                scrollToNowRequest: box.scrollToNowRequest,
                onReachEnd: {},
                lane: { _, metrics, _ in
                    Color.clear
                        .frame(width: metrics.contentWidth(of: window), height: metrics.laneHeight)
                }
            )
            .environment(\.dynamicTypeSize, box.size)
            .frame(width: box.width, height: 600)
        }
    }

    @MainActor
    private struct Mounted {
        let box: Box
        let host: UIHostingController<Harness>
        let uiWindow: UIWindow
        let window: Range<Date>
        let now: Date

        func resize(to width: CGFloat) {
            uiWindow.frame = CGRect(x: 0, y: 0, width: width, height: 600)
            box.width = width
            host.view.layoutIfNeeded()
        }

        func tearDown() {
            uiWindow.isHidden = true
        }
    }

    private func mount(width: CGFloat = 402) throws -> Mounted {
        let now = Date.now
        let window = EPGGridLayout.window(anchor: EPGGridLayout.anchor(for: now))
        let box = Box(width: width)
        let rows = (0..<3).map { index in
            let channel = CachedChannelSnapshot(streamID: "pos-\(index)", name: "Sender \(index)", kind: .live, sourceID: nil)
            return EPGGridRow(id: "\(index)|\(channel.id)", channel: channel, windowIndex: index, lookup: nil)
        }
        let host = UIHostingController(rootView: Harness(box: box, rows: rows, window: window))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let uiWindow = UIWindow(windowScene: scene)
        uiWindow.frame = CGRect(x: 0, y: 0, width: width, height: 600)
        uiWindow.rootViewController = host
        uiWindow.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        return Mounted(box: box, host: host, uiWindow: uiWindow, window: window, now: now)
    }

    private func horizontalScrollView(in view: UIView) -> UIScrollView? {
        if let scrollView = view as? UIScrollView, scrollView.contentSize.width > scrollView.bounds.width + 500 {
            return scrollView
        }
        for child in view.subviews {
            if let found = horizontalScrollView(in: child) { return found }
        }
        return nil
    }

    private func waitForScrollView(
        in mounted: Mounted,
        expectedContentWidth: CGFloat,
        stableRounds: Int = 4
    ) async -> UIScrollView? {
        var stable = 0
        var previousOffset: CGFloat?
        for _ in 0..<125 {
            try? await Task.sleep(for: .milliseconds(40))
            mounted.host.view.layoutIfNeeded()
            guard let sv = horizontalScrollView(in: mounted.host.view),
                  abs(sv.contentSize.width - expectedContentWidth) <= 2 else {
                stable = 0
                previousOffset = nil
                continue
            }
            let current = sv.contentOffset.x
            stable = (previousOffset.map { abs($0 - current) <= 0.5 } ?? false) ? stable + 1 : 0
            previousOffset = current
            if stable >= stableRounds { return sv }
        }
        return horizontalScrollView(in: mounted.host.view)
    }

    private func leadingTime(of scrollView: UIScrollView, metrics: EPGGridMetrics, window: Range<Date>) -> Date {
        let visibleX = scrollView.contentOffset.x + scrollView.adjustedContentInset.left
        return window.lowerBound.addingTimeInterval(Double(max(0, visibleX)) / metrics.pointsPerMinute * 60)
    }

    @Test func unfoldingAndFoldingAcrossWideThresholdKeepsTheLeadingTime() async throws {
        let mounted = try mount(width: 402)
        defer { mounted.tearDown() }
        let narrow = EPGGridMetrics.make(availableWidth: 402, textScale: 1, isAccessibilitySize: false)
        let wide = EPGGridMetrics.make(availableWidth: 800, textScale: 1, isAccessibilitySize: false)

        let svBefore = try #require(
            await waitForScrollView(in: mounted, expectedContentWidth: narrow.contentWidth(of: mounted.window))
        )
        let expectedNow = EPGGridText.leadingTimeForNow(mounted.now)
        let beforeLeading = leadingTime(of: svBefore, metrics: narrow, window: mounted.window)
        #expect(abs(beforeLeading.timeIntervalSince(expectedNow)) <= 120)

        // Aufklappen: 402 -> 800 pt (ppm 2,6 -> 4,5).
        mounted.resize(to: 800)
        let svWide = try #require(
            await waitForScrollView(in: mounted, expectedContentWidth: wide.contentWidth(of: mounted.window))
        )
        let afterUnfold = leadingTime(of: svWide, metrics: wide, window: mounted.window)
        let unfoldDrift = afterUnfold.timeIntervalSince(beforeLeading) / 60
        #expect(abs(unfoldDrift) <= 1, "Aufklappen verschob die Zeit um \(String(format: "%.1f", unfoldDrift)) min")

        // Zuklappen: 800 -> 402 pt (ppm 4,5 -> 2,6).
        mounted.resize(to: 402)
        let svNarrow = try #require(
            await waitForScrollView(in: mounted, expectedContentWidth: narrow.contentWidth(of: mounted.window))
        )
        let afterFold = leadingTime(of: svNarrow, metrics: narrow, window: mounted.window)
        let foldDrift = afterFold.timeIntervalSince(afterUnfold) / 60
        #expect(abs(foldDrift) <= 1, "Zuklappen verschob die Zeit um \(String(format: "%.1f", foldDrift)) min")
    }

    @Test func scrolledNonQuarterPositionAndNearWindowEndSurviveUnfoldAndFold() async throws {
        let mounted = try mount(width: 402)
        defer { mounted.tearDown() }
        let narrow = EPGGridMetrics.make(availableWidth: 402, textScale: 1, isAccessibilitySize: false)
        let wide = EPGGridMetrics.make(availableWidth: 800, textScale: 1, isAccessibilitySize: false)

        let sv = try #require(
            await waitForScrollView(in: mounted, expectedContentWidth: narrow.contentWidth(of: mounted.window))
        )

        // Manuelles Scrollen auf eine krumme Minute (+3 h 7 min ab Jetzt-Rand).
        let scrolledTime = EPGGridText.leadingTimeForNow(mounted.now).addingTimeInterval((3 * 60 + 7) * 60)
        sv.setContentOffset(CGPoint(x: narrow.offset(showing: scrolledTime, in: mounted.window), y: 0), animated: false)
        _ = await waitForScrollView(in: mounted, expectedContentWidth: narrow.contentWidth(of: mounted.window), stableRounds: 3)

        mounted.resize(to: 800)
        let svWide = try #require(
            await waitForScrollView(in: mounted, expectedContentWidth: wide.contentWidth(of: mounted.window))
        )
        let driftMid = leadingTime(of: svWide, metrics: wide, window: mounted.window).timeIntervalSince(scrolledTime) / 60
        #expect(abs(driftMid) <= 1, "Gescrollte Position abseits der Viertelstunde verschob um \(String(format: "%.1f", driftMid)) min")

        // Zurück zu schmal und dann nahe dem rechten Fensterende (+31 h ab Fensterbeginn -> breit > schmale Gesamtbreite).
        mounted.resize(to: 402)
        let svBack = try #require(
            await waitForScrollView(in: mounted, expectedContentWidth: narrow.contentWidth(of: mounted.window))
        )
        let lateTime = mounted.window.lowerBound.addingTimeInterval(31 * 3600)
        svBack.setContentOffset(CGPoint(x: narrow.offset(showing: lateTime, in: mounted.window), y: 0), animated: false)
        _ = await waitForScrollView(in: mounted, expectedContentWidth: narrow.contentWidth(of: mounted.window), stableRounds: 3)

        mounted.resize(to: 800)
        let svLateWide = try #require(
            await waitForScrollView(in: mounted, expectedContentWidth: wide.contentWidth(of: mounted.window))
        )
        let driftLate = leadingTime(of: svLateWide, metrics: wide, window: mounted.window).timeIntervalSince(lateTime) / 60
        #expect(abs(driftLate) <= 1, "Position nahe Fensterende verschob um \(String(format: "%.1f", driftLate)) min")
    }

    @Test func accessibilityScaleToggleAndSteppedResizeKeepTheLeadingTime() async throws {
        let mounted = try mount(width: 402)
        defer { mounted.tearDown() }
        let standard = EPGGridMetrics.make(availableWidth: 402, textScale: 1, isAccessibilitySize: false)
        let accessible = EPGGridMetrics.make(availableWidth: 402, textScale: 3, isAccessibilitySize: true)
        let wide = EPGGridMetrics.make(availableWidth: 800, textScale: 1, isAccessibilitySize: false)

        let sv = try #require(
            await waitForScrollView(in: mounted, expectedContentWidth: standard.contentWidth(of: mounted.window))
        )
        let baseline = leadingTime(of: sv, metrics: standard, window: mounted.window)

        // Bedienungshilfe-Schrift: ppm wächst um Faktor 1,5.
        mounted.box.size = .accessibility3
        let svAX = try #require(
            await waitForScrollView(in: mounted, expectedContentWidth: accessible.contentWidth(of: mounted.window))
        )
        let driftAX = leadingTime(of: svAX, metrics: accessible, window: mounted.window).timeIntervalSince(baseline) / 60
        #expect(abs(driftAX) <= 1, "Schriftgröße AX3 verschob die Zeit um \(String(format: "%.1f", driftAX)) min")

        // Zurück auf Standardschrift und schrittweises Aufklappen über mehrere Zwischenbreiten.
        mounted.box.size = .large
        _ = await waitForScrollView(in: mounted, expectedContentWidth: standard.contentWidth(of: mounted.window))
        for width in [520, 680, 720, 800] as [CGFloat] {
            mounted.resize(to: width)
            try? await Task.sleep(for: .milliseconds(30))
        }
        let svStepped = try #require(
            await waitForScrollView(in: mounted, expectedContentWidth: wide.contentWidth(of: mounted.window))
        )
        let driftStepped = leadingTime(of: svStepped, metrics: wide, window: mounted.window).timeIntervalSince(baseline) / 60
        #expect(abs(driftStepped) <= 1, "Schrittweises Aufklappen verschob die Zeit um \(String(format: "%.1f", driftStepped)) min")

        // Expliziter Sprung auf „Jetzt“ über `scrollToNowRequest` wirkt weiter.
        let earlier = mounted.window.lowerBound.addingTimeInterval(2 * 3600)
        svStepped.setContentOffset(CGPoint(x: wide.offset(showing: earlier, in: mounted.window), y: 0), animated: false)
        _ = await waitForScrollView(in: mounted, expectedContentWidth: wide.contentWidth(of: mounted.window), stableRounds: 3)
        mounted.box.scrollToNowRequest += 1
        let svNow = try #require(
            await waitForScrollView(in: mounted, expectedContentWidth: wide.contentWidth(of: mounted.window))
        )
        let nowDrift = leadingTime(of: svNow, metrics: wide, window: mounted.window)
            .timeIntervalSince(EPGGridText.leadingTimeForNow(.now)) / 60
        #expect(abs(nowDrift) <= 2, "Sprung auf Jetzt wich um \(String(format: "%.1f", nowDrift)) min ab")
    }
}
#endif

import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-898 R10 E8a (Hosted): Die **Knopfbreite der Dialoge** (`DialogButtonLayout`, N7). Alle Knöpfe einer Seite
/// sind gleich breit — das Maximum der Idealbreiten, mindestens 340. Eine lange Beschriftung macht **alle**
/// Knöpfe breiter und schrumpft keinen; passen sie nicht nebeneinander, stehen sie untereinander mit
/// derselben Breite. Die Datei liegt in `Apple/Shared`, weil das Hostziel der Tests iOS ist; getestet wird die
/// Rechnung und das gerenderte Layout mit `.leinwandSecondary`.
@Suite @MainActor struct DialogButtonLayoutHostedTests {
    private final class Sink {
        var frames: [Int: CGRect] = [:]
    }

    private static let longTitle = "Eine sehr lange Beschriftung, die deutlich breiter als der Mindestwert der Knöpfe ist"

    // MARK: - Reine Rechnung

    @Test func shortLabelsGiveTheMinimumWidth() {
        #expect(DialogButtonLayout.width(idealWidths: [120, 200]) == 340)
        #expect(DialogButtonLayout.width(idealWidths: []) == 340)
    }

    @Test func aWideLabelWidensAllButtons() {
        #expect(DialogButtonLayout.width(idealWidths: [420, 300]) == 420)
    }

    @Test func theAxisFollowsTheAvailableWidth() {
        #expect(DialogButtonLayout.axis(totalWidth: 704, available: 704) == .horizontal)
        #expect(DialogButtonLayout.axis(totalWidth: 704, available: 703) == .vertical)
        #expect(DialogButtonLayout.axis(totalWidth: 704, available: .infinity) == .horizontal)
    }

    /// Passen die Knöpfe nebeneinander, bleiben sie es – außer `forcesVertical` (senkrechter Fokusweg, N10).
    @Test func forcesVerticalStacksButtonsThatWouldFitSideBySide() {
        #expect(DialogButtonLayout.axis(totalWidth: 704, available: 860, forcesVertical: false) == .horizontal)
        #expect(DialogButtonLayout.axis(totalWidth: 704, available: 860, forcesVertical: true) == .vertical)
        #expect(DialogButtonLayout.axis(totalWidth: 704, available: 500, forcesVertical: true) == .vertical)
        #expect(DialogButtonLayout.axis(totalWidth: 704, available: .infinity, forcesVertical: true) == .vertical)
    }

    @Test func theTotalWidthCountsTheGaps() {
        #expect(DialogButtonLayout.totalWidth(count: 2, width: 340, spacing: 24) == 704)
        #expect(DialogButtonLayout.totalWidth(count: 1, width: 340, spacing: 24) == 340)
        #expect(DialogButtonLayout.totalWidth(count: 0, width: 340, spacing: 24) == 0)
    }

    // MARK: - Rand der Dialogknöpfe (Plan 3.6)

    @Test func theOutlineShowsLightOnTheFloorWithoutFocus() {
        #expect(DialogButtonLayout.showsOutline(isLight: true, onCard: false, isFocused: false))
    }

    @Test func theOutlineIsOffDarkOnTheFloor() {
        #expect(!DialogButtonLayout.showsOutline(isLight: false, onCard: false, isFocused: false))
    }

    @Test func theOutlineShowsOnACardInBothModes() {
        #expect(DialogButtonLayout.showsOutline(isLight: true, onCard: true, isFocused: false))
        #expect(DialogButtonLayout.showsOutline(isLight: false, onCard: true, isFocused: false))
    }

    @Test func theOutlineNeverCoversTheFocusRing() {
        for isLight in [true, false] {
            for onCard in [true, false] {
                #expect(!DialogButtonLayout.showsOutline(isLight: isLight, onCard: onCard, isFocused: true))
            }
        }
    }

    // MARK: - Gerendertes Layout

    /// Rendert die Knöpfe in `width` und liefert ihre Rahmen (Index → Rahmen).
    private func render(titles: [String], width: CGFloat) async throws -> [Int: CGRect] {
        let sink = Sink()
        let root = DialogButtonLayout {
            ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
                Button {} label: {
                    Text(title).frame(maxWidth: .infinity)
                }
                .buttonStyle(.leinwandSecondary)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("dialog")) } action: {
                    sink.frames[index] = $0
                }
            }
        }
        .frame(width: width, alignment: .topLeading)
        .coordinateSpace(.named("dialog"))
        .environment(\.horizontalSizeClass, .compact)
        let host = UIHostingController(rootView: root)
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "keine Fenster-Szene im Test-Host"
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 800)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        var stable = 0
        var previous: [Int: CGRect]?
        for _ in 0..<75 {
            try? await Task.sleep(for: .milliseconds(40))
            host.view.layoutIfNeeded()
            let current = sink.frames
            stable = (current.count == titles.count && current == previous) ? stable + 1 : 0
            previous = current
            if stable >= 3 { break }
        }
        window.isHidden = true
        return sink.frames
    }

    @Test func twoShortButtonsAreBothTheMinimumWidth() async throws {
        let frames = try await render(titles: ["Code neu anzeigen", "Abbrechen"], width: 1_000)
        let widths = frames.values.map(\.width)
        #expect(widths.count == 2)
        for width in widths {
            #expect(abs(width - 340) <= 1, "Breite \(width), Soll 340")
        }
        // nebeneinander
        #expect(Set(frames.values.map { $0.minY.rounded() }).count == 1)
    }

    @Test func aLongLabelWidensBothAndShrinksNone() async throws {
        // Idealbreite des langen Knopfes allein (Einzelknopf, mindestens 340).
        let single = try await render(titles: [Self.longTitle], width: 2_000)
        let ideal = try #require(single[0]?.width)
        #expect(ideal > 340, "Die lange Beschriftung muss über 340 liegen, war \(ideal)")

        let frames = try await render(titles: [Self.longTitle, "Abbrechen"], width: 2_000)
        #expect(frames.count == 2)
        for frame in frames.values {
            #expect(abs(frame.width - ideal) <= 1, "Breite \(frame.width), Soll \(ideal): kein Knopf schrumpft")
        }
    }

    @Test func buttonsStackWithTheSameWidthWhenTheyDoNotFit() async throws {
        let frames = try await render(titles: ["Code neu anzeigen", "Abbrechen"], width: 500)
        #expect(frames.count == 2)
        for frame in frames.values {
            #expect(abs(frame.width - 340) <= 1)
        }
        let ys = frames.values.map(\.minY).sorted()
        #expect(ys[1] > ys[0], "Die Knöpfe müssen untereinander stehen")
    }

    @Test func aSingleButtonIsAtLeastTheMinimumWidth() async throws {
        let frames = try await render(titles: ["Fertig"], width: 1_000)
        let width = try #require(frames[0]?.width)
        #expect(width >= 339)
    }
}
#endif

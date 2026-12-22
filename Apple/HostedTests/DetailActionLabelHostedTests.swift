import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-898 R5c (Abnahmebilder AX3/AX5): Die Beschriftung des Abspielen-Knopfs wurde bei Bedienungshilfe-Schrift
/// abgeschnitten („Fortsetzen · noch 31…", „Fortsetzen · no…"), obwohl der Knopf die volle Breite hat. Jetzt darf
/// sie auf zwei Zeilen umbrechen, die Reihe ist zwei Zeilen hoch. Belegt wird am gerenderten Knopf: Jeder Text
/// ist so breit wie sein natürlicher (ungekürzter, ungeschrumpfter) Zwilling, und alles liegt im Knopf.
@Suite @MainActor struct DetailActionLabelHostedTests {
    private final class Sink { var frames: [String: CGRect] = [:] }

    private func render<Content: View>(
        width: CGFloat, height: CGFloat, typeSize: DynamicTypeSize, @ViewBuilder _ content: () -> Content
    ) async -> (frames: [String: CGRect], pixel: CGFloat) {
        let sink = Sink()
        let root = content()
            .environment(\.dynamicTypeSize, typeSize)
            .environment(\.colorScheme, .dark)
            .frame(width: width, height: height, alignment: .topLeading)
            .coordinateSpace(.named(DesignMeasure.space))
            .onPreferenceChange(DesignMeasureKey.self) { sink.frames = $0 }
            .ignoresSafeArea()
        let host = UIHostingController(rootView: root)
        host.overrideUserInterfaceStyle = .dark
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: height))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(40))
            host.view.layoutIfNeeded()
        }
        return (sink.frames, 1 / max(host.traitCollection.displayScale, 1))
    }

    private func approx(_ lhs: CGFloat, _ rhs: CGFloat, _ pixel: CGFloat) -> Bool { abs(lhs - rhs) <= pixel }

    /// PR #758: Eine Beschriftung ohne Trenner („Von vorn beginnen“, alle Folgen gesehen) bricht bei
    /// Bedienungshilfe-Schrift selbst auf zwei Zeilen um, statt in einer Zeile gekürzt zu werden.
    @Test(arguments: [DynamicTypeSize.accessibility5])
    func aLabelWithoutSeparatorWrapsInsteadOfBeingTruncated(typeSize: DynamicTypeSize) async {
        let title = "Von vorn beginnen"
        await expectWrappedAndComplete(title: title, typeSize: typeSize)
    }

    /// PR #758: Die englische Neustart-Beschriftung „Start over“ steht bei AX5 und 375 pt vollständig im
    /// Knopf (der frühere Text „Start from the beginning“ passte auch zweizeilig nicht).
    @Test func theEnglishRestartLabelFitsAtTheLargestAccessibilitySize() async {
        let typeSize = DynamicTypeSize.accessibility5
        let title = "Start over"
        let metrics = DetailStageMetrics(arrangement: .scene, windowWidth: 375, dynamicTypeSize: typeSize)
        let result = await render(width: 375, height: 600, typeSize: typeSize) {
            VStack(alignment: .leading, spacing: Spacing.s16) {
                Button {} label: { CTAButtonLabel(text: title).frame(maxWidth: .infinity) }
                    .buttonStyle(.leinwandPrimary(controls: metrics.controls))
                    .frame(width: metrics.actionRowWidth, height: metrics.actionRowHeight)
                    .designMeasured("cta.button")
                Text(verbatim: title).font(TextRole.lineTitle.font).fixedSize().designMeasured("twin.main")
            }
        }
        guard let button = result.frames["cta.button"], let label = result.frames["cta.main"],
              let twin = result.frames["twin.main"] else {
            Issue.record("Marken fehlen: \(result.frames.keys.sorted())")
            return
        }
        #expect(approx(label.width, twin.width, result.pixel), "gekürzt: \(label.width) gegen \(twin.width)")
        #expect(label.minX >= button.minX && label.maxX <= button.maxX, "ragt seitlich aus dem Knopf")
        #expect(label.minY >= button.minY - result.pixel && label.maxY <= button.maxY + result.pixel, "ragt aus dem Knopf")
    }

    private func expectWrappedAndComplete(title: String, typeSize: DynamicTypeSize) async {
        let metrics = DetailStageMetrics(arrangement: .scene, windowWidth: 375, dynamicTypeSize: typeSize)
        let result = await render(width: 375, height: 600, typeSize: typeSize) {
            VStack(alignment: .leading, spacing: Spacing.s16) {
                Button {} label: { CTAButtonLabel(text: title).frame(maxWidth: .infinity) }
                    .buttonStyle(.leinwandPrimary(controls: metrics.controls))
                    .frame(width: metrics.actionRowWidth, height: metrics.actionRowHeight)
                    .designMeasured("cta.button")
                Text(verbatim: title).font(TextRole.lineTitle.font).fixedSize().designMeasured("twin.main")
            }
        }
        guard let button = result.frames["cta.button"], let label = result.frames["cta.main"],
              let twin = result.frames["twin.main"] else {
            Issue.record("\(typeSize): Marken fehlen: \(result.frames.keys.sorted())")
            return
        }
        // Breiter als der Knopf in einer Zeile → muss umbrechen: zwei Zeilen hoch, ganz im Knopf.
        #expect(twin.width > button.width, "Vorbedingung: einzeilig passt der Text nicht")
        #expect(label.height > twin.height * 1.5, "\(typeSize): nicht umgebrochen (\(label.height) gegen \(twin.height))")
        #expect(label.minY >= button.minY - result.pixel && label.maxY <= button.maxY + result.pixel, "\(typeSize): ragt aus dem Knopf")
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility3, .accessibility5], ["Fortsetzen · noch 31 Min", "Abspielen"])
    func theButtonLabelIsNeverTruncated(typeSize: DynamicTypeSize, title: String) async {
        let metrics = DetailStageMetrics(arrangement: .scene, windowWidth: 393, dynamicTypeSize: typeSize)
        let parts = CTAButtonLabel.parts(of: title)
        let result = await render(width: 393, height: 600, typeSize: typeSize) {
            VStack(alignment: .leading, spacing: Spacing.s16) {
                Button {} label: { CTAButtonLabel(text: title).frame(maxWidth: .infinity) }
                    .buttonStyle(.leinwandPrimary(controls: metrics.controls))
                    .frame(width: metrics.actionRowWidth, height: metrics.actionRowHeight)
                    .designMeasured("cta.button")
                // Natürliche Zwillinge: dieselben Schriften ohne Breitengrenze und ohne Schrumpfen.
                Label(title, systemImage: "play.fill").font(TextRole.lineTitle.font).fixedSize().designMeasured("twin.full")
                Text(verbatim: parts.main).font(TextRole.lineTitle.font).fixedSize().designMeasured("twin.main")
                Text(verbatim: parts.detail ?? "")
                    .font(TextRole.meta.font.weight(.semibold)).fixedSize().designMeasured("twin.detail")
            }
        }
        let frames = result.frames
        guard let button = frames["cta.button"] else {
            Issue.record("\(typeSize): Knopf fehlt: \(frames.keys.sorted())")
            return
        }
        #expect(approx(button.height, metrics.actionRowHeight, result.pixel), "\(typeSize): Knopfhöhe \(button.height)")
        var checked = 0
        for (mark, twinMark) in [("cta.single", "twin.full"), ("cta.main", "twin.main"), ("cta.detail", "twin.detail")] {
            guard let label = frames[mark], let twin = frames[twinMark] else { continue }
            checked += 1
            #expect(approx(label.width, twin.width, result.pixel), "\(typeSize) \(title) \(mark): \(label.width) gekürzt gegen \(twin.width)")
            #expect(label.height <= twin.height + result.pixel, "\(typeSize) \(title) \(mark): umgebrochen \(label.height) gegen \(twin.height)")
            #expect(label.minX >= button.minX && label.maxX <= button.maxX, "\(typeSize) \(mark): ragt seitlich aus dem Knopf")
            #expect(label.minY >= button.minY - result.pixel && label.maxY <= button.maxY + result.pixel, "\(typeSize) \(mark): ragt aus dem Knopf")
        }
        #expect(checked > 0, "\(typeSize): keine Beschriftung gemessen: \(frames.keys.sorted())")
    }
}
#endif

import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-898 R10 E8b (V4, Hosted): Der **Seitenrahmen der Sendeseiten** der Kopplung am gerenderten Bild. Bei 820 und
/// 1366 pt Fensterbreite ist der Inhalt höchstens 640 pt (Lesemaß) breit und beginnt links auf der Randlinie, auf der
/// auch der Titel beginnt; bei 375 und 393 pt füllt er die Breite zwischen den Rändern. Gemessen wird die Fensterbreite
/// (`app-resizability`), die Size Class ist ausdrücklich kompakt.
@Suite @MainActor struct CredentialPairingSendPageHostedTests {
    private final class Sink {
        var frames: [String: CGRect] = [:]
    }

    /// Rendert den Rahmen mit einem breit dehnbaren Probeinhalt in `width` und liefert die gemeldeten Rahmen. Wartet,
    /// bis sie sich drei Läufe lang nicht mehr ändern (die Breite wird erst nach dem ersten Bild gemessen).
    private func renderFrames(width: CGFloat) async throws -> (frames: [String: CGRect], pixel: CGFloat) {
        let sink = Sink()
        let height: CGFloat = 900
        let root = NavigationStack {
            CredentialPairingSendPage {
                Color.clear.frame(maxWidth: .infinity).frame(height: 40)
            }
        }
        .environment(\.horizontalSizeClass, .compact)
        .frame(width: width, height: height, alignment: .topLeading)
        .coordinateSpace(.named(DesignMeasure.space))
        .onPreferenceChange(DesignMeasureKey.self) { sink.frames = $0 }
        .ignoresSafeArea()
        let host = UIHostingController(rootView: root)
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "keine Fenster-Szene im Test-Host"
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        var stable = 0
        var previous: [String: CGRect]?
        for _ in 0..<125 {
            try? await Task.sleep(for: .milliseconds(40))
            host.view.layoutIfNeeded()
            let current = sink.frames
            let ready = current["sendPage.content"].map { $0.width > 0 } ?? false
                && current["sendPage.title"] != nil
            stable = (ready && current == previous) ? stable + 1 : 0
            previous = current
            if stable >= 3 { break }
        }
        window.isHidden = true
        return (sink.frames, 1 / max(host.traitCollection.displayScale, 1))
    }

    @Test(arguments: [820, 1366] as [CGFloat])
    func contentStaysWithinTheReadingWidthAndAlignsLeftWithTheTitle(width: CGFloat) async throws {
        let margin = GridMetrics(windowWidth: width).margin
        let result = try await renderFrames(width: width)
        let content = try #require(result.frames["sendPage.content"])
        let title = try #require(result.frames["sendPage.title"])
        #expect(content.width <= 640 + result.pixel, "Breite \(width): Inhalt \(content.width) pt, Soll höchstens 640")
        #expect(abs(content.width - 640) <= result.pixel, "Breite \(width): Inhalt füllt das Lesemaß")
        #expect(abs(content.minX - margin) <= result.pixel, "Breite \(width): Inhalt bei \(content.minX), Soll \(margin)")
        #expect(abs(title.minX - content.minX) <= result.pixel, "Breite \(width): Titel und Inhalt fluchten links")
    }

    @Test(arguments: [375, 393] as [CGFloat])
    func contentFillsTheSpaceBetweenTheMarginsOnPhones(width: CGFloat) async throws {
        let margin = GridMetrics(windowWidth: width).margin
        let result = try await renderFrames(width: width)
        let content = try #require(result.frames["sendPage.content"])
        #expect(abs(content.minX - margin) <= result.pixel, "Breite \(width): Inhalt bei \(content.minX), Soll \(margin)")
        #expect(
            abs(content.width - (width - 2 * margin)) <= result.pixel,
            "Breite \(width): Inhalt \(content.width) pt, Soll \(width - 2 * margin)"
        )
    }

    @Test func contentMaxWidthIsTheReadableTextWidth() {
        #expect(CredentialPairingSendPage<EmptyView>.contentMaxWidth == GridMetrics(windowWidth: 820).readableTextWidth)
        #expect(CredentialPairingSendPage<EmptyView>.contentMaxWidth == 640)
    }
}
#endif

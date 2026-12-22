import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-1004 (Hosted): Misst `PhoneImportProgressScreen` in realen Fenstergrößen (aufgeklapptes
/// Querformat `951×669`, kompaktes Hochformat `375×667`, reguläres iPhone `393×852` sowie
/// Bedienungshilfen-Schrift). Belegt geometrisch, dass Hinweistext, Ring und Stufenraster im
/// aufgeklappten Querformat weder abgeschnitten noch an den oberen Rand gedrückt werden.
@Suite(.serialized) @MainActor struct PhoneImportProgressLayoutHostedTests {
    private final class Sink {
        var frames: [String: CGRect] = [:]
    }

    private struct Rendered {
        let frames: [String: CGRect]
        let pixel: CGFloat
    }

    private static let requiredKeys = [
        "import.viewport", "import.stage", "import.ring", "import.grid", "import.hint", "import.actions"
    ]

    private func makeXtreamSnapshot() -> SourceSnapshot {
        SourceSnapshot(
            id: UUID(),
            kind: .xtream,
            displayName: "Testanbieter A",
            credentialRef: nil,
            createdAt: .now
        )
    }

    private func makeRunningStages() -> [ImportStageRowState] {
        [
            ImportStageRowState(stage: .channels, status: .done(count: 53_880), progressCount: nil),
            ImportStageRowState(stage: .vod, status: .done(count: 56_771), progressCount: nil),
            ImportStageRowState(stage: .series, status: .done(count: 12_593), progressCount: nil),
            ImportStageRowState(stage: .epg, status: .running, progressCount: 58_000)
        ]
    }

    private func render(
        width: CGFloat,
        height: CGFloat,
        phase: ImportFlowController.Phase = .running,
        queueTotal: Int = 0,
        typeSize: DynamicTypeSize = .large,
        scheme: ColorScheme = .dark
    ) async throws -> Rendered {
        let controller = ImportFlowController.makeLayoutPreview(
            source: makeXtreamSnapshot(),
            phase: phase,
            stageStates: makeRunningStages(),
            queueTotal: queueTotal
        )
        let router = AppRouter()
        let sink = Sink()
        let root = PhoneImportProgressScreen(controller: controller)
            .environment(router)
            .environment(\.dynamicTypeSize, typeSize)
            .environment(\.colorScheme, scheme)
            .frame(width: width, height: height, alignment: .topLeading)
            .coordinateSpace(.named(DesignMeasure.space))
            .onPreferenceChange(DesignMeasureKey.self) { sink.frames = $0 }
            .ignoresSafeArea()

        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "keine Fenster-Szene im Test-Host"
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        defer { HostedWindowTeardown.abandonIfOpen(window, retaining: [controller, router]) }

        let pixel: CGFloat
        do {
            let host = UIHostingController(rootView: root)
            host.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.layoutIfNeeded()

            var stable = 0
            var previous: [String: CGRect]?
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(30))
                host.view.layoutIfNeeded()
                let current = sink.frames
                let complete = Self.requiredKeys.allSatisfy { key in
                    guard let rect = current[key] else { return false }
                    return rect.width > 0 && rect.height > 0
                }
                stable = (complete && current == previous) ? stable + 1 : 0
                previous = current
                if stable >= 2 { break }
            }
            pixel = 1 / max(host.traitCollection.displayScale, 1)
        }
        let captured = sink.frames
        await HostedWindowTeardown.close(window, retaining: [controller, router])
        return Rendered(frames: captured, pixel: pixel)
    }

    @Test("Aufgeklapptes Querformat (951×635 nutzbar aus 951×669) zeigt Hinweistext unbeschnitten, Ring luftig und 2×2-Raster")
    func unfoldedLandscapeRunningFitsWithoutClipping() async throws {
        let rendered = try await render(width: 951, height: 635)
        let viewport = try #require(rendered.frames["import.viewport"])
        let stage = try #require(rendered.frames["import.stage"])
        let ring = try #require(rendered.frames["import.ring"])
        let grid = try #require(rendered.frames["import.grid"])
        let hint = try #require(rendered.frames["import.hint"])
        let actions = try #require(rendered.frames["import.actions"])

        #expect(abs(ring.width - ImportProgressStageMetrics.compactRingSize) <= rendered.pixel)
        #expect(stage.height <= viewport.height + rendered.pixel, "Bühne läuft über den Viewport hinaus")
        #expect(hint.maxY <= viewport.maxY + rendered.pixel, "Hinweistext wird am ScrollView-Rand abgeschnitten")
        #expect(hint.maxY <= actions.minY + rendered.pixel, "Hinweistext kollidiert mit der Aktionsleiste")
        #expect(ring.minY >= 40, "Ring sitzt zu knapp am oberen Rand: \(ring.minY)")
        // 2×2-Raster statt 1×4 (~150 pt Höhe) und ohne Aufblasen auf die ganze Fensterbreite (903 pt).
        #expect(grid.height < 95, "Stufenraster fiel unerwartet auf eine Spalte zurück: \(grid.height)")
        #expect(stage.width < 500, "Lese-Schleier darf die Bühne nicht auf die volle Fensterbreite dehnen: \(stage.width)")

        // Gegenprobe im Hellmodus
        let lightRendered = try await render(width: 951, height: 635, scheme: .light)
        let lightHint = try #require(lightRendered.frames["import.hint"])
        let lightViewport = try #require(lightRendered.frames["import.viewport"])
        #expect(lightHint.maxY <= lightViewport.maxY + lightRendered.pixel)
    }

    @Test("Aufgeklapptes Querformat (951×635) passt auch im Fehlerzustand mit zwei Knöpfen ohne Beschnitt")
    func unfoldedLandscapeFailedWithTwoButtonsFits() async throws {
        let rendered = try await render(
            width: 951,
            height: 635,
            phase: .failed(message: "Die Quelle konnte nicht geladen werden. Bitte Verbindung prüfen.")
        )
        let viewport = try #require(rendered.frames["import.viewport"])
        let stage = try #require(rendered.frames["import.stage"])
        let hint = try #require(rendered.frames["import.hint"])
        let actions = try #require(rendered.frames["import.actions"])

        #expect(stage.height <= viewport.height + rendered.pixel)
        #expect(hint.maxY <= viewport.maxY + rendered.pixel)
        #expect(hint.maxY <= actions.minY + rendered.pixel)
    }

    @Test("Aufgeklapptes Querformat (951×635) passt auch mit Warteschlangen-Zeile ohne Beschnitt")
    func unfoldedLandscapeWithQueuePositionFits() async throws {
        let rendered = try await render(width: 951, height: 635, queueTotal: 3)
        let viewport = try #require(rendered.frames["import.viewport"])
        let stage = try #require(rendered.frames["import.stage"])
        let hint = try #require(rendered.frames["import.hint"])

        #expect(stage.height <= viewport.height + rendered.pixel)
        #expect(hint.maxY <= viewport.maxY + rendered.pixel)
    }

    @Test("Kompaktes Hochformat (375×647) bleibt trotz 1×4-Raster unbeschnitten")
    func compactPortraitFitsWithoutClipping() async throws {
        let rendered = try await render(width: 375, height: 647)
        let viewport = try #require(rendered.frames["import.viewport"])
        let stage = try #require(rendered.frames["import.stage"])
        let ring = try #require(rendered.frames["import.ring"])
        let grid = try #require(rendered.frames["import.grid"])
        let hint = try #require(rendered.frames["import.hint"])

        #expect(abs(ring.width - ImportProgressStageMetrics.compactRingSize) <= rendered.pixel)
        #expect(grid.height > 120, "Schmales Fenster muss einspaltig (1×4) bleiben: \(grid.height)")
        #expect(stage.height <= viewport.height + rendered.pixel)
        #expect(hint.maxY <= viewport.maxY + rendered.pixel)
    }

    @Test("Reguläres iPhone-Hochformat (393×759 nutzbar aus 393×852) behält den 150-pt-Ring und das 1×4-Raster")
    func tallPortraitKeepsRegularRingAndSingleColumnGrid() async throws {
        let rendered = try await render(width: 393, height: 759)
        let viewport = try #require(rendered.frames["import.viewport"])
        let stage = try #require(rendered.frames["import.stage"])
        let ring = try #require(rendered.frames["import.ring"])
        let grid = try #require(rendered.frames["import.grid"])

        #expect(abs(ring.width - ImportProgressStageMetrics.regularRingSize) <= rendered.pixel)
        #expect(grid.height > 120)
        #expect(stage.height <= viewport.height + rendered.pixel)
    }

    @Test("Bedienungshilfen-Schrift bleibt einspaltig und auf die Lesebreite begrenzt")
    func accessibilitySizeStaysSingleColumnAndWithinReadingWidth() async throws {
        let rendered = try await render(width: 951, height: 635, typeSize: .accessibility3)
        let grid = try #require(rendered.frames["import.grid"])

        #expect(grid.width <= StatePanelMetrics.readingWidth + rendered.pixel)
        #expect(grid.height > 120)
    }
}
#endif

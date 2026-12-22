import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-898 R10a-1 (Hosted): Die **Zeilensprache der Einstellungen** am gerenderten Screen. „Mehr“ und die
/// Einstellungs-Übersicht bauen ihre Zeilen aus derselben `SettingsNavigationRow`; hier steht, dass das auch sichtbar
/// stimmt: Die linke Kante der Zeile liegt auf der Randlinie des Rasters (`GridMetrics.margin`, nach der gemessenen
/// **Fensterbreite**, nie nach der Size Class — die Klasse ist ausdrücklich kompakt, auch bei 820 pt), das Symbolfeld
/// ist in beiden Listen gleich groß und gleich weit eingerückt, und die Textspalten fluchten.
///
/// **Deterministisch:** eigene `UserDefaults`, Speicher im Arbeitsspeicher, `ModelSaveTickSource.quiet` — dieselbe
/// Bauart wie `PageTitleMeasureHostedTests`.
@Suite @MainActor struct SettingsRowMeasureHostedTests {
    private final class Sink {
        var frames: [String: CGRect] = [:]
    }

    private enum Page: String, CaseIterable {
        case more, settingsOverview
    }

    private func pageView(_ page: Page) -> some View {
        Group {
            switch page {
            case .more:
                MoreHubView()
            case .settingsOverview:
                SettingsOverviewList(
                    selection: .constant(nil),
                    values: SettingsOverviewValues(
                        sourceCount: 2, appearance: .dark, posterCacheBytes: 2_048, version: "2.0 (37)"
                    )
                )
            }
        }
    }

    /// Rendert `page` in `width` und liefert alle gemeldeten Rahmen. Wartet, bis sie sich drei Läufe lang nicht mehr
    /// ändern (die Breite wird erst nach dem ersten Bild gemessen).
    /// `trailingSafeInset` legt rechts einen Sicherheitsrand an, wie ihn die senkrechte Tab-Leiste des iPhone Duo
    /// meldet (B-960).
    private func renderFrames(
        _ page: Page, width: CGFloat, trailingSafeInset: CGFloat = 0
    ) async throws -> (frames: [String: CGRect], pixel: CGFloat) {
        let name = "SettingsRowMeasureHostedTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let parental = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: NoPasscodeSettingsRowAuthenticator(), isOffered: false
        )
        await parental.load()
        let sink = Sink()
        let height: CGFloat = 1200
        let root = NavigationStack { pageView(page).safeAreaPadding(.trailing, trailingSafeInset) }
            .environment(parental)
            .environment(ImportFlowController())
            .environment(AppRouter())
            .environment(SourceSwitchCoordinator.shared)
            .environment(ArtworkLoaderProvider(container: container))
            .environment(\.modelSaveTicks, .quiet)
            .environment(\.horizontalSizeClass, .compact)
            .environment(\.appDefaults, defaults)
            .defaultAppStorage(defaults)
            .modelContainer(container)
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
            let ready = current.keys.contains { $0.hasPrefix("settingsRow.cell.") }
            stable = (ready && current == previous) ? stable + 1 : 0
            previous = current
            if stable >= 3 { break }
        }
        window.isHidden = true
        return (sink.frames, 1 / max(host.traitCollection.displayScale, 1))
    }

    /// Alle Rahmen einer Art („cell“, „symbol“, „title“) einer Seite, nach Zeilenkennung.
    private func rows(_ kind: String, in frames: [String: CGRect]) -> [String: CGRect] {
        let prefix = "settingsRow.\(kind)."
        return Dictionary(uniqueKeysWithValues: frames.compactMap { key, frame in
            key.hasPrefix(prefix) ? (String(key.dropFirst(prefix.count)), frame) : nil
        })
    }

    /// Die linke Kante jeder Zeile liegt auf der Randlinie des Rasters.
    @Test(arguments: [375, 393, 820] as [CGFloat])
    func theRowsStartOnTheMarginOfTheWindowWidth(width: CGFloat) async throws {
        let margin = GridMetrics(windowWidth: width).margin
        for page in Page.allCases {
            let result = try await renderFrames(page, width: width)
            let cells = rows("cell", in: result.frames)
            #expect(!cells.isEmpty, "\(page.rawValue): keine Zeile gemessen")
            for (id, frame) in cells {
                #expect(
                    abs(frame.minX - margin) <= result.pixel,
                    "Breite \(width), \(page.rawValue)/\(id): Zeile bei \(frame.minX), Soll \(margin)"
                )
            }
        }
    }

    /// B-960: Meldet das Fenster rechts einen Sicherheitsrand (iPhone Duo, senkrechte Tab-Leiste), endet jede Zeile
    /// den Rasterrand davor; links bleibt sie auf der Randlinie. Vorher lief die Zeile unter die Leiste.
    @Test(arguments: [466, 669] as [CGFloat])
    func theRowsEndBeforeATrailingSafeArea(width: CGFloat) async throws {
        let inset: CGFloat = 84
        for page in Page.allCases {
            let result = try await renderFrames(page, width: width, trailingSafeInset: inset)
            let cells = rows("cell", in: result.frames)
            #expect(!cells.isEmpty, "\(page.rawValue): keine Zeile gemessen")
            // Das Raster rechnet nach der sicheren Breite, die die Seite selbst misst.
            let margin = GridMetrics(windowWidth: width - inset).margin
            for (id, frame) in cells {
                #expect(
                    frame.maxX <= width - inset - margin + result.pixel,
                    "Breite \(width), \(page.rawValue)/\(id): Zeile endet bei \(frame.maxX), Grenze \(width - inset - margin)"
                )
                #expect(
                    abs(frame.minX - margin) <= result.pixel,
                    "Breite \(width), \(page.rawValue)/\(id): Zeile bei \(frame.minX), Soll \(margin)"
                )
            }
        }
    }

    /// Das Symbolfeld ist in „Mehr“ und in der Übersicht gleich groß, quadratisch und gleich weit von der Kante
    /// eingerückt.
    @Test(arguments: [375, 393, 820] as [CGFloat])
    func theSymbolFieldIsTheSameInBothLists(width: CGFloat) async throws {
        var sizes: [CGSize] = []
        var insets: [CGFloat] = []
        var tolerance: CGFloat = 0
        for page in Page.allCases {
            let result = try await renderFrames(page, width: width)
            // Toleranz: ein echtes Gerätepixel des gröbsten beteiligten Laufs (auf 2x-Geräten 0,5 pt).
            tolerance = max(tolerance, result.pixel)
            let symbols = rows("symbol", in: result.frames)
            let cells = rows("cell", in: result.frames)
            #expect(!symbols.isEmpty, "\(page.rawValue): kein Symbolfeld gemessen")
            for (id, frame) in symbols {
                sizes.append(frame.size)
                let cell = try #require(cells[id], "\(page.rawValue)/\(id): Zeile fehlt")
                insets.append(frame.minX - cell.minX)
                #expect(abs(frame.width - frame.height) <= result.pixel, "\(page.rawValue)/\(id): Feld nicht quadratisch")
            }
        }
        let first = try #require(sizes.first)
        for size in sizes {
            #expect(abs(size.width - first.width) <= tolerance && abs(size.height - first.height) <= tolerance, "Feldgrößen: \(sizes)")
        }
        let firstInset = try #require(insets.first)
        for inset in insets {
            #expect(abs(inset - firstInset) <= tolerance, "Einrückung des Felds: \(insets)")
        }
        // Standardschrift: das Feld misst genau die Nennseite der Maßquelle.
        #expect(abs(first.width - SettingsRowMetrics.symbolFieldSide) <= tolerance, "Feldseite \(first.width)")
    }

    /// Die Titelspalte beginnt in jeder Zeile beider Listen an derselben Stelle (Symbolfeld plus Abstand).
    @Test(arguments: [375, 393, 820] as [CGFloat])
    func theTextColumnsAlign(width: CGFloat) async throws {
        var columns: [CGFloat] = []
        var tolerance: CGFloat = 0
        for page in Page.allCases {
            let result = try await renderFrames(page, width: width)
            tolerance = max(tolerance, result.pixel)
            let titles = rows("title", in: result.frames)
            let cells = rows("cell", in: result.frames)
            #expect(!titles.isEmpty, "\(page.rawValue): kein Titel gemessen")
            for (id, frame) in titles {
                let cell = try #require(cells[id], "\(page.rawValue)/\(id): Zeile fehlt")
                columns.append(frame.minX - cell.minX)
            }
        }
        let first = try #require(columns.first)
        for column in columns {
            #expect(abs(column - first) <= tolerance, "Titelspalten: \(columns)")
        }
    }
}

/// Ein Gerät ohne Code: Der Jugendschutz ist in diesen Messungen nicht angeboten, der Wert wird nie gelesen.
private struct NoPasscodeSettingsRowAuthenticator: DeviceOwnerAuthenticating {
    func isDevicePasscodeSet() async -> Bool { false }
    func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
}
#endif

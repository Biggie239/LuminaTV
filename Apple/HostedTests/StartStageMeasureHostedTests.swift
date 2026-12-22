import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-898 R3, Plan 4.9 Netz 3 und 11.1 Zeile R3: Messtest der Start-Bühne am gerenderten Baustein.
/// Die Bühne wird in festen Fenstergrößen gerendert; die markierten Elemente (`designMeasured`)
/// melden ihre Rahmen. Geprüft wird mit einer Toleranz von einem Pixel (1 ÷ Bildschirmskala):
/// - linke Kanten (Infoblock, Plakat) liegen auf der Randlinie, der Knopf füllt genau seine reservierte Fläche
///   (B-974),
/// - Bühnenhöhe und Abstand zur ersten Reihe **springen nicht**, wenn die Folie wechselt
///   (Szenenbild → nur Plakat → kein Bild),
/// - die Bühne neben dem Knopf ist das eine Tipp-Ziel mit dem Hinweis „Details anzeigen“.
///
/// Die Demo-Bilder entstehen lokal als Dateien (`EnrichedDemoData`): kein Netz, keine Produktionsdaten.
@Suite @MainActor struct StartStageMeasureHostedTests {
    private final class Sink { var frames: [String: CGRect] = [:] }

    private struct Rendered {
        let frames: [String: CGRect]
        let pixel: CGFloat
        let host: UIViewController
    }

    private func render<Content: View>(
        width: CGFloat, height: CGFloat, typeSize: DynamicTypeSize = .large, @ViewBuilder _ content: () -> Content
    ) async -> Rendered {
        let sink = Sink()
        let root = content()
            .environment(\.dynamicTypeSize, typeSize)
            .frame(width: width, height: height, alignment: .topLeading)
            .coordinateSpace(.named(DesignMeasure.space))
            .onPreferenceChange(DesignMeasureKey.self) { sink.frames = $0 }
            .ignoresSafeArea()
        let host = UIHostingController(rootView: root)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: height))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(40))
            host.view.layoutIfNeeded()
        }
        return Rendered(frames: sink.frames, pixel: 1 / max(host.traitCollection.displayScale, 1), host: host)
    }

    private func render(
        metrics: HomeStageMetrics, item: CatalogItem, typeSize: DynamicTypeSize = .large
    ) async -> (frames: [String: CGRect], pixel: CGFloat) {
        let result = await render(width: metrics.drawnWidth, height: metrics.stageHeight, typeSize: typeSize) {
            stage(item: item, metrics: metrics)
        }
        return (result.frames, result.pixel)
    }

    /// Die Bühne mit allen Angaben, vier Wertungen und dem Knopf der Detailseite.
    private func stage(item: CatalogItem, metrics: HomeStageMetrics) -> some View {
        HeroBannerView(
            item: item, metrics: metrics,
            meta: DetailMetaRow.Content(year: 2026, runtimeMinutes: 132, ageRating: "FSK 12", genre: "Drama"),
            ratings: Self.ratings, onTap: {},
            actions: {
                DetailPlayButton(
                    title: "Abspielen", hint: "Startet die Wiedergabe", isEnabled: true, requiresStartChoice: false,
                    controls: metrics.controls, onPlay: { _ in }
                )
                .designMeasured("stage.button")
            }
        )
    }

    private static let ratings = ["7,1", "77 %", "71", "4,0"].enumerated().map { DetailRating(id: "\($0)", value: $1) }

    /// Der Infoblock sitzt unten bündig über dem Punkteband, der Knopf füllt die Knopfreihe.
    private func expectInfoBlock(
        _ frames: [String: CGRect], _ metrics: HomeStageMetrics, _ pixel: CGFloat, _ label: String
    ) {
        guard let info = frames["stage.info"], let text = frames["stage.text"], let ratings = frames["stage.ratings"],
              let actions = frames["stage.actions"], let button = frames["stage.button"] else {
            Issue.record("\(label): Messmarken fehlen: \(frames.keys.sorted())")
            return
        }
        #expect(approx(info.minX, metrics.contentLeading, pixel), "\(label): links \(info.minX)")
        #expect(approx(info.maxY, metrics.stageHeight - metrics.footInset, pixel), "\(label): unten \(info.maxY)")
        #expect(approx(info.height, metrics.infoBlockHeight, pixel), "\(label): Höhe \(info.height)")
        #expect(approx(ratings.minY - text.maxY, metrics.headerBlocks, pixel), "\(label): Abstand Wertungen")
        #expect(approx(actions.minY - ratings.maxY, metrics.headerBlocks, pixel), "\(label): Abstand Knopf")
        #expect(approx(actions.maxY, info.maxY, pixel), "\(label): Knopf unten bündig")
        #expect(approx(button.height, metrics.actionRowHeight, pixel), "\(label): Knopfhöhe \(button.height)")
        #expect(approx(button.width, metrics.actionRowWidth, pixel), "\(label): Knopfbreite \(button.width)")
    }

    private var states: [CatalogItem] { EnrichedDemoData.landscapes.map(\.item) }

    private func approx(_ lhs: CGFloat, _ rhs: CGFloat, _ pixel: CGFloat) -> Bool { abs(lhs - rhs) <= pixel }

    // MARK: - Szenenbild und Plakat

    @Test(arguments: [375, 393, 440] as [CGFloat])
    func sceneStageCarriesTheInfoBlockInsideTheImage(width: CGFloat) async {
        let metrics = HomeStageMetrics(arrangement: .scene, windowWidth: width, visibleHeight: width * 1.95)
        let (frames, pixel) = await render(metrics: metrics, item: states[0])
        expectInfoBlock(frames, metrics, pixel, "Szenenbild \(width)")
        #expect(approx(frames["stage.image"]?.height ?? -1, metrics.stageHeight, pixel))
    }

    /// Kinobühne (2026-12-21): Plakat und Szenenbild stellen Infoblock und Knopf an dieselbe Stelle; das Plakat steht
    /// randlos oben, der Infoblock liegt auf seinem Fuß.
    @Test(arguments: [(375, 618), (393, 769), (430, 849)] as [(CGFloat, CGFloat)])
    func posterStageCarriesTheInfoBlockLikeTheScene(width: CGFloat, visible: CGFloat) async {
        let metrics = HomeStageMetrics(arrangement: .poster, windowWidth: width, visibleHeight: visible)
        let sceneMetrics = HomeStageMetrics(arrangement: .scene, windowWidth: width, visibleHeight: visible)
        let (frames, pixel) = await render(metrics: metrics, item: states[1])
        let (sceneFrames, _) = await render(metrics: sceneMetrics, item: states[1])
        expectInfoBlock(frames, metrics, pixel, "Plakat \(width)")
        guard let image = frames["stage.image"], let info = frames["stage.info"], let actions = frames["stage.actions"],
              let sceneInfo = sceneFrames["stage.info"], let sceneActions = sceneFrames["stage.actions"] else {
            Issue.record("Messmarken fehlen: \(frames.keys.sorted())")
            return
        }
        #expect(approx(image.minX, 0, pixel) && approx(image.width, width, pixel), "Bildfläche randlos")
        #expect(approx(image.minY, 0, pixel) && approx(image.height, metrics.imageHeight, pixel), "Plakat oben")
        #expect(info.minY < image.maxY, "Infoblock auf dem Plakatfuß")
        #expect(approx(info.minY, sceneInfo.minY, pixel) && approx(actions.minY, sceneActions.minY, pixel), "wie im Szenenbild")
    }

    /// Ohne Angaben und Wertungen entfällt deren Platz: Der Titel rückt an den Knopf, der Knopf bleibt stehen.
    @Test func aSlideWithoutDetailsHasNoGapBetweenTitleAndButton() async {
        let metrics = HomeStageMetrics(arrangement: .poster, windowWidth: 393, visibleHeight: 769)
        let full = await render(width: metrics.drawnWidth, height: metrics.stageHeight) { stage(item: states[1], metrics: metrics) }
        let bare = await render(width: metrics.drawnWidth, height: metrics.stageHeight) {
            HeroBannerView(item: states[1], metrics: metrics, onTap: {}, actions: {
                Color.clear.designMeasured("stage.button")
            })
        }
        guard let text = bare.frames["stage.text"], let actions = bare.frames["stage.actions"],
              let fullActions = full.frames["stage.actions"] else {
            Issue.record("Messmarken fehlen: \(bare.frames.keys.sorted())")
            return
        }
        #expect(approx(actions.minY - text.maxY, metrics.headerBlocks, bare.pixel), "Lücke \(actions.minY - text.maxY)")
        #expect(actions == fullActions, "Knopf springt")
        #expect(bare.frames["stage.ratings"] == nil)
    }

    /// Wertungen, die nicht in die Breite passen, entfallen ganz — keine Kapsel ragt über den Infoblock.
    @Test func onlyWholeRatingCapsulesAreShown() async {
        let metrics = HomeStageMetrics(
            arrangement: .scene, windowWidth: 320, visibleHeight: 900, dynamicTypeSize: .accessibility3
        )
        let (frames, pixel) = await render(metrics: metrics, item: states[0], typeSize: .accessibility3)
        let shown = frames.filter { $0.key.hasPrefix("stage.rating.") }
        #expect(!shown.isEmpty && shown.count < Self.ratings.count, "\(shown.count) Kapseln")
        for (key, frame) in shown {
            #expect(frame.maxX <= metrics.contentLeading + metrics.textBlockWidth + pixel, "\(key) \(frame)")
        }
    }

    /// Die Folge Szenenbild → nur Plakat → 2,4:1-Szenenbild → kein Bild: Bildfläche und Abstand zur
    /// ersten Reihe bleiben gleich. Unter der Bühne steht eine Reihe (n + ½) im Rasterabstand.
    @Test(arguments: [HomeStageMetrics.Arrangement.scene, .poster])
    func stageHeightAndTheDistanceToTheFirstRowStayConstant(arrangement: HomeStageMetrics.Arrangement) async {
        let metrics = HomeStageMetrics(arrangement: arrangement, windowWidth: 393, visibleHeight: 700)
        var distances: [CGFloat] = []
        var heights: [CGFloat] = []
        var pixel: CGFloat = 1
        for item in states {
            let result = await render(width: metrics.drawnWidth, height: metrics.stageHeight + 400) {
                VStack(alignment: .leading, spacing: 0) {
                    HeroBannerView(item: item, metrics: metrics, onTap: {})
                    ContentRailStrip(
                        label: "Reihe", entries: [item], grid: metrics.grid, item: { $0 }, measureID: "rail"
                    )
                }
            }
            pixel = result.pixel
            if let image = result.frames["stage.image"], let scroll = result.frames["rail.scroll"] {
                heights.append(image.height)
                distances.append(scroll.minY - metrics.stageHeight)
            }
        }
        #expect(distances.count == states.count, "nicht in jeder Folie gemessen")
        guard let firstDistance = distances.first, let firstHeight = heights.first else { return }
        for (distance, height) in zip(distances, heights) {
            #expect(approx(distance, firstDistance, pixel), "Abstand springt: \(distance) statt \(firstDistance)")
            #expect(approx(height, firstHeight, pixel), "Bühne springt: \(height) statt \(firstHeight)")
        }
        // Reihentitel (Abstand) + Titelzeile + Abstand zu den Karten: fest, aus dem Raster.
        #expect(firstDistance >= metrics.grid.stageToFirstSection)
    }

    /// Der VoiceOver-Hinweis der Bühne „Details anzeigen“ steht in beiden Sprachtabellen. (Der
    /// Zugänglichkeitsbaum selbst ist in diesem Hosting-Aufbau nicht lesbar; die Struktur — ein
    /// Element je Folie, Eigenschaft Knopf, Aktion „Öffnen“ — steht in `HeroBannerView`.)
    @Test func theStageHintIsLocalizedInBothLanguageTables() {
        // Beide Sprachtabellen einzeln abfragen, ohne Rückfall auf den Schlüssel.
        let expected = ["de": "Details anzeigen", "en": "Show details"]
        for (language, value) in expected {
            guard let path = Bundle.main.path(forResource: language, ofType: "lproj"),
                  let table = Bundle(path: path) else {
                Issue.record("Sprachpaket \(language) fehlt"); continue
            }
            let found = table.localizedString(forKey: "Details anzeigen", value: "§fehlt§", table: nil)
            #expect(found == value, "\(language): „\(found)“ statt „\(value)“")
        }
    }

    // MARK: - Titel-Ersatz

    /// Eine Folie ohne Plakat — `states[3]` trägt weder Querbild noch Plakat.
    private var withoutImage: CatalogItem { states[3] }

    @Test func posterStageShowsTheInitialInsteadOfAnEmptySurfaceAndTheStageStays() async {
        let metrics = HomeStageMetrics(arrangement: .poster, windowWidth: 393, visibleHeight: 700)
        let (withImage, _) = await render(metrics: metrics, item: states[1])
        let (bare, pixel) = await render(metrics: metrics, item: withoutImage)
        guard let initial = bare["stage.initial"], let image = bare["stage.image"], let reference = withImage["stage.image"] else {
            Issue.record("Messmarken fehlen: \(bare.keys.sorted())")
            return
        }
        #expect(withImage["stage.initial"] == nil, "Mit Plakat kein Ersatz")
        #expect(initial.height > 0 && initial.maxY <= image.maxY + pixel, "Initiale in der Bildfläche")
        #expect(bare["stage.info"] == withImage["stage.info"], "Infoblock springt")
        #expect(image == reference, "Bühne springt: \(image) statt \(reference)")
    }

    /// Ohne Plakat läuft die Fläche des Titel-Ersatzes im Bühnenfuß in den Boden aus (Plan 4.7): Die
    /// unterste Pixelzeile des Bildes hat die Farbe des Bühnenbodens, keine Kante der Fläche 2. Kinobühne:
    /// Der Bühnenboden ist dunkel, auch auf der hellen Seite; die unterste Zeile der Bühne ist der helle Seitenboden.
    @Test func posterStageWithoutPosterFadesIntoTheBackgroundAtTheFoot() async {
        let metrics = HomeStageMetrics(arrangement: .poster, windowWidth: 393, visibleHeight: 700)
        let result = await render(width: metrics.drawnWidth, height: metrics.stageHeight) {
            HeroBannerView(item: withoutImage, metrics: metrics, onTap: {})
                .environment(\.colorScheme, .light)
        }
        let view = result.host.view!
        let size = view.bounds.size
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        guard let cg = image.cgImage else { Issue.record("kein Bild"); return }
        func pixel(_ x: Int, _ y: Int) -> [Int] {
            var data = [UInt8](repeating: 0, count: 4)
            let ctx = CGContext(
                data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            ctx?.draw(cg, in: CGRect(x: -x, y: -(cg.height - 1 - y), width: cg.width, height: cg.height))
            return data.prefix(3).map(Int.init)
        }
        func floor(_ scheme: ColorScheme) -> [Int] {
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
            UIColor(DesignTokens.background(for: scheme)).getRed(&red, green: &green, blue: &blue, alpha: nil)
            return [red, green, blue].map { Int(($0 * 255).rounded()) }
        }
        // Die letzte Zeile des Bildbereichs über dem Seitenfuß, am rechten Rand neben dem Infoblock: dunkler Bühnenboden.
        let footRow = min(metrics.imageHeight, metrics.stageHeight - HomeStageMetrics.pageFootBand)
        let imageFoot = pixel(cg.width - 2, Int(footRow * CGFloat(cg.height) / size.height) - 1)
        for (got, want) in zip(imageFoot, floor(.dark)) {
            #expect(abs(got - want) <= 2, "Bildfuß \(imageFoot) statt Bühnenboden \(floor(.dark))")
        }
        let stageFoot = pixel(cg.width - 2, cg.height - 1)
        for (got, want) in zip(stageFoot, floor(.light)) {
            #expect(abs(got - want) <= 2, "Bühnenfuß \(stageFoot) statt Seitenboden \(floor(.light))")
        }
    }

    @Test func splitPosterShowsTheInitialWhenThePosterIsMissing() async {
        let metrics = HomeStageMetrics(arrangement: .split, windowWidth: 820, visibleHeight: 1_100, topInset: 24)
        let (bare, pixel) = await render(metrics: metrics, item: withoutImage)
        guard let title = bare["stage.initial"], let poster = bare["stage.poster"] else {
            Issue.record("Messmarken fehlen: \(bare.keys.sorted())")
            return
        }
        #expect(title.minX >= poster.minX - pixel && title.maxX <= poster.maxX + pixel, "Initiale im Plakatfeld")
    }

}

extension StartStageMeasureHostedTests {
    // MARK: - Eingepasstes Plakat (Duo zugeklappt, höhenbegrenzt)

    /// Duo zugeklappt 466 × 678: Das 2:3-Plakat steht bei begrenzter Höhe **eingepasst** in der Mitte, der weiche
    /// Grund füllt die Fläche.
    @Test func aHeightLimitedPosterIsFittedInTheMiddleNotFilled() async {
        let limited = HomeStageMetrics(arrangement: .poster, windowWidth: 466, visibleHeight: 678)
        #expect(limited.isImageLimited)
        let (frames, pixel) = await render(metrics: limited, item: states[1])
        guard let image = frames["stage.image"], let fitted = frames["stage.fitted"],
              let backdrop = frames["stage.backdrop"] else {
            Issue.record("Messmarken fehlen: \(frames.keys.sorted())")
            return
        }
        #expect(approx(image.width, 466, pixel) && approx(image.height, limited.imageHeight, pixel), "Bildfläche \(image)")
        #expect(approx(backdrop.width, 466, pixel), "weicher Grund füllt \(backdrop)")
        #expect(approx(fitted.height, limited.imageHeight, pixel), "Plakathöhe \(fitted.height)")
        #expect(approx(fitted.width, limited.imageHeight / 1.5, pixel), "Plakatbreite \(fitted.width)")
        #expect(approx(fitted.midX, 233, pixel), "mittig \(fitted.midX)")
    }

    /// Leicht abweichendes Format (5:7) steht auf dem iPhone randlos, 3:4 bleibt ganz zu sehen (B-1011).
    @Test(arguments: [(CGSize(width: 500, height: 700), true), (CGSize(width: 600, height: 800), false)])
    func aSlightlyDifferentFormatStandsEdgeToEdge(poster: CGSize, fills: Bool) async throws {
        let url = try DetailStageMeasureHostedTests.posterFile(poster)
        defer { try? FileManager.default.removeItem(at: url) }
        var item = states[1]
        item.posterURLString = url.absoluteString
        let metrics = HomeStageMetrics(arrangement: .poster, windowWidth: 393, visibleHeight: 769)
        let (frames, pixel) = await render(metrics: metrics, item: item)
        let image = try #require(frames["stage.image"]), fitted = try #require(frames["stage.fitted"])
        #expect((approx(fitted.width, image.width, pixel) && approx(fitted.height, image.height, pixel)) == fills, "\(fitted) in \(image)")
        #expect((frames["stage.backdrop"] == nil) == fills)
    }

    /// Szenenbild-Aufbau ohne Querbild: Das Plakat steht ebenfalls eingepasst, nie gefüllt.
    @Test func aPosterOnlySlideIsFittedInTheSceneStageToo() async {
        let metrics = HomeStageMetrics(arrangement: .scene, windowWidth: 466, visibleHeight: 678)
        let (frames, pixel) = await render(metrics: metrics, item: states[1])
        guard let image = frames["stage.image"], let fitted = frames["stage.fitted"] else {
            Issue.record("Messmarken fehlen: \(frames.keys.sorted())")
            return
        }
        #expect(approx(fitted.height, image.height, pixel), "Plakathöhe \(fitted.height)")
        #expect(approx(fitted.width, image.height / 1.5, pixel), "Plakatbreite \(fitted.width)")
        #expect(fitted.width <= image.width + pixel)
    }

    /// Breites Raster, 300 pt sichtbar, AX5, langer Titel: Der Titelblock liegt vollständig in der
    /// Bildfläche (unter dem Wortmarkenband, über dem Punkteband).
    @Test func theTitleBlockStaysInsideTheImageAtAX5InAShortWideWindow() async {
        let metrics = HomeStageMetrics(
            arrangement: .scene, windowWidth: 820, visibleHeight: 300, dynamicTypeSize: .accessibility5
        )
        let (frames, pixel) = await render(metrics: metrics, item: EnrichedDemoData.whiteStageItem, typeSize: .accessibility5)
        guard let image = frames["stage.image"], let text = frames["stage.text"] else {
            Issue.record("Messmarken fehlen: \(frames.keys.sorted())")
            return
        }
        #expect(text.minY >= image.minY + HomeStageMetrics.wordmarkBand - pixel, "Titelblock oben \(text.minY)")
        #expect(text.maxY <= image.maxY - HomeStageMetrics.dotsBand + pixel, "Titelblock unten \(text.maxY)")
    }

    // MARK: - Seitlicher Sicherheitsrand (iPhone Duo, iPhone quer)

    /// iPhone Duo zugeklappt: 466 breit, rechts 86 Rand. Die Bühne zeichnet über die volle Breite.
    @Test func posterStageOnTheDuoDrawsTheFullWidth() async {
        let metrics = HomeStageMetrics(
            arrangement: .poster, windowWidth: 380, visibleHeight: 678, topInset: 0, leadingInset: 0, trailingInset: 86
        )
        #expect(metrics.isImageLimited)
        let (frames, pixel) = await render(metrics: metrics, item: states[1])
        guard let image = frames["stage.image"] else {
            Issue.record("Messmarken fehlen: \(frames.keys.sorted())")
            return
        }
        #expect(approx(image.width, 466, pixel), "Bildfläche \(image.width)")
        #expect(approx(image.height, metrics.imageHeight, pixel))
    }

    /// iPhone quer 874 × 402 mit 62 / 62: Der Titelblock beginnt am Sicherheitsrand plus Rasterrand.
    @Test func sceneStageInLandscapeStandsInsideTheNotchInsets() async {
        let metrics = HomeStageMetrics(
            arrangement: .scene, windowWidth: 750, visibleHeight: 402, topInset: 0, leadingInset: 62, trailingInset: 62
        )
        let (frames, pixel) = await render(metrics: metrics, item: states[0])
        guard let image = frames["stage.image"], let text = frames["stage.text"] else {
            Issue.record("Messmarken fehlen")
            return
        }
        #expect(approx(image.width, 874, pixel))
        #expect(approx(text.minX, 62 + metrics.grid.margin, pixel), "Titelblock \(text.minX)")
        #expect(text.maxX <= 874 - 62 - metrics.grid.margin + pixel)
    }

}

extension StartStageMeasureHostedTests {
    // MARK: - iPad

    /// iPad: Plakat rechts auf fünf Spalten (quer füllt die Bühne das Fenster, das Plakat folgt der Höhe), links der Infoblock an der
    /// Stelle des Szenenbilds — unten bündig mit dem Plakat (B-974, Kinobühne).
    @Test(arguments: [(820, 1_180), (1_194, 834)] as [(CGFloat, CGFloat)])
    func splitStagePutsTheInfoBlockAtTheFootOfThePoster(width: CGFloat, visible: CGFloat) async {
        let metrics = HomeStageMetrics(arrangement: .split, windowWidth: width, visibleHeight: visible, topInset: 24)
        let (frames, pixel) = await render(metrics: metrics, item: states[1])
        expectInfoBlock(frames, metrics, pixel, "zweigeteilt \(width)")
        guard let poster = frames["stage.poster"], let info = frames["stage.info"] else {
            Issue.record("Messmarken fehlen: \(frames.keys.sorted())")
            return
        }
        let grid = metrics.grid
        #expect(approx(poster.maxX, metrics.drawnWidth - grid.margin, pixel), "rechts an der Randlinie")
        #expect(metrics.fillsWindow == (width > visible))
        #expect(approx(poster.width, metrics.splitPosterSize.width, pixel))
        if !metrics.fillsWindow { #expect(approx(poster.width, grid.columnSpanWidth(5), pixel)) }
        #expect(approx(poster.height, poster.width * 1.5, pixel), "Spalte = Plakat, keine Balken")
        #expect(info.maxX < poster.minX, "Infoblock endet bei \(info.maxX), Plakat beginnt bei \(poster.minX)")
        #expect(approx(info.maxY, poster.maxY, pixel), "Infoblock endet bei \(info.maxY), Plakat bei \(poster.maxY)")
    }

    @Test func wideSceneKeepsTheTextInTheSixColumnBlockOnTheLeft() async {
        let metrics = HomeStageMetrics(arrangement: .scene, windowWidth: 1_180, visibleHeight: 820)
        let (frames, pixel) = await render(metrics: metrics, item: states[0])
        guard let image = frames["stage.image"], let text = frames["stage.text"] else {
            Issue.record("Messmarken fehlen")
            return
        }
        #expect(approx(image.height, metrics.imageHeight, pixel))
        #expect(approx(text.minX, metrics.grid.margin, pixel))
        #expect(approx(text.width, metrics.grid.columnSpanWidth(6), pixel))
    }
}

extension StartStageMeasureHostedTests {
    // MARK: - Formwechsel unter „Automatisch“ (B-898 R3b)

    /// Dieselbe Folie erst im hohen Fenster (820 × 1180, zweigeteilt), dann im breiten (1180 × 820,
    /// Szenenbild): Die Bühnenhöhe entspricht je Aufbau dem Rechenwert, und die Oberkante der ersten Reihe liegt
    /// in beiden Fenstern gleich weit unter der Bühne (Bühnenhöhe plus Reihenabstand, ohne Zwischenwerte).
    @Test func rotatingUnderAutomaticSwitchesTheArrangementAndTheFirstRowSitsOneGapBelowTheStage() async {
        let item = states[0]
        var gaps: [CGFloat] = []
        var arrangements: [HomeStageMetrics.Arrangement] = []
        var pixel: CGFloat = 1
        for (width, height, shape) in [(CGFloat(820), CGFloat(1_180), WindowShape.tall), (1_180, 820, .wide)] {
            let context = ArtworkPresentation.Context(
                offersAutomatic: true, defaultsToAutomatic: true, windowShape: shape
            )
            let arrangement = HomeStageMetrics.arrangement(
                style: ArtworkPresentation.style(raw: "automatic", context: context),
                windowWidth: width, windowShape: shape, isPlainPhone: context.isPlainPhone
            )
            let metrics = HomeStageMetrics(arrangement: arrangement, windowWidth: width, visibleHeight: height, topInset: 24)
            let result = await render(width: metrics.drawnWidth, height: metrics.stageHeight + 400) {
                VStack(alignment: .leading, spacing: 0) {
                    HeroBannerView(item: item, metrics: metrics, onTap: {})
                    ContentRailStrip(
                        label: "Reihe", entries: [item], grid: metrics.grid, item: { $0 }, measureID: "rail"
                    )
                }
            }
            pixel = result.pixel
            guard let scroll = result.frames["rail.scroll"] else {
                Issue.record("Reihe nicht gemessen: \(result.frames.keys.sorted())")
                return
            }
            arrangements.append(arrangement)
            gaps.append(scroll.minY - metrics.stageHeight)
            switch arrangement {
            case .split:
                #expect(approx(metrics.stageHeight, metrics.splitContentHeight, pixel))
            default:
                #expect(approx(result.frames["stage.image"]?.height ?? -1, metrics.imageHeight, pixel))
            }
        }
        #expect(arrangements == [.split, .scene])
        #expect(gaps.count == 2, "nicht in beiden Fenstern gemessen")
        if gaps.count == 2 {
            #expect(approx(gaps[0], gaps[1], pixel), "Abstand der ersten Reihe springt: \(gaps)")
            #expect(gaps[0] >= 0)
        }
    }
}
#endif

import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-898 R5a, Plan R5 Abschnitt 4 (Netz 3) und 6: Messtest des Detailkopfs am gerenderten Baustein
/// (`DetailStageView`), nach dem Muster von `StartStageMeasureHostedTests`. Der Kopf wird in festen
/// Fenstergrößen gerendert; die markierten Elemente (`designMeasured`) melden ihre Rahmen. Toleranz: ein
/// Pixel (1 ÷ Bildschirmskala). Geprüft wird:
/// - linke Kanten auf der Randlinie, rechts symmetrisch, Abstände 12 / 12 und 32 beziehungsweise 40,
/// - Szenenbild und Plakat: Knopfreihe, Wertungen und Titel an derselben Stelle (Kinobühne),
/// - Rahmen von Knopfreihe und erstem Abschnitt **gleich vor und nach** dem Eintreffen von Meta und Wertung,
/// - Kopfhöhe konstant über Szenenbild → nur Plakat → kleines Plakat → kein Bild,
/// - begrenztes Plakat eingepasst statt gefüllt, kleines Plakat nicht breiter als der Deckel,
/// - Fuß ohne harte Kante in den Boden der Seite, in hell und dunkel; die Bühne darüber ist immer dunkel.
///
/// Die Bilder entstehen lokal als Dateien: kein Netz, keine Produktionsdaten.
@Suite @MainActor struct DetailStageMeasureHostedTests {
    final class Sink { var frames: [String: CGRect] = [:] }

    struct Rendered {
        let frames: [String: CGRect]
        let pixel: CGFloat
        let host: UIViewController
    }

    /// Rendert `content` in einem Fenster fester Größe und liefert die gemeldeten Rahmen. Wartet
    /// höchstens `settle` Durchläufe zu 40 ms, bis `until` erfüllt ist.
    func render<Content: View>(
        width: CGFloat, height: CGFloat, typeSize: DynamicTypeSize = .large, scheme: ColorScheme = .light,
        settle: Int = 12, until: (([String: CGRect]) -> Bool)? = nil, @ViewBuilder _ content: () -> Content
    ) async -> Rendered {
        let sink = Sink()
        let root = content()
            .environment(\.dynamicTypeSize, typeSize)
            .environment(\.colorScheme, scheme)
            .frame(width: width, height: height, alignment: .topLeading)
            .coordinateSpace(.named(DesignMeasure.space))
            .onPreferenceChange(DesignMeasureKey.self) { sink.frames = $0 }
            .ignoresSafeArea()
        let host = UIHostingController(rootView: root)
        host.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: height))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        let stepMs = until == nil ? 40 : 20
        let steps = until == nil ? settle : settle * 2
        for _ in 0..<steps {
            try? await Task.sleep(for: .milliseconds(stepMs))
            host.view.layoutIfNeeded()
            if let until, until(sink.frames) { break }
        }
        return Rendered(frames: sink.frames, pixel: 1 / max(host.traitCollection.displayScale, 1), host: host)
    }

    struct Case {
        var meta = DetailMetaRow.Content(year: 2024, runtimeMinutes: 118, ageRating: "12", genre: "Drama")
        var ratings = [DetailRating(id: "tmdb", value: "7,6")]
    }

    /// Kopf samt Platzhalter-Abschnitt darunter — so wie die Screens ihn bauen.
    func head(
        metrics: DetailStageMetrics, item: CatalogItem, content: Case = Case(),
        title: String = "Ein langer Titel, der in zwei Zeilen steht"
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            DetailStageView(
                metrics: metrics, kind: .film, title: title, meta: content.meta, ratings: content.ratings,
                sceneURL: item.backdropURLString, posterURL: item.posterURLString,
                actions: {
                    Button {} label: { Text(verbatim: "Abspielen").frame(maxWidth: .infinity) }
                        .buttonStyle(.leinwandPrimary(controls: metrics.controls))
                }
            )
            Text(verbatim: "Erster Abschnitt")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, metrics.contentLeading)
                .detailFirstSection(metrics)
        }
    }

    var items: [CatalogItem] { EnrichedDemoData.landscapes.map(\.item) }
    var withScene: CatalogItem { items[0] } // mit Szenenbild und Plakat
    /// Nur Plakat (500 × 750).
    var posterOnly: CatalogItem { items[1] }
    var withoutImage: CatalogItem { items[3] }
    var smallPoster: CatalogItem { EnrichedDemoData.smallPosterItem }

    func approx(_ lhs: CGFloat, _ rhs: CGFloat, _ pixel: CGFloat) -> Bool { abs(lhs - rhs) <= pixel }

    static let anyLongTitle = "Ein langer Titel, der in zwei Zeilen steht und noch länger wird"

    func stage(_ arrangement: DetailStageMetrics.Arrangement, _ window: CGSize, _ size: DynamicTypeSize = .large) -> DetailStageMetrics {
        DetailStageMetrics(arrangement: arrangement, windowWidth: window.width, visibleHeight: window.height, topInset: 24, dynamicTypeSize: size)
    }

    // MARK: - Randlinie, Abstände, Knopfstelle

    @Test(arguments: [CGSize(width: 393, height: 790), CGSize(width: 820, height: 1_180), CGSize(width: 1_180, height: 800)])
    func theInfoBlockStandsOnTheMarginWithTheGridSpacings(window: CGSize) async {
        let metrics = stage(.scene, window)
        let result = await render(width: window.width, height: metrics.headHeight + 300) { head(metrics: metrics, item: withScene) }
        let frames = result.frames
        let pixel = result.pixel
        guard let stage = frames["detail.stage"], let text = frames["detail.text"], let meta = frames["detail.meta"],
              let ratings = frames["detail.ratings"], let actions = frames["detail.actions"],
              let first = frames["detail.firstSection"] else {
            Issue.record("\(window): Messmarken fehlen: \(frames.keys.sorted())")
            return
        }
        let margin = metrics.grid.margin
        #expect(approx(stage.height, metrics.headHeight, pixel), "Kopfhöhe \(stage.height)")
        #expect(approx(text.minX, margin, pixel) && approx(meta.minX, margin, pixel) && approx(actions.minX, margin, pixel))
        #expect(approx(text.width, metrics.textBlockWidth, pixel) && approx(actions.width, metrics.actionRowWidth, pixel))
        #expect(approx(meta.maxY, text.maxY, pixel))
        #expect(approx(ratings.minY - text.maxY, metrics.headerBlocks, pixel), "Meta → Wertung \(ratings.minY - text.maxY)")
        #expect(approx(actions.minY - ratings.maxY, metrics.headerBlocks, pixel), "Wertung → Knöpfe \(actions.minY - ratings.maxY)")
        #expect(approx(actions.maxY, metrics.actionRowBottom, pixel), "Knopfunterkante \(actions.maxY) statt \(metrics.actionRowBottom)")
        #expect(approx(actions.height, metrics.actionRowHeight, pixel) && approx(ratings.height, metrics.ratingRowHeight, pixel))
        #expect(text.height <= metrics.titleBlockHeight + pixel, "Titelblock \(text.height)")
        #expect(approx(first.minY - stage.maxY, metrics.grid.stageToFirstSection, pixel), "Kopf → Abschnitt \(first.minY - stage.maxY)")
    }

    /// Kinobühne: Szenenbild und Plakat unterscheiden sich nur im Bild, nie in Text, Wertungen, Knopf und Seitenanfang.
    @Test(
        arguments: [CGSize(width: 393, height: 790), CGSize(width: 820, height: 1_180), CGSize(width: 1_180, height: 800)],
        [DynamicTypeSize.large, .accessibility3]
    )
    func sceneAndPosterPutEverythingInTheSamePlace(window: CGSize, size: DynamicTypeSize) async {
        let scene = stage(.scene, window, size), poster = stage(.split, window, size)
        let lhs = await render(width: window.width, height: scene.headHeight + 300, typeSize: size) { head(metrics: scene, item: withScene) }
        let rhs = await render(width: window.width, height: poster.headHeight + 300, typeSize: size) { head(metrics: poster, item: withScene) }
        for key in ["detail.stage", "detail.overline", "detail.text", "detail.meta", "detail.ratings", "detail.actions", "detail.firstSection"] {
            guard let one = lhs.frames[key], let two = rhs.frames[key] else {
                Issue.record("\(window) \(size): Marke \(key) fehlt: \(lhs.frames.keys.sorted()) / \(rhs.frames.keys.sorted())")
                continue
            }
            #expect(approx(one.minX, two.minX, rhs.pixel) && approx(one.minY, two.minY, rhs.pixel) && approx(one.width, two.width, rhs.pixel)
                && approx(one.height, two.height, rhs.pixel), "\(window) \(size) \(key): Szenenbild \(one), Plakat \(two)")
        }
    }

    // MARK: - Kein Sprung beim Nachladen

    @Test(arguments: [DetailStageMetrics.Arrangement.scene, .split], [CGFloat(393), 820])
    func theButtonRowAndTheFirstSectionStayPutWhenMetaAndRatingsArrive(arrangement: DetailStageMetrics.Arrangement, width: CGFloat) async {
        let metrics = stage(arrangement, CGSize(width: width, height: 1_180))
        let bare = Case(meta: DetailMetaRow.Content(), ratings: [])
        let before = await render(width: width, height: metrics.headHeight + 400) { head(metrics: metrics, item: withScene, content: bare) }
        let after = await render(width: width, height: metrics.headHeight + 400) { head(metrics: metrics, item: withScene) }
        for key in ["detail.actions", "detail.ratings", "detail.firstSection", "detail.text", "detail.meta"] {
            guard let first = before.frames[key], let second = after.frames[key] else {
                Issue.record("\(arrangement): Marke \(key) fehlt: \(before.frames.keys.sorted()) / \(after.frames.keys.sorted())")
                continue
            }
            #expect(approx(first.minX, second.minX, after.pixel) && approx(first.minY, second.minY, after.pixel)
                && approx(first.width, second.width, after.pixel) && approx(first.height, second.height, after.pixel),
                "\(arrangement) \(key) springt: \(first) → \(second)")
        }
    }

    /// Entfallene Zeilen und ein kürzerer oder längerer Titel bewegen nur den Text darüber, nie Knopf und Seitenanfang.
    @Test(arguments: [DetailStageMetrics.Arrangement.scene, .split], [CGFloat(393), 820])
    func droppedRowsAndOtherTitlesLeaveTheButtonAndTheFirstSectionInPlace(arrangement: DetailStageMetrics.Arrangement, width: CGFloat) async {
        let full = stage(arrangement, CGSize(width: width, height: 1_180))
        let dropped = DetailStageMetrics(
            arrangement: arrangement, windowWidth: width, visibleHeight: 1_180, topInset: 24, reservesMetaRow: false, reservesRatingRow: false
        )
        let bare = Case(meta: DetailMetaRow.Content(), ratings: [])
        let before = await render(width: width, height: full.headHeight + 300) { head(metrics: full, item: withScene, title: Self.anyLongTitle) }
        let after = await render(width: width, height: full.headHeight + 300) { head(metrics: dropped, item: withScene, content: bare, title: "Kurz") }
        #expect(after.frames["detail.ratings"] == nil && after.frames["detail.meta"] == nil, "keine leeren Zeilen")
        for key in ["detail.stage", "detail.actions", "detail.firstSection"] {
            guard let first = before.frames[key], let second = after.frames[key] else { Issue.record("Marke \(key) fehlt"); continue }
            #expect(approx(first.minY, second.minY, after.pixel) && approx(first.height, second.height, after.pixel), "\(key): \(first) → \(second)")
        }
        if let text = after.frames["detail.text"], let actions = after.frames["detail.actions"] {
            #expect(approx(actions.minY - text.maxY, dropped.headerBlocks, after.pixel), "der Titel rückt an den Knopf: \(actions.minY - text.maxY)")
        } else {
            Issue.record("Titel oder Knopf fehlt")
        }
    }

    /// Welches Bild auch immer kommt oder fehlt: Kopf, Text und Knopf bleiben stehen.
    @Test(arguments: [DetailStageMetrics.Arrangement.scene, .split], [CGFloat(393), 820])
    func theHeadStaysConstantAcrossSceneOnlyPosterSmallPosterAndNoImage(arrangement: DetailStageMetrics.Arrangement, width: CGFloat) async {
        let metrics = stage(arrangement, CGSize(width: width, height: 1_180))
        var reference: [String: CGRect]?
        for item in [withScene, posterOnly, smallPoster, withoutImage] {
            let result = await render(width: width, height: metrics.headHeight + 300) { head(metrics: metrics, item: item) }
            guard let reference else { reference = result.frames; continue }
            for key in ["detail.stage", "detail.text", "detail.ratings", "detail.actions", "detail.firstSection"] {
                guard let lhs = reference[key], let rhs = result.frames[key] else {
                    Issue.record("\(arrangement) \(item.title): Marke \(key) fehlt")
                    continue
                }
                #expect(approx(lhs.minY, rhs.minY, result.pixel) && approx(lhs.height, rhs.height, result.pixel),
                    "\(arrangement) \(item.title) \(key): \(rhs) statt \(lhs)")
            }
        }
    }

    // MARK: - Drei Titelzeilen bei großer Schrift (Nutzerentscheid 2026-12-22)

    @Test func aLongTitleUsesTheThirdLineAtAccessibilitySizesAndStaysInsideItsBlock() async {
        let size = DynamicTypeSize.accessibility2
        let metrics = stage(.split, CGSize(width: 402, height: 791), size)
        #expect(metrics.titleLineLimit == 3)
        let short = await render(width: 402, height: metrics.headHeight + 300, typeSize: size) { head(metrics: metrics, item: withScene, title: "Kurz") }
        let long = await render(width: 402, height: metrics.headHeight + 300, typeSize: size) {
            head(metrics: metrics, item: withScene, title: "Antarctica: Gefangen im Eis und noch viel weiter (2006)")
        }
        guard let one = short.frames["detail.text"], let three = long.frames["detail.text"], let actions = long.frames["detail.actions"] else {
            Issue.record("Messmarken fehlen")
            return
        }
        #expect(three.height > one.height * 1.5, "der lange Titel nutzt mehr Zeilen: \(one.height) → \(three.height)")
        #expect(three.height <= metrics.titleBlockHeight + long.pixel, "\(three.height) höher als reserviert \(metrics.titleBlockHeight)")
        #expect(approx(actions.maxY, metrics.actionRowBottom, long.pixel))
    }
}

extension DetailStageMeasureHostedTests {
    // MARK: - Gestapeltes Plakat

    @Test func aHeightLimitedPosterIsFittedInTheMiddleNotFilled() async {
        let metrics = stage(.split, CGSize(width: 466, height: 640))
        #expect(metrics.arrangement == .poster && metrics.headHeight < 466 * 1.5 * 0.9)
        let result = await render(width: 466, height: metrics.headHeight + 300) { head(metrics: metrics, item: posterOnly) }
        guard let fitted = result.frames["detail.fitted"], let backdrop = result.frames["detail.backdrop"] else {
            Issue.record("Messmarken fehlen: \(result.frames.keys.sorted())")
            return
        }
        let pixel = result.pixel
        #expect(approx(backdrop.width, 466, pixel), "weicher Grund füllt \(backdrop)")
        #expect(approx(fitted.height, metrics.headHeight, pixel), "Plakathöhe \(fitted.height)")
        #expect(approx(fitted.width, metrics.headHeight / 1.5, pixel), "Plakatbreite \(fitted.width)")
        #expect(approx(fitted.midX, 233, pixel), "mittig \(fitted.midX)")
    }

    @Test func aFullWidthPosterIsEdgeToEdgeUncroppedAndAtTheTop() async {
        let metrics = stage(.split, CGSize(width: 393, height: 790))
        let result = await render(width: 393, height: metrics.headHeight + 300) { head(metrics: metrics, item: posterOnly) }
        guard let fitted = result.frames["detail.fitted"] else {
            Issue.record("Messmarken fehlen: \(result.frames.keys.sorted())")
            return
        }
        #expect(approx(fitted.minX, 0, result.pixel) && approx(fitted.minY, 0, result.pixel), "randlos oben \(fitted)")
        #expect(approx(fitted.width, 393, result.pixel) && approx(fitted.height, 393 * 1.5, result.pixel), "unbeschnitten \(fitted)")
        #expect(result.frames["detail.backdrop"] == nil, "Randlos füllend braucht keinen weichen Grund")
    }

    @Test func aSmallPosterIsNotWiderThanTheCapAndStaysCentered() async {
        let metrics = stage(.split, CGSize(width: 393, height: 790))
        // Die Quellbreite kommt asynchron aus den Kopfdaten: warten, bis das Plakat klein steht.
        let isSmall: ([String: CGRect]) -> Bool = { ($0["detail.fitted"]?.width ?? 999) < 300 }
        let result = await render(width: 393, height: metrics.headHeight + 300, settle: 75, until: isSmall) {
            head(metrics: metrics, item: smallPoster)
        }
        guard let fitted = result.frames["detail.fitted"] else {
            Issue.record("Messmarken fehlen: \(result.frames.keys.sorted())")
            return
        }
        let scale = max(result.host.traitCollection.displayScale, 1)
        let cap = 2 * 300 / scale
        #expect(fitted.width <= cap + result.pixel, "Plakat \(fitted.width) breiter als der Deckel \(cap)")
        #expect(approx(fitted.midX, 393 / 2, result.pixel), "mittig \(fitted.midX)")
        #expect(result.frames["detail.backdrop"] != nil, "weiche Fassung hinter dem kleinen Plakat")
    }

    /// Wie auf dem iPad-Gerät gesehen: Auch ein kleines Anbieterplakat muss als **Bild** stehen, nie als Initiale auf Fläche 2.
    @Test(arguments: [DetailStageMetrics.Arrangement.scene, .split], [CGFloat(393), 820])
    func aSmallPosterShowsUpInEveryArrangementAndNeverAsTheInitial(arrangement: DetailStageMetrics.Arrangement, width: CGFloat) async {
        let metrics = stage(arrangement, CGSize(width: width, height: 1_180))
        let shown: ([String: CGRect]) -> Bool = { $0["detail.backdrop"] != nil && $0["detail.fitted"] != nil }
        let result = await render(
            width: width, height: metrics.headHeight + 300, settle: 75, until: shown
        ) {
            head(metrics: metrics, item: smallPoster, title: "Das kleine Plakat")
        }
        #expect(result.frames["detail.fitted"] != nil, "\(arrangement) \(width): kein Bild gezeigt")
        #expect(result.frames["detail.initial"] == nil, "\(arrangement) \(width): nur die Initiale statt des Plakats")
    }

    // MARK: - Plakat rechts

    /// Mit „Plakat“ und als Rückfall eines fehlenden Szenenbilds: rechts an der Randlinie, bündig mit dem Knopf, frei vom Text.
    @Test(arguments: [DetailStageMetrics.Arrangement.scene, .split], [CGSize(width: 820, height: 1_180), CGSize(width: 1_180, height: 800)])
    func theSidePosterStandsRightAndLevelWithTheButton(arrangement: DetailStageMetrics.Arrangement, window: CGSize) async {
        let metrics = stage(arrangement, window)
        let result = await render(width: window.width, height: metrics.headHeight + 300) { head(metrics: metrics, item: posterOnly) }
        guard let poster = result.frames["detail.poster"], let text = result.frames["detail.text"],
              let actions = result.frames["detail.actions"] else {
            Issue.record("Messmarken fehlen: \(result.frames.keys.sorted())")
            return
        }
        let pixel = result.pixel
        #expect(approx(poster.maxX, window.width - metrics.grid.margin, pixel), "rechte Randlinie \(poster.maxX)")
        #expect(approx(poster.maxY, actions.maxY, pixel), "bündig mit dem Knopf: \(poster.maxY) / \(actions.maxY)")
        #expect(approx(poster.height, poster.width * 1.5, pixel), "keine Balken")
        #expect(text.maxX <= poster.minX, "Text \(text.maxX) unter dem Plakat \(poster.minX)")
    }
}

extension DetailStageMeasureHostedTests {
    // MARK: - Farben: Bühne immer dunkel, Fuß im Boden der Seite

    @Test(arguments: [DetailStageMetrics.Arrangement.scene, .split], [CGFloat(393), 820])
    func theStageIsDarkBehindTheTextAndItsFootIsThePage(arrangement: DetailStageMetrics.Arrangement, width: CGFloat) async throws {
        for scheme in [ColorScheme.light, .dark] { try await expectDarkStageOnThePage(scheme, arrangement, width) }
    }

    private func expectDarkStageOnThePage(_ scheme: ColorScheme, _ arrangement: DetailStageMetrics.Arrangement, _ width: CGFloat) async throws {
        let metrics = stage(arrangement, CGSize(width: width, height: 1_180))
        let result = await render(width: width, height: metrics.headHeight + 300, scheme: scheme, settle: 30) {
            head(metrics: metrics, item: EnrichedDemoData.whiteStageItem).background(DesignTokens.background(for: scheme))
        }
        let image = try #require(Self.snapshot(result.host.view))
        let foot = Self.pixel(image, CGPoint(x: width / 2, y: metrics.headHeight - 1), in: result.host.view)
        let page = Self.rgb(DesignTokens.background(for: scheme), scheme)
        #expect(zip(foot, page).allSatisfy { abs($0 - $1) <= 3 }, "\(scheme): Fuß \(foot) statt Seitenboden \(page)")
        // Links neben dem Text, auf Höhe des Titels: auch auf weißem Bild deutlich dunkler als die helle Seite.
        let titleTop = try #require(result.frames["detail.text"]).minY
        let beside = Self.pixel(image, CGPoint(x: metrics.contentLeading / 2, y: titleTop + 20), in: result.host.view)
        #expect(beside.allSatisfy { $0 < 130 }, "\(scheme) \(arrangement): Grund neben dem Titel \(beside)")
    }

    /// Der Schatten darf nur gemessen werden, wenn das gemessene Bild genau so gezeichnet ist. Dasselbe mittelgraue Plakat
    /// braucht gemessen kaum Deckung; klein oder eingepasst liegt seine weiche Fassung mit unter dem Text, dort gilt die volle.
    @Test func thePosterShadowIsOnlyMeasuredWhenThePosterFillsItsArea() async throws {
        func ground(source: CGSize, window: CGSize) async throws -> Int {
            let metrics = stage(.split, window)
            let url = FileManager.default.temporaryDirectory.appending(path: "grau-\(Int(source.width))-\(UUID().uuidString).png")
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let data = UIGraphicsImageRenderer(size: source, format: format).pngData { context in
                UIColor(white: 0.36, alpha: 1).setFill()
                context.fill(CGRect(origin: .zero, size: source))
            }
            try data.write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            var item = posterOnly
            item.posterURLString = url.absoluteString
            let result = await render(width: window.width, height: metrics.headHeight + 300, scheme: .dark, settle: 40) {
                head(metrics: metrics, item: item)
            }
            let image = try #require(Self.snapshot(result.host.view))
            return Self.pixel(image, CGPoint(x: metrics.contentLeading / 2, y: metrics.infoTop + 4), in: result.host.view)[0]
        }
        let tall = CGSize(width: 393, height: 790), short = CGSize(width: 466, height: 640)
        let measured = try await ground(source: CGSize(width: 780, height: 1_170), window: tall)
        let small = try await ground(source: CGSize(width: 300, height: 450), window: tall)
        let limited = try await ground(source: CGSize(width: 780, height: 1_170), window: short)
        #expect(measured > 65, "gemessen nur leicht abgedunkelt: \(measured)")
        #expect(small < 55, "kleines Plakat auf weicher Fassung: volle Deckung, \(small)")
        #expect(limited < 55, "eingepasstes Plakat auf weicher Fassung: volle Deckung, \(limited)")
    }

    static func snapshot(_ view: UIView) -> CGImage? {
        UIGraphicsImageRenderer(size: view.bounds.size).image { _ in view.drawHierarchy(in: view.bounds, afterScreenUpdates: true) }.cgImage
    }

    static func pixel(_ image: CGImage, _ point: CGPoint, in view: UIView) -> [Int] {
        let factor = CGFloat(image.width) / view.bounds.width
        var data = [UInt8](repeating: 0, count: 4)
        let context = CGContext(
            data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        context?.draw(image, in: CGRect(
            x: -point.x * factor, y: -(CGFloat(image.height) - 1 - point.y * factor), width: CGFloat(image.width), height: CGFloat(image.height)
        ))
        return data.prefix(3).map(Int.init)
    }

    static func rgb(_ color: Color, _ scheme: ColorScheme) -> [Int] {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        UIColor(color)
            .resolvedColor(with: UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light))
            .getRed(&red, green: &green, blue: &blue, alpha: nil)
        return [red, green, blue].map { Int(($0 * 255).rounded()) }
    }
}

// MARK: - Statusleiste im Tab- und Navigationsstapel

@MainActor @Observable private final class DetailStatusBarModel {
    var isLight = false
    var tab = 0
    var path: [Int] = []
    var position = ScrollPosition()
}

extension DetailStageMeasureHostedTests {
    private static let detailMetrics = DetailStageMetrics(arrangement: .scene, windowWidth: 393, visibleHeight: 769, topInset: 59)

    /// Helle Seite → Detail (1) → Seite ohne Kopf (2), daneben ein zweiter Tab; die Wurzel liest den Wunsch wie die App.
    private struct DetailStatusBarHarness: View {
        @Bindable var model: DetailStatusBarModel

        var body: some View {
            TabView(selection: $model.tab) {
                Tab(value: 0) {
                    NavigationStack(path: $model.path) {
                        Color.white.navigationDestination(for: Int.self) { step in
                            if step == 1 { detail } else { Color.white }
                        }
                    }
                } label: { Text(verbatim: "A") }
                Tab(value: 1) { Color.white } label: { Text(verbatim: "B") }
            }
            .onPreferenceChange(StageUnderStatusBarKey.self) { model.isLight = $0 }
        }

        private var detail: some View {
            ScrollView {
                VStack(spacing: 0) {
                    Color.black.frame(height: DetailStageMeasureHostedTests.detailMetrics.headHeight)
                    Color.white.frame(height: 3_000)
                }
            }
            .scrollPosition($model.position)
            .ignoresSafeArea()
            .detailStageBars(DetailStageMeasureHostedTests.detailMetrics)
            .detailNavigationBar()
        }
    }

    private func settles(_ expected: Bool, _ model: DetailStatusBarModel) async -> Bool {
        for _ in 0..<80 where model.isLight != expected { try? await Task.sleep(for: .milliseconds(25)) }
        try? await Task.sleep(for: .milliseconds(100)) // Der Wert muss auch stehen bleiben.
        return model.isLight == expected
    }

    /// Nur die gerade sichtbare Detailbühne färbt die Uhr hell — beim Öffnen, Scrollen, Tab-Wechsel, einer Seite darüber
    /// und jeder Rückkehr, auch mit erhaltenem Scrollstand.
    @Test func theStatusBarFollowsTheVisibleDetailStage() async throws {
        let model = DetailStatusBarModel()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = UIHostingController(rootView: DetailStatusBarHarness(model: model))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }

        #expect(await settles(false, model), "helle Seite")
        model.path = [1]
        #expect(await settles(true, model), "Detail geöffnet")
        model.tab = 1
        #expect(await settles(false, model), "anderer Tab über der Bühne")
        model.tab = 0
        #expect(await settles(true, model), "zurück im Tab")
        model.path = [1, 2]
        #expect(await settles(false, model), "Seite ohne Kopf darüber")
        model.path = [1]
        #expect(await settles(true, model), "zurück zum Detail")

        model.position.scrollTo(y: Self.detailMetrics.headHeight + 300)
        #expect(await settles(false, model), "auf den hellen Boden gescrollt")
        model.tab = 1
        #expect(await settles(false, model), "gescrollt, anderer Tab")
        model.tab = 0
        #expect(await settles(false, model), "gescrollt zurück: weiter heller Boden")
        model.position.scrollTo(y: 0)
        #expect(await settles(true, model), "wieder oben")
        model.path = []
        #expect(await settles(false, model), "Detail geschlossen")
    }
}

@MainActor @Observable private final class DetailBarProbe {
    var isLoaded = false
    var bar: Bool?
    var status = false
}

// MARK: - Lädt → geladen / Offline (B-898 R5b, Plan R5 3.3 und Fassung 2, Punkt 10)

extension DetailStageMeasureHostedTests {
    private static let title = "Ein langer Titel, der in zwei Zeilen steht"

    private func neutralPage(
        raw: String, reservation: DetailHeadReservation, @ViewBuilder below: @escaping () -> some View
    ) -> some View {
        DetailNeutralPage(title: Self.title, artwork: nil, presentationRaw: raw, reservation: reservation, below: below)
    }

    private func loadedMetrics(raw: String) -> DetailStageMetrics {
        DetailStageMetrics(
            arrangement: DetailStageMetrics.arrangement(for: ArtworkPresentation.style(raw: raw, context: .fixed)),
            windowWidth: 393, visibleHeight: 900
        )
    }

    /// „Lädt → geladen“: Jedes Element, das in beiden Zuständen existiert, behält seinen Platz.
    @Test(arguments: ["poster", "backdrop"])
    func loadingToLoadedKeepsEveryElementThatExistsInBothStates(raw: String) async {
        var running = DetailHeadReservation()
        running.begin(owner: "serie")
        let reservation = running
        let metrics = loadedMetrics(raw: raw)
        let loading = await render(width: 393, height: 900) {
            neutralPage(raw: raw, reservation: reservation) { DetailLoadingIndicator() }
        }
        let loaded = await render(width: 393, height: 900) { head(metrics: metrics, item: withScene, title: Self.title) }
        for key in ["detail.stage", "detail.text", "detail.ratings", "detail.actions", "detail.firstSection"] {
            guard let before = loading.frames[key], let after = loaded.frames[key] else {
                Issue.record("\(raw): Marke \(key) fehlt: \(loading.frames.keys.sorted()) / \(loaded.frames.keys.sorted())")
                continue
            }
            let samePlace = approx(before.minX, after.minX, loaded.pixel) && approx(before.minY, after.minY, loaded.pixel)
            #expect(samePlace, "\(raw) \(key) springt: \(before) → \(after)")
            // Der erste Abschnitt trägt andere Inhalte (Ladeanzeige gegen Inhalt): nur sein Ort zählt.
            if key != "detail.firstSection" {
                #expect(approx(before.height, after.height, loaded.pixel), "\(raw) \(key) Höhe \(before.height) → \(after.height)")
            }
        }
    }

    /// „Lädt → Offline“: Kopf und Hinweis bleiben stehen, die leeren Zeilen entfallen.
    @Test(arguments: ["poster", "backdrop"])
    func loadingToOfflineKeepsTheHeadAndTheHintInPlace(raw: String) async {
        var running = DetailHeadReservation()
        let attempt = running.begin(owner: "serie")
        var settled = running
        settled.settle(attempt)
        let (before, after) = (running, settled)
        let loading = await render(width: 393, height: 900) {
            neutralPage(raw: raw, reservation: before) { DetailLoadingIndicator() }
        }
        let offline = await render(width: 393, height: 900) {
            neutralPage(raw: raw, reservation: after) {
                DetailOfflineNotice(title: "Folgenliste benötigt Internet", message: "Bereits geladene Folgen.", onRetry: {})
            }
        }
        #expect(offline.frames["detail.ratings"] == nil && offline.frames["detail.meta"] == nil, "keine leeren Zeilen")
        for key in ["detail.stage", "detail.actions", "detail.firstSection"] {
            guard let first = loading.frames[key], let second = offline.frames[key] else { Issue.record("\(raw): \(key) fehlt"); continue }
            #expect(approx(first.minY, second.minY, offline.pixel), "\(raw) \(key): \(first) → \(second)")
        }
    }

    /// Befund 2026-12-22: Der Ladekopf der Serie verschwindet erst nach dem Erscheinen des geladenen Kopfs und löschte dabei dessen
    /// Meldung — die Knöpfe der Leiste standen im hellen Modus schwarz auf dem Bild. Die Seite muss danach „über der Bühne“ kennen.
    @Test func theBarStaysOverTheStageWhenTheLoadedHeadReplacesTheLoadingHead() async {
        struct Page: View {
            let model: DetailBarProbe
            var body: some View {
                Group {
                    if model.isLoaded { scroll(Color.gray) } else { scroll(Color.black) }
                }
                .onPreferenceChange(DetailBarOverStageKey.self) { [model] value in MainActor.assumeIsolated { model.bar = value } }
                .onPreferenceChange(StageUnderStatusBarKey.self) { [model] value in MainActor.assumeIsolated { model.status = value } }
            }
            private func scroll(_ color: Color) -> some View {
                ScrollView { color.frame(height: 2_000) }
                    .detailStageBars(DetailStageMetrics(arrangement: .scene, windowWidth: 393, visibleHeight: 790, topInset: 100))
            }
        }
        let model = DetailBarProbe()
        let result = await render(width: 393, height: 852) { Page(model: model) }
        #expect(model.bar == true && model.status)
        model.isLoaded = true
        for _ in 0..<10 {
            try? await Task.sleep(for: .milliseconds(30))
            result.host.view.layoutIfNeeded()
        }
        #expect(model.bar == true, "der verschwindende Ladekopf löscht die Meldung des geladenen: \(String(describing: model.bar))")
        #expect(model.status, "die Uhr steht weiter über der Bühne")
    }
}

// MARK: - Initialen im Besetzungskreis (Abnahmebefund R5b)

extension DetailStageMeasureHostedTests {
    /// Die Initialen stehen bei jeder Schriftgröße vollständig im festen Kreis: Ab der größten Standardstufe
    /// wachsen sie nicht mehr, ihr Rahmen ist bei AX3 und AX5 derselbe wie bei xxxLarge und passt in den Kreis.
    @Test(arguments: ["Mara Young", "Sam Alba", "Joe"], [CastCircle.Layout.stacked, .row])
    func castInitialsDoNotGrowBeyondTheCircleAtAccessibilitySizes(name: String, layout: CastCircle.Layout) async {
        let diameter: CGFloat = 56
        var widths: [DynamicTypeSize: CGFloat] = [:]
        for size in [DynamicTypeSize.xxxLarge, .accessibility3, .accessibility5] {
            let result = await render(width: 393, height: 400, typeSize: size) {
                CastCircle(name: name, imageURL: nil, role: "Rolle", diameter: diameter, layout: layout)
            }
            guard let initials = result.frames["cast.initials"] else {
                Issue.record("\(name) \(size): Marke fehlt: \(result.frames.keys.sorted())")
                continue
            }
            widths[size] = initials.width
            #expect(initials.width <= diameter + result.pixel, "\(name) \(size) \(layout): Initialen \(initials.width) breiter als der Kreis")
        }
        #expect(widths[.accessibility3] == widths[.xxxLarge] && widths[.accessibility5] == widths[.xxxLarge],
            "\(name) \(layout): Initialen wachsen über xxxLarge hinaus: \(widths)")
    }
}
#endif

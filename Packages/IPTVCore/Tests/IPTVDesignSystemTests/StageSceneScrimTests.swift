import CoreGraphics
import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// Kinobühne: Der Schatten hinter dem Text ist nur so stark, wie das Bild es verlangt, und läuft neben dem Text aus.
@Suite("Kinobühne — Schatten nach Bildhelligkeit")
struct StageSceneScrimTests {
    private static let wide = StageSceneScrim(
        area: CGSize(width: 1_200, height: 800), textFrame: CGRect(x: 32, y: 500, width: 528, height: 230), fillsArea: true
    )

    @Test("Dunkles Bild: Mindestdeckung; weißes Bild: weit mehr, nie über der vollen", arguments: [false, true])
    func coverageFollowsTheImage(increasedContrast: Bool) {
        let full = ImageFade.stageScrimCoverage(increasedContrast: increasedContrast)
        func coverage(_ gray: Double) -> Double {
            StageSceneScrim.coverage(for: Array(repeating: [gray, gray, gray], count: 64), increasedContrast: increasedContrast)
        }
        #expect(coverage(0.05) == StageSceneScrim.minimumCoverage)
        #expect(coverage(1) > 0.6 && coverage(1) <= full)
        let steps = stride(from: 0.0, through: 1.0, by: 0.05).map(coverage)
        #expect(zip(steps.dropFirst(), steps).allSatisfy { $0 >= $1 }, "heller heißt nie schwächer")
    }

    @Test("Auf jeder gemessenen Helligkeit hält der Text den Zielkontrast", arguments: [false, true])
    func theTargetContrastHolds(increasedContrast: Bool) {
        for step in 0...20 {
            let pixel = Array(repeating: Double(step) / 20, count: 3)
            let coverage = StageSceneScrim.coverage(for: [pixel], increasedContrast: increasedContrast)
            let contrast = StageSceneScrim.contrast(onPixel: pixel, coverage: coverage)
            #expect(contrast >= StageSceneScrim.targetContrast(increasedContrast: increasedContrast), "Grau \(step) von 20")
        }
    }

    @Test("Gemessen werden die hellen Stellen, nicht der Durchschnitt; ohne Messwerte gilt die volle Deckung")
    func brightSpotsDecide() {
        let mixed = Array(repeating: [0.0, 0, 0], count: 80) + Array(repeating: [1.0, 1, 1], count: 20)
        #expect(StageSceneScrim.coverage(for: mixed, increasedContrast: false) > 0.6)
        #expect(StageSceneScrim.coverage(for: [], increasedContrast: false) == ImageFade.stageScrimCoverage(increasedContrast: false))
    }

    @Test("Gemessen wird nur hinter dem Text")
    func onlyTheAreaBehindTheTextCounts() throws {
        // Weiß überall, schwarz links unten hinter dem Text.
        let darkCorner = try Self.image(width: 1_200, height: 800, black: CGRect(x: 0, y: 450, width: 600, height: 350))
        #expect(Self.wide.coverage(for: darkCorner, increasedContrast: false) == StageSceneScrim.minimumCoverage)
        let darkTop = try Self.image(width: 1_200, height: 800, black: CGRect(x: 0, y: 0, width: 1_200, height: 450))
        #expect(Self.wide.coverage(for: darkTop, increasedContrast: false) > 0.6)
    }

    @Test("Der Ausschnitt folgt Füllen und Einpassen")
    func theRegionFollowsTheContentMode() throws {
        // Füllend, doppelt so breites Bild: links und rechts fallen je 600 Punkte weg.
        let filled = try #require(Self.wide.visibleSurfaces(imageSize: CGSize(width: 2_400, height: 800)).first)
        #expect(filled.region == CGRect(x: 632, y: 500, width: 528, height: 230))
        let fitted = StageSceneScrim(
            area: CGSize(width: 400, height: 400), textFrame: CGRect(x: 0, y: 300, width: 400, height: 200), fillsArea: false
        )
        // Eingepasst 200 breit in der Mitte; unter dem Bild wird nicht gemessen.
        #expect(fitted.visibleSurfaces(imageSize: CGSize(width: 200, height: 400)).map(\.region) == [CGRect(x: 0, y: 300, width: 200, height: 100)])
        let below = StageSceneScrim(
            area: CGSize(width: 400, height: 400), textFrame: CGRect(x: 0, y: 400, width: 400, height: 200), fillsArea: false
        )
        #expect(below.visibleSurfaces(imageSize: CGSize(width: 200, height: 400)).isEmpty)
    }

    @Test("Eingepasstes Plakat: Neben ihm zählt nur der sichtbare Streifen der weichen Fassung")
    func theVisibleStripsOfTheBackdropCount() {
        // 300 × 400 in 300 × 600: füllend 450 × 600, je 75 Punkte seitlich abgeschnitten, Maßstab 1,5.
        let tall = StageSceneScrim(
            area: CGSize(width: 300, height: 600), textFrame: CGRect(x: 30, y: 450, width: 240, height: 200),
            fillsArea: false, hasSoftBackdrop: true
        )
        #expect(tall.visibleSurfaces(imageSize: CGSize(width: 300, height: 400)) == [
            .init(region: CGRect(x: 30, y: 350, width: 240, height: 50), dimming: 0),
            .init(region: CGRect(x: 70, y: 500 / 1.5, width: 160, height: 100 / 1.5), dimming: SoftPosterBackdrop.dimming)
        ])
        // 200 × 600 in 400 × 600: füllend 400 × 1.200, oben und unten je 300 abgeschnitten, Maßstab 2.
        let wide = StageSceneScrim(
            area: CGSize(width: 400, height: 600), textFrame: CGRect(x: 20, y: 400, width: 360, height: 100),
            fillsArea: false, hasSoftBackdrop: true
        )
        #expect(wide.visibleSurfaces(imageSize: CGSize(width: 200, height: 600)) == [
            .init(region: CGRect(x: 0, y: 400, width: 200, height: 100), dimming: 0),
            .init(region: CGRect(x: 10, y: 350, width: 40, height: 50), dimming: SoftPosterBackdrop.dimming),
            .init(region: CGRect(x: 150, y: 350, width: 40, height: 50), dimming: SoftPosterBackdrop.dimming)
        ])
    }

    @Test("Randlos: Höchstens ein Zehntel fällt weg, sonst bleibt das Plakat ganz zu sehen")
    func aSlightCropFillsTheArea() {
        let area = CGSize(width: 400, height: 600)
        func fills(_ width: CGFloat, _ height: CGFloat) -> Bool { PosterFit.fills(imageSize: CGSize(width: width, height: height), area: area) }
        #expect(fills(500, 750) && fills(500, 749) && fills(500, 700) && fills(500, 800))
        #expect(!fills(600, 800) && !fills(500, 850) && !fills(1_600, 900))
        // Genau ein Zehntel in beiden Richtungen (Breite bzw. Höhe), dazu knapp darüber.
        #expect(fills(400, 540) && fills(360, 600) && !fills(400, 539) && !fills(359, 600))
        #expect(!fills(0, 600) && !PosterFit.fills(imageSize: area, area: .zero))
        // Duo zugeklappt: Die Höhe begrenzt so stark, dass auch 2:3 eingepasst bleibt.
        // Es zählt die Fläche, nicht das Gerät: Ein 4:5-Plakat passt dort fast und füllt.
        let duo = HomeStageMetrics(arrangement: .poster, windowWidth: 466, visibleHeight: 678)
        let duoArea = CGSize(width: duo.drawnWidth, height: duo.imageHeight)
        #expect(!PosterFit.fills(imageSize: CGSize(width: 500, height: 750), area: duoArea))
        #expect(PosterFit.fills(imageSize: CGSize(width: 600, height: 750), area: duoArea))
    }

    @Test("Ein randlos beschnittenes Plakat wird füllend gemessen, ohne weiche Fassung", arguments: [false, true])
    func aCroppedPosterIsMeasuredAsDrawn(hasSoftBackdrop: Bool) {
        // 420 × 600 in 400 × 600: je 10 Punkte fallen seitlich weg.
        let scrim = StageSceneScrim(
            area: CGSize(width: 400, height: 600), textFrame: CGRect(x: 0, y: 500, width: 400, height: 200),
            fillsArea: false, hasSoftBackdrop: hasSoftBackdrop
        )
        #expect(scrim.visibleSurfaces(imageSize: CGSize(width: 420, height: 600)) == [
            .init(region: CGRect(x: 10, y: 500, width: 400, height: 100), dimming: 0)
        ])
    }

    @Test("Ein schmaler heller Streifen neben dem Plakat hebt den Schatten; ohne weiche Fassung nicht")
    func aBrightStripRaisesTheShadow() throws {
        let area = CGSize(width: 400, height: 600), text = CGRect(x: 80, y: 400, width: 240, height: 100)
        let start = StageSceneScrim(area: area, textFrame: text, fillsArea: false, hasSoftBackdrop: true)
        let detail = StageSceneScrim(area: area, textFrame: text, fillsArea: false)
        // Der linke Streifen (20 Punkte breit) zeigt x 40…50, y 350…400 der Bitmap: über dem scharfen Ausschnitt (ab 400).
        let bright = try Self.image(width: 200, height: 600, white: CGRect(x: 40, y: 345, width: 10, height: 54))
        let dark = try Self.image(width: 200, height: 600, white: .zero)
        #expect(start.coverage(for: dark, increasedContrast: false) == StageSceneScrim.minimumCoverage)
        #expect(start.coverage(for: bright, increasedContrast: false) > 0.4)
        #expect(detail.coverage(for: bright, increasedContrast: false) == StageSceneScrim.minimumCoverage)
    }

    @Test("Nur die Start-Bühne hat hinter dem gemessenen Plakat ihre weiche Fassung")
    func onlyTheStartStageHasASoftBackdrop() throws {
        func start(_ arrangement: HomeStageMetrics.Arrangement, _ window: CGSize) throws -> StageSceneScrim {
            try #require(HomeStageMetrics(arrangement: arrangement, windowWidth: window.width, visibleHeight: window.height).sceneScrim)
        }
        let phone = CGSize(width: 393, height: 769), duo = CGSize(width: 466, height: 678)
        let poster = CGSize(width: 500, height: 750)
        #expect(try start(.poster, phone).hasSoftBackdrop && !start(.scene, phone).hasSoftBackdrop)
        // 2:3 füllt das iPhone: nur das scharfe Plakat. Auf dem Duo begrenzt die Höhe, beide Streifen zählen.
        #expect(try start(.poster, phone).visibleSurfaces(imageSize: poster).count == 1)
        #expect(try start(.poster, duo).visibleSurfaces(imageSize: poster).count == 3)
        let detail = DetailStageMetrics(arrangement: .split, windowWidth: 393, visibleHeight: 790)
        #expect(!detail.sceneScrim(onPoster: true).hasSoftBackdrop && !detail.sceneScrim(onPoster: false).hasSoftBackdrop)
    }

    @Test("Neben dem Text läuft der Schatten aus: bis zur Textkante voll, rechts frei; auf dem iPhone volle Breite")
    func theShadowEndsBesideTheText() throws {
        let stops = Self.wide.sideStops
        let edge = Self.wide.textFrame.maxX / Self.wide.area.width
        #expect(stops.filter { $0.location <= edge + 1e-9 }.allSatisfy { $0.opacity == 1 })
        #expect(stops.last?.opacity == 0)
        #expect(zip(stops.dropFirst(), stops).allSatisfy { $0.opacity <= $1.opacity && $0.location >= $1.location })

        for size in [CGSize(width: 834, height: 1_194), CGSize(width: 1_210, height: 834)] {
            let pad = HomeStageMetrics(arrangement: .scene, windowWidth: size.width, visibleHeight: size.height, topInset: 98)
            #expect(try #require(pad.sceneScrim).fadesSideways, "\(size)")
        }
        let tv = TVHomeStageMetrics(
            arrangement: .scene, screen: CGSize(width: 1_920, height: 1_080), safeTop: 60, safeBottom: 60, contentLeading: 80
        )
        #expect(tv.sceneScrim.fadesSideways)
        for arrangement in [HomeStageMetrics.Arrangement.scene, .poster] {
            let phone = HomeStageMetrics(arrangement: arrangement, windowWidth: 393, visibleHeight: 769, topInset: 59)
            let scrim = try #require(phone.sceneScrim)
            #expect(!scrim.fadesSideways && scrim.sideStops.allSatisfy { $0.opacity == 1 })
        }
    }

    @Test("Das Plakat des iPhones endet auch bei schwachem Schatten ganz im Bühnenboden")
    func thePosterStillEndsInTheFloor() throws {
        let poster = HomeStageMetrics(arrangement: .poster, windowWidth: 393, visibleHeight: 769, topInset: 59)
        let fade = try #require(poster.sceneScrim).fade(coverage: StageSceneScrim.minimumCoverage)
        #expect(fade.coverage(at: 1) == 1)
    }

    @MainActor
    @Test("Der Zwischenspeicher gehört zur Bitmap: ein anderes Bild gleicher Größe wird neu gemessen")
    func theCacheBelongsToTheBitmap() throws {
        let first = try Self.image(width: 40, height: 20, black: CGRect(x: 0, y: 0, width: 40, height: 20))
        let second = try Self.image(width: 40, height: 20, black: .zero)
        let request = StageScrimRequest(scrim: Self.wide, increasedContrast: false)
        StageScrimCoverageCache.store(0.3, for: first, request)
        #expect(StageScrimCoverageCache.coverage(for: first, request) == 0.3)
        #expect(StageScrimCoverageCache.coverage(for: second, request) == nil)
        #expect(StageScrimCoverageCache.coverage(for: first, StageScrimRequest(scrim: Self.wide, increasedContrast: true)) == nil)
        let narrower = StageSceneScrim(area: CGSize(width: 600, height: 800), textFrame: Self.wide.textFrame, fillsArea: true)
        #expect(StageScrimCoverageCache.coverage(for: first, StageScrimRequest(scrim: narrower, increasedContrast: false)) == nil)
    }

    @MainActor
    @Test("Der Zwischenspeicher hält kein Bild am Leben")
    func theCacheHoldsImagesWeakly() throws {
        let request = StageScrimRequest(scrim: Self.wide, increasedContrast: false)
        weak var released: CGImage?
        try autoreleasepool {
            let image = try Self.image(width: 40, height: 20, black: .zero)
            StageScrimCoverageCache.store(0.5, for: image, request)
            released = image
            #expect(StageScrimCoverageCache.coverage(for: image, request) == 0.5)
        }
        #expect(released == nil)
    }

    /// Weißes Bild mit einem schwarzen Rechteck (Ursprung oben links).
    private static func image(width: Int, height: Int, black: CGRect) throws -> CGImage {
        try image(width: width, height: height, ground: 1, rect: black)
    }

    /// Schwarzes Bild mit einem weißen Rechteck.
    private static func image(width: Int, height: Int, white: CGRect) throws -> CGImage {
        try image(width: width, height: height, ground: 0, rect: white)
    }

    private static func image(width: Int, height: Int, ground: CGFloat, rect: CGRect) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: ground, green: ground, blue: ground, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 1 - ground, green: 1 - ground, blue: 1 - ground, alpha: 1))
        context.fill(CGRect(x: rect.minX, y: CGFloat(height) - rect.maxY, width: rect.width, height: rect.height))
        return try #require(context.makeImage())
    }
}

import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// Reine Rechnungen der Start-Bühne auf dem Apple TV (B-898 R4, Plan Fassung 2): Textblock,
/// Knopfreihe, Auslauf-Deckung, Plakatmaß, Rückfallkette, Höhe unabhängig von der Folie.
@Suite("TVHomeStageMetrics — Maße der Start-Bühne (B-898 R4)")
struct TVHomeStageMetricsTests {
    private static let screen = CGSize(width: 1_920, height: 1_080)

    private static func metrics(
        _ arrangement: TVHomeStageMetrics.Arrangement = .scene,
        screen: CGSize = screen, safeTop: CGFloat = 60, safeBottom: CGFloat = 60
    ) -> TVHomeStageMetrics {
        TVHomeStageMetrics(
            arrangement: arrangement, screen: screen, safeTop: safeTop, safeBottom: safeBottom, contentLeading: 80
        )
    }

    @Test("Textblock: sechs Hilfsspalten, bei 1920 pt Breite 860 pt")
    func textBlockWidthIs860() {
        #expect(Self.metrics().textBlockWidth == 860)
        #expect(Self.metrics(.poster).textBlockWidth == 860)
    }

    @Test("Text 376 pt, mit Knopfreihe 464 pt, mit Fußabstand 528 pt")
    func blockHeights() {
        let metrics = Self.metrics()
        #expect(metrics.textContentHeight == 376)
        #expect(metrics.contentHeight == 464)
        #expect(metrics.bottomInset == 64)
        #expect(metrics.textBlockHeight == 528)
        #expect(metrics.textTop == 552)
    }

    @Test("Der Fußabstand ist mindestens der untere Sicherheitsrand und mindestens 64")
    func bottomInsetFollowsTheSafeArea() {
        #expect(Self.metrics(safeBottom: 0).bottomInset == 64)
        #expect(Self.metrics(safeBottom: 60).bottomInset == 64)
        #expect(Self.metrics(safeBottom: 90).bottomInset == 90)
        #expect(Self.metrics(safeBottom: 90).textBlockHeight == 554)
    }

    @Test("Die Unterkante der Knopfreihe liegt mindestens 60 pt über dem Bühnenfuß")
    func buttonRowStaysInTheSafeArea() {
        for height in [CGFloat(1_080), 1_000, 720] {
            let metrics = Self.metrics(screen: CGSize(width: 1_920, height: height))
            #expect(metrics.bottomInset >= 60)
            #expect(metrics.textTop + metrics.contentHeight <= height - 60)
        }
    }

    @Test("Textblock endet bei x = 940 und liegt links vom Plakat")
    func textAndPosterDoNotCollide() {
        let metrics = Self.metrics(.poster)
        #expect(metrics.contentLeading + metrics.textBlockWidth == 940)
        let posterLeft = metrics.screen.width - metrics.posterTrailing - metrics.posterSize.width
        #expect(posterLeft > metrics.contentLeading + metrics.textBlockWidth)
    }

    @Test("Plakat 584 × 876, von 140 bis 64 über dem Fuß, 2:3")
    func posterSize() {
        let metrics = Self.metrics(.poster)
        #expect(metrics.posterSize == CGSize(width: 584, height: 876))
        #expect(metrics.posterTop == 140)
        #expect(metrics.posterTop + metrics.posterSize.height == 1_080 - metrics.bottomInset)
        #expect(metrics.posterSize.height == metrics.posterSize.width * 1.5)
        #expect(metrics.posterTrailing == 80)
    }

    @Test("Eine sehr niedrige Bühne macht das Plakat nie negativ")
    func lowStage() {
        let metrics = Self.metrics(.poster, screen: CGSize(width: 1_920, height: 100))
        #expect(metrics.posterSize.height == 0)
        #expect(metrics.textTop == 0)
    }

    // MARK: Auslauf

    @Test("Deckung an der Text-Oberkante: 76 % dunkel, 85 % hell, 90 % mit „Kontrast erhöhen“")
    func coverageAtTheTextTop() {
        let metrics = Self.metrics()
        let textTop = metrics.textTop / metrics.stageHeight
        let cases: [(scheme: ColorScheme, increased: Bool)] = [(.dark, false), (.light, false), (.dark, true), (.light, true)]
        let minimums = [0.76, 0.85, 0.90, 0.90]
        for (index, (scheme, increased)) in cases.enumerated() {
            let minimum = minimums[index]
            let fade = metrics.fade(scheme: scheme, increasedContrast: increased)
            #expect(abs(fade.coverage(at: textTop) - minimum) < 1e-9, "\(scheme) \(increased)")
            #expect(fade.coverage(at: textTop) >= ImageFade.coverageAtTextTop(scheme: scheme, increasedContrast: increased))
            #expect(fade.coverage(at: 1) == 1)
        }
    }

    @Test("Die Deckung wächst im ganzen Textblock nie rückwärts (Knopfreihe eingeschlossen)")
    func coverageNeverDropsInsideTheBlock() {
        let metrics = Self.metrics()
        let fade = metrics.fade(scheme: .dark, increasedContrast: false)
        let textTop = metrics.textTop / metrics.stageHeight
        var previous = fade.coverage(at: textTop)
        for step in 0...100 {
            let location = textTop + (1 - textTop) * CGFloat(step) / 100
            let value = fade.coverage(at: location)
            #expect(value >= previous - 1e-12)
            previous = value
        }
    }

    @Test("Der Auslauf ist im Szenenbild und im Plakat-Modus derselbe")
    func fadeIsTheSameInBothArrangements() {
        #expect(Self.metrics(.scene).fade(scheme: .light, increasedContrast: false)
            == Self.metrics(.poster).fade(scheme: .light, increasedContrast: false))
    }

    // MARK: Fokusbrücke

    @Test("Die Brücke aus der Tab-Leiste liegt direkt über der Knopfreihe")
    func entryGuideSitsAboveTheButtonRow() {
        let metrics = Self.metrics()
        #expect(metrics.entryGuideBottomInset == metrics.bottomInset + 64)
        // Sie liegt unter der Oberkante des Textblocks (kein Überlapp mit dem Kopf der Bühne).
        #expect(metrics.stageHeight - metrics.entryGuideBottomInset > metrics.textTop)
    }

    // MARK: Bildwahl

    private func item(poster: String? = nil, backdrop: String? = nil) -> CatalogItem {
        CatalogItem(
            title: "Titel", year: "2026", genre: "Drama", kind: .film,
            gradientTop: .gray, gradientBottom: .black,
            posterURLString: poster, backdropURLString: backdrop
        )
    }

    @Test("Szenenbild füllt die Bühne; sonst Plakat scharf in Plakatgröße; sonst kein Bild")
    func sceneFallbackChain() throws {
        let metrics = Self.metrics(.scene)
        let fill = try #require(metrics.imageRequest(for: item(poster: "https://x/p.jpg", backdrop: "https://x/b.jpg")))
        #expect(fill.urlString == "https://x/b.jpg")
        #expect(fill.fillsTarget)
        #expect(fill.size == CGSize(width: 1_920, height: 1_080))
        let fitted = try #require(metrics.imageRequest(for: item(poster: "https://x/p.jpg")))
        #expect(fitted.urlString == "https://x/p.jpg")
        #expect(!fitted.fillsTarget)
        #expect(fitted.size == metrics.posterSize)
        #expect(metrics.imageRequest(for: item()) == nil)
    }

    @Test("Plakat-Modus bestellt nur das Plakat, nie ein Szenenbild")
    func posterArrangementNeverUsesABackdrop() throws {
        let metrics = Self.metrics(.poster)
        let request = try #require(metrics.imageRequest(for: item(poster: "https://x/p.jpg", backdrop: "https://x/b.jpg")))
        #expect(request.urlString == "https://x/p.jpg")
        #expect(request.size == metrics.posterSize)
        #expect(!request.fillsTarget)
        #expect(metrics.imageRequest(for: item(backdrop: "https://x/b.jpg")) == nil)
    }

    @Test("Eine tote Adresse rückt zum nächsten Bild der Kette")
    func deadAddressMovesOn() throws {
        let dead: (String) -> Bool = { $0 == "https://x/b.jpg" }
        let request = try #require(Self.metrics(.scene).imageRequest(
            for: item(poster: "https://x/p.jpg", backdrop: "https://x/b.jpg"), isUnavailable: dead
        ))
        #expect(request.urlString == "https://x/p.jpg")
        #expect(Self.metrics(.poster).imageRequest(for: item(poster: "https://x/b.jpg"), isUnavailable: dead) == nil)
    }

    @Test("Die Bühnenhöhe ändert sich nicht, egal ob Szenenbild, nur Plakat oder kein Bild")
    func heightDoesNotDependOnTheSlide() {
        for arrangement in [TVHomeStageMetrics.Arrangement.scene, .poster] {
            let metrics = Self.metrics(arrangement)
            let heights = [item(backdrop: "https://x/b.jpg"), item(poster: "https://x/p.jpg"), item()].map { slide -> [CGFloat] in
                _ = metrics.imageRequest(for: slide)
                return [metrics.stageHeight, metrics.textBlockHeight, metrics.textTop]
            }
            #expect(Set(heights).count == 1)
        }
    }

    @Test("Zeichnen und Vorwärmen bestellen mit gleichen Eingaben dieselbe Bestellung")
    func renderAndPreheatShareOneRequest() {
        let slide = item(poster: "https://x/p.jpg", backdrop: "https://x/b.jpg")
        let render = Self.metrics(.scene).imageRequest(for: slide)
        let preheat = TVHomeStageMetrics(
            arrangement: .scene, screen: Self.screen, safeTop: 60, safeBottom: 60, contentLeading: 80
        ).imageRequest(for: slide)
        #expect(render == preheat)
    }

    @Test("Ungleiche Ränder 110/60 bei 910 pt: Zeichnen und Vorwärmen bestellen dasselbe — mit Szenenbild und Plakat")
    func unequalSafeInsetsGiveOneRequest() throws {
        let height = TVHomeStageMetrics.stageHeight(viewportHeight: 910, safeTop: 110, safeBottom: 60)
        #expect(height == 1_080)
        let slide = item(poster: "https://x/p.jpg", backdrop: "https://x/b.jpg")
        for arrangement in [TVHomeStageMetrics.Arrangement.scene, .poster] {
            let render = Self.metrics(
                arrangement, screen: CGSize(width: 1_920, height: height), safeTop: 110, safeBottom: 60
            ).imageRequest(for: slide)
            let preheat = TVHomeStageMetrics(
                arrangement: arrangement, screen: CGSize(width: 1_920, height: height),
                safeTop: 110, safeBottom: 60, contentLeading: 80
            ).imageRequest(for: slide)
            #expect(render == preheat)
            // Der alte Fehler: unterer Rand gleich dem oberen ergab 1130 pt hohe Bühne und 830 pt Plakat.
            let wrongHeight = TVHomeStageMetrics.stageHeight(viewportHeight: 910, safeTop: 110, safeBottom: 110)
            let wrong = Self.metrics(
                arrangement, screen: CGSize(width: 1_920, height: wrongHeight), safeTop: 110, safeBottom: 110
            ).imageRequest(for: slide)
            #expect(try #require(render).size != #require(wrong).size)
        }
    }
}

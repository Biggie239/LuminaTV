import SwiftUI
import Testing
@testable import IPTVDesignSystem

@Suite("Filmstreifen — Farben, Schleier und Motive (B-970)")
struct FilmStripPaletteTests {
    @Test("Lese-Schleier deckt mindestens nach der Regel des Bildauslaufs", arguments: [
        (ColorScheme.dark, false), (.dark, true), (.light, false), (.light, true)
    ])
    func scrimMeetsImageFadeRule(scheme: ColorScheme, increased: Bool) {
        let coverage = FilmStripPalette.scrimCoverage(scheme: scheme, increasedContrast: increased)
        #expect(coverage >= ImageFade.coverageAtTextTop(scheme: scheme, increasedContrast: increased))
        #expect(coverage <= 1)
    }

    @Test("Kontrast erhöhen deckt stärker")
    func increasedContrastCoversMore() {
        for scheme in [ColorScheme.dark, .light] {
            #expect(
                FilmStripPalette.scrimCoverage(scheme: scheme, increasedContrast: true)
                    > FilmStripPalette.scrimCoverage(scheme: scheme, increasedContrast: false)
            )
        }
    }

    @Test("Streifen bleiben gedämpft", arguments: [ColorScheme.dark, .light])
    func stripOpacityIsSubdued(scheme: ColorScheme) {
        let opacity = FilmStripPalette.opacity(for: scheme)
        #expect(opacity > 0 && opacity <= 0.4)
    }

    @Test("Plakatfarben laufen zyklisch, auch mit negativem Index")
    func posterColorsCycle() {
        let count = FilmStripPalette.pairCount
        #expect(FilmStripPalette.posterFill(count + 2, for: .dark) == FilmStripPalette.posterFill(2, for: .dark))
        #expect(FilmStripPalette.posterMotif(-1, for: .light) == FilmStripPalette.posterMotif(count - 1, for: .light))
    }

    @Test("Jedes Motiv liegt im Plakat und ist nicht leer", arguments: Array(0..<GenrePosterArt.motifCount))
    func motifInsidePoster(index: Int) {
        let rect = CGRect(x: 10, y: 20, width: 40, height: 60)
        let drawing = GenrePosterArt.drawing(index, in: rect)
        let bounds = drawing.motif.boundingRect
        #expect(!drawing.motif.isEmpty)
        #expect(rect.insetBy(dx: -0.5, dy: -0.5).contains(bounds))
        if !drawing.cutout.isEmpty {
            #expect(bounds.insetBy(dx: -0.5, dy: -0.5).contains(drawing.cutout.boundingRect))
        }
    }

    @Test("Lese-Schleier: Deckung direkt hinter dem Inhalt erfüllt die Regel, außen läuft er aus", arguments: [
        (ColorScheme.dark, false), (.dark, true), (.light, false), (.light, true)
    ])
    func readingScrimCoversContent(scheme: ColorScheme, increased: Bool) {
        let layers = ReadingScrim.layers
        let coverage = FilmStripPalette.scrimCoverage(scheme: scheme, increasedContrast: increased)
        // Hinter dem Inhalt liegen alle Ringe übereinander.
        let combined = 1 - layers.reduce(1.0) { $0 * (1 - coverage * $1.share) }
        #expect(combined >= ImageFade.coverageAtTextTop(scheme: scheme, increasedContrast: increased))
        #expect(layers.first?.share == 1)
        #expect(layers.map(\.outset) == layers.map(\.outset).sorted())
        #expect(layers.map(\.share) == layers.map(\.share).sorted(by: >))
    }

    @Test("Perforation wiederholt sich je Durchlauf ohne Sprung", arguments: [
        CGSize(width: 402, height: 874), CGSize(width: 834, height: 1210), CGSize(width: 1920, height: 1080)
    ])
    func perforationIsPeriodic(size: CGSize) {
        let layout = FilmStripLayout(size: size)
        #expect(abs(layout.holePitch * CGFloat(layout.holesPerLoop) - layout.loopWidth) < 0.001)
        #expect(layout.holePitch >= layout.holeSize)
    }

    @Test("Kacheln hängen nur an Größe, Erscheinungsbild und Skala")
    func tileKeyEquality() {
        let size = CGSize(width: 834, height: 1210)
        let key = FilmStripTileKey(layout: FilmStripLayout(size: size), scheme: .dark, scale: 2)
        #expect(key == FilmStripTileKey(layout: FilmStripLayout(size: size), scheme: .dark, scale: 2))
        #expect(key != FilmStripTileKey(layout: FilmStripLayout(size: size), scheme: .light, scale: 2))
        #expect(key != FilmStripTileKey(layout: FilmStripLayout(size: size), scheme: .dark, scale: 3))
        #expect(key != FilmStripTileKey(layout: FilmStripLayout(size: CGSize(width: 1210, height: 834)), scheme: .dark, scale: 2))
    }

    @Test("Ein Durchlauf überdeckt die geneigte Fläche", arguments: [
        CGSize(width: 402, height: 874), CGSize(width: 1180, height: 820), CGSize(width: 1920, height: 1080)
    ])
    func loopCoversSurface(size: CGSize) {
        let layout = FilmStripLayout(size: size)
        // Drei Durchläufe nebeneinander, um die Mitte zentriert: Auch bei vollem Versatz bleibt eine
        // halbe Durchlaufbreite jenseits jeder Kante.
        #expect(layout.loopWidth / 2 >= size.width / 2)
        #expect(layout.bandHeight > layout.posterHeight)
    }
}

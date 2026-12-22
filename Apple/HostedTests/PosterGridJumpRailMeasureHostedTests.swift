import SwiftUI
import Testing
import IPTVDesignSystem
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-898 R7c, Fassung 2 Punkt 4 (Hosted): **Raster mit sichtbarer und mit unsichtbarer Sprungleiste.**
///
/// Gemessen werden die tatsächlichen Kartenrahmen der echten Raster-Screens (Filme und Serien) — nicht die
/// Kartenrechnung. Voraussetzungen des Aufbaus: Namenssortierung, 260 Einträge (über der Schwelle von 200),
/// zehn Buchstaben, Schriftstufe „Groß“ beziehungsweise eine größere, noch unterstützte Stufe.
///
/// Der Befund 5 aus dem R7-Plan (Karten breiter als ihre Spalten, sobald die Leiste eine Randspur nimmt)
/// zeigte sich nur an den Rahmen: Die Karte hat einen festen Rahmen, die Spalte schrumpfte um die Randspur.
/// Gleiche Kartenbreiten allein beweisen deshalb nichts; geprüft werden Breite, Abstand, beide Ränder und
/// der Vergleich mit dem Aufbau ohne Leiste.
///
/// Zur Tipp-Probe gehört die Geometrie: Die Leiste liegt vollständig in der rechten Randspalte und damit
/// rechts neben der letzten Karte — ein Wisch auf dem letzten Plakat trifft nie einen Buchstaben.
@Suite @MainActor struct PosterGridJumpRailMeasureHostedTests {
    typealias Harness = PosterGridMeasureHarness

    /// Spalten der ersten Zeile; das Raster füllt sie ganz.
    private func firstRow(_ measurement: Harness.Measurement, columns: Int) -> [CGRect] {
        Array(measurement.cards.prefix(columns))
    }

    private func expectGeometry(
        _ row: [CGRect], pixel: CGFloat, width: CGFloat, label: String
    ) {
        let layout = PosterGridLayout(windowWidth: width)
        #expect(row.count == layout.columns, "\(label): \(row.count) statt \(layout.columns) Karten in der ersten Zeile")
        for (column, card) in row.enumerated() {
            let expectedX = layout.edgePadding + CGFloat(column) * (layout.cardSize.width + layout.spacing)
            #expect(abs(card.width - layout.cardSize.width) <= pixel, "\(label), Spalte \(column): Breite \(card.width), Soll \(layout.cardSize.width)")
            #expect(abs(card.minX - expectedX) <= pixel, "\(label), Spalte \(column): links bei \(card.minX), Soll \(expectedX)")
        }
        for (left, right) in zip(row, row.dropFirst()) {
            #expect(abs(right.minX - left.maxX - layout.spacing) <= pixel, "\(label): Kartenabstand \(right.minX - left.maxX), Soll \(layout.spacing)")
        }
        if let last = row.last {
            #expect(abs(last.maxX - (width - layout.edgePadding)) <= pixel, "\(label): letzte Karte endet bei \(last.maxX), Soll \(width - layout.edgePadding)")
        }
    }

    private func expectSameCards(_ with: [CGRect], _ without: [CGRect], pixel: CGFloat, label: String) {
        #expect(with.count == without.count, "\(label): \(with.count) gegen \(without.count) Karten")
        for (index, pair) in zip(with, without).enumerated() {
            #expect(abs(pair.0.minX - pair.1.minX) <= pixel, "\(label), Karte \(index): links \(pair.0.minX) gegen \(pair.1.minX)")
            #expect(abs(pair.0.width - pair.1.width) <= pixel, "\(label), Karte \(index): Breite \(pair.0.width) gegen \(pair.1.width)")
            #expect(abs(pair.0.minY - pair.1.minY) <= pixel, "\(label), Karte \(index): oben \(pair.0.minY) gegen \(pair.1.minY)")
        }
    }

    private func check(
        screen: Harness.Screen, width: CGFloat, textSize: DynamicTypeSize = .large
    ) async throws {
        let label = "\(screen.rawValue), Breite \(width), \(textSize)"
        let with = try await Harness.render(screen, width: width, options: .init(textSize: textSize))
        let without = try await Harness.render(
            screen, width: width, options: .init(channelCount: nil, textSize: textSize)
        )
        let layout = PosterGridLayout(windowWidth: width)

        let rail = try #require(with.frames["jump-rail"], "\(label): Sprungleiste nicht sichtbar")
        #expect(without.frames["jump-rail"] == nil, "\(label): Sprungleiste ohne Zähler sichtbar")

        let rowWith = firstRow(with, columns: layout.columns)
        let rowWithout = firstRow(without, columns: layout.columns)
        expectGeometry(rowWithout, pixel: without.pixel, width: width, label: "\(label) ohne Leiste")
        expectGeometry(rowWith, pixel: with.pixel, width: width, label: "\(label) mit Leiste")
        expectSameCards(with.cards, without.cards, pixel: with.pixel, label: label)

        // Leiste vollständig in der rechten Randspalte, rechts neben jeder Karte (Tipp-Probe).
        let rightmost = with.cards.map(\.maxX).max() ?? 0
        #expect(rail.minX >= rightmost - with.pixel, "\(label): Leiste beginnt bei \(rail.minX), Karten enden bei \(rightmost)")
        #expect(rail.minX >= width - layout.edgePadding - with.pixel, "\(label): Leiste links der Randspalte (\(rail.minX))")
        #expect(rail.maxX <= width + with.pixel, "\(label): Leiste ragt über den Rand (\(rail.maxX))")
    }

    @Test(arguments: [393, 626, 820, 1180] as [CGFloat])
    func moviesKeepTheirCardsWithAVisibleJumpRail(width: CGFloat) async throws {
        try await check(screen: .movies, width: width)
    }

    @Test(arguments: [393, 820] as [CGFloat])
    func seriesKeepTheirCardsWithAVisibleJumpRail(width: CGFloat) async throws {
        try await check(screen: .series, width: width)
    }

    /// Eine größere, noch unterstützte Schriftstufe: Die Leiste bleibt (erst die Bedienungshilfe-Stufen blenden sie aus).
    @Test func aLargerSupportedTextSizeKeepsTheCardsAndTheRail() async throws {
        try await check(screen: .movies, width: 393, textSize: .xxxLarge)
    }
}
#endif

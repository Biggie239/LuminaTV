import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-898 R2, Plan 4.9 Netz 3: Messtests am gerenderten Baustein. Reihe und Poster-Raster werden in
/// festen Fensterbreiten gerendert; die markierten Karten (`designMeasured`) melden ihre Rahmen.
/// Geprüft wird: Karten einer Reihe gleich groß, linke Kante auf der Randlinie, genau n + ½ Karten
/// sichtbar, Abstände aus dem Raster — jeweils mit einer Toleranz von einem Pixel (1 ÷ Bildschirmskala).
///
/// Die Karten tragen keine Bild-Adresse und laden deshalb nichts: Sie zeigen die flache Fläche. Das
/// Ziel misst Geometrie, nicht Bilder.
@Suite @MainActor struct RailAndGridMeasureHostedTests {
    private struct Probe: Identifiable {
        let id: Int
        var item: CatalogItem {
            CatalogItem(
                title: "Titel \(id)", year: "2026", genre: "Drama", kind: .film,
                gradientTop: .gray, gradientBottom: .black
            )
        }
    }

    private final class Sink { var frames: [String: CGRect] = [:] }

    private static let probes = (0..<24).map(Probe.init)

    /// Rendert `content` in einem Fenster fester Größe und liefert alle gemeldeten Rahmen samt der
    /// Pixelgröße (1 ÷ Skalierung) des Fensters.
    private func render<Content: View>(
        width: CGFloat, height: CGFloat = 700, @ViewBuilder _ content: () -> Content
    ) async -> (frames: [String: CGRect], pixel: CGFloat) {
        let sink = Sink()
        let root = content()
            .frame(width: width, height: height, alignment: .topLeading)
            .coordinateSpace(.named(DesignMeasure.space))
            .onPreferenceChange(DesignMeasureKey.self) { sink.frames = $0 }
            .ignoresSafeArea()
        let host = UIHostingController(rootView: root)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: height))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        // Preferences und Lazy-Zellen brauchen einige Layoutläufe, bis sie stehen.
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(40))
            host.view.layoutIfNeeded()
        }
        let scale = max(host.traitCollection.displayScale, 1)
        return (sink.frames, 1 / scale)
    }

    private func cards(_ frames: [String: CGRect], prefix: String) -> [CGRect] {
        frames
            .compactMap { key, frame -> (Int, CGRect)? in
                guard key.hasPrefix(prefix + "."), let index = Int(key.dropFirst(prefix.count + 1)) else { return nil }
                return (index, frame)
            }
            .sorted { $0.0 < $1.0 }
            .map(\.1)
    }

    // MARK: - Reihe

    private struct RailMeasurement {
        let frames: [CGRect]
        /// Gemessener Rahmen des Scrollbereichs der Reihe (`<Kennung>.scroll`).
        let scroll: CGRect?
        let pixel: CGFloat
        let grid: GridMetrics
    }

    private func railFrames(width: CGFloat, kind: RailCardKind) async -> RailMeasurement {
        let grid = GridMetrics(windowWidth: width)
        let result = await render(width: width) {
            ContentRailStrip(
                label: "Reihe", entries: Self.probes, kind: kind, grid: grid,
                item: { $0.item }, measureID: "rail"
            )
        }
        return RailMeasurement(
            frames: cards(result.frames, prefix: "rail.card"), scroll: result.frames["rail.scroll"],
            pixel: result.pixel, grid: grid
        )
    }

    @Test(arguments: [393, 440, 626, 820, 1180] as [CGFloat])
    func posterRailCardsAreEquallySizedAndStartOnTheMargin(width: CGFloat) async {
        let measured = await railFrames(width: width, kind: .poster)
        let (cards, pixel, grid) = (measured.frames, measured.pixel, measured.grid)
        let expected = grid.posterRailCardSize
        #expect(cards.count >= grid.posterRailWholeCards + 1, "Breite \(width): zu wenige Karten gerendert")
        guard let first = cards.first else { return }

        // Linke Kante der ersten Karte liegt auf der Randlinie.
        #expect(abs(first.minX - grid.margin) <= pixel, "Breite \(width): erste Karte bei \(first.minX)")
        // Alle Karten gleich groß und so groß wie die Rechnung (Plakat 2:3, ohne Kartentext).
        for (index, card) in cards.enumerated() {
            #expect(abs(card.width - expected.width) <= pixel, "Breite \(width), Karte \(index): Breite \(card.width)")
            #expect(abs(card.height - expected.height) <= pixel, "Breite \(width), Karte \(index): Höhe \(card.height)")
            #expect(abs(card.minY - first.minY) <= pixel, "Breite \(width), Karte \(index): steht nicht auf einer Linie")
        }
        // Abstand zwischen den Karten ist der Spaltenabstand.
        for (left, right) in zip(cards, cards.dropFirst()) {
            #expect(abs(right.minX - left.maxX - grid.columnGap) <= pixel, "Breite \(width): Kartenabstand")
        }
    }

    /// B-965: Die „Alle anzeigen“-Kachel steht als letzte Karte in der Reihe, im Abstand und in der
    /// Bildgröße der Nachbarkarten. Ohne Übersicht (Trend-Reihen) gibt es keine Kachel.
    @Test(arguments: [RailCardKind.poster, .landscape], [393, 820] as [CGFloat])
    func seeAllTileMatchesTheNeighbourCards(kind: RailCardKind, width: CGFloat) async {
        let grid = GridMetrics(windowWidth: width)
        let entry = Array(Self.probes.prefix(1))
        let result = await render(width: width) {
            ContentRailStrip(
                label: "Filme entdecken", subtitle: "Action", entries: entry, kind: kind, grid: grid,
                item: { $0.item }, onSeeAll: {}, measureID: "rail"
            )
        }
        let expected = kind == .poster ? grid.posterRailCardSize : grid.landscapeRailCardSize
        guard let card = result.frames["rail.card.0"], let tile = result.frames["rail.seeAll"] else {
            Issue.record("Breite \(width): Karte oder Kachel nicht gemessen")
            return
        }
        #expect(abs(tile.width - expected.width) <= result.pixel)
        #expect(abs(tile.height - expected.height) <= result.pixel)
        #expect(abs(tile.minY - card.minY) <= result.pixel)
        #expect(abs(tile.minX - card.maxX - grid.columnGap) <= result.pixel)

        let plain = await render(width: width) {
            ContentRailStrip(
                label: "Trend", entries: entry, kind: kind, grid: grid, item: { $0.item }, measureID: "rail"
            )
        }
        #expect(plain.frames["rail.card.0"] != nil)
        #expect(plain.frames["rail.seeAll"] == nil)
    }

    @Test(arguments: [393, 440, 626, 820, 1180] as [CGFloat])
    func posterRailShowsExactlyNPlusHalfCards(width: CGFloat) async {
        let measured = await railFrames(width: width, kind: .poster)
        let (cards, pixel, grid) = (measured.frames, measured.pixel, measured.grid)
        let n = grid.posterRailWholeCards
        let cardWidth = grid.posterRailCardSize.width
        // Sichtbare Breite aus dem gemessenen Scrollrahmen, nicht aus der Fensterbreite.
        guard let scroll = measured.scroll else {
            Issue.record("Breite \(width): Scrollrahmen der Reihe nicht gemessen")
            return
        }
        // Ganz sichtbar: rechte Kante innerhalb des Scrollrahmens. Genau n davon.
        let whole = cards.filter { $0.maxX <= scroll.maxX + pixel }
        #expect(whole.count == n, "Breite \(width): \(whole.count) ganze Karten statt \(n)")
        // Die nächste Karte ist zur Hälfte sichtbar (± ein Pixel).
        guard let cut = cards.first(where: { $0.maxX > scroll.maxX + pixel }) else {
            Issue.record("Breite \(width): keine angeschnittene Karte")
            return
        }
        let visible = scroll.maxX - cut.minX
        #expect(abs(visible - cardWidth / 2) <= pixel, "Breite \(width): sichtbar \(visible) von \(cardWidth)")
    }

    @Test(arguments: [393, 820, 1180] as [CGFloat])
    func landscapeRailShowsExactlyNPlusHalfCardsOfEqualSize(width: CGFloat) async {
        let measured = await railFrames(width: width, kind: .landscape)
        let (cards, pixel, grid) = (measured.frames, measured.pixel, measured.grid)
        let n = grid.landscapeRailWholeCards
        let size = grid.landscapeRailCardSize
        guard let first = cards.first else {
            Issue.record("Breite \(width): keine Karten")
            return
        }
        guard let scroll = measured.scroll else {
            Issue.record("Breite \(width): Scrollrahmen der Reihe nicht gemessen")
            return
        }
        #expect(abs(first.minX - grid.margin) <= pixel)
        for card in cards {
            #expect(abs(card.width - size.width) <= pixel)
            // Höhe = Bild 16:9 + Kartentext in reservierter Höhe — für alle Karten gleich.
            #expect(abs(card.height - first.height) <= pixel)
            #expect(card.height > size.height)
        }
        #expect(cards.filter { $0.maxX <= scroll.maxX + pixel }.count == n, "Breite \(width)")
        // Die halbe Karte ist Pflicht: Fehlt sie, ist das ein Fehler, kein stilles Bestehen.
        guard let cut = cards.first(where: { $0.maxX > scroll.maxX + pixel }) else {
            Issue.record("Breite \(width): keine angeschnittene Karte gerendert")
            return
        }
        #expect(abs((scroll.maxX - cut.minX) - size.width / 2) <= pixel, "Breite \(width): halbe Karte")
    }

    // MARK: - Poster-Raster

    @Test(arguments: [393, 440, 626, 820, 1180] as [CGFloat])
    func posterGridFillsTheWindowBetweenTheMargins(width: CGFloat) async {
        let layout = CatalogPosterGridLayout.layout(for: width)
        let size = CatalogPosterGridLayout.cardSize(for: width)
        let result = await render(width: width, height: 1_400) {
            ScrollView {
                LazyVGrid(columns: layout.gridItems, spacing: layout.spacing) {
                    ForEach(Self.probes) { probe in
                        ContentPosterCard(item: probe.item, width: size.width, height: size.height, showMeta: true)
                            .designMeasured("grid.card.\(probe.id)")
                    }
                }
                .padding(.horizontal, layout.edgePadding)
            }
        }
        let cards = cards(result.frames, prefix: "grid.card")
        let pixel = result.pixel
        #expect(cards.count >= layout.columns * 2, "Breite \(width): zu wenige Karten")
        guard let first = cards.first else { return }

        // Erste Zeile: so viele Spalten wie berechnet, linke Kante auf der Randlinie, letzte Karte
        // schließt an der rechten Randlinie ab.
        let firstRow = cards.filter { abs($0.minY - first.minY) <= pixel }
        #expect(firstRow.count == layout.columns, "Breite \(width): \(firstRow.count) Spalten")
        #expect(abs(first.minX - layout.edgePadding) <= pixel, "Breite \(width): linke Kante \(first.minX)")
        if let last = firstRow.last {
            #expect(abs(last.maxX - (width - layout.edgePadding)) <= pixel, "Breite \(width): rechte Kante \(last.maxX)")
        }
        // Alle Karten gleich groß, Abstand zwischen den Spalten gleich dem Rasterabstand.
        for card in cards {
            #expect(abs(card.width - size.width) <= pixel, "Breite \(width): Kartenbreite \(card.width)")
            #expect(abs(card.height - first.height) <= pixel, "Breite \(width): Kartenhöhe")
        }
        for (left, right) in zip(firstRow, firstRow.dropFirst()) {
            #expect(abs(right.minX - left.maxX - layout.spacing) <= pixel, "Breite \(width): Spaltenabstand")
        }
    }

    // MARK: - Angereicherter Demo-Zustand (Debug, B-898 R2)

    @Test func enrichedDemoArgumentIsStrict() {
        #expect(EnrichedDemoPreview.isRequested(in: ["-EnrichedDemo", "on"]))
        #expect(!EnrichedDemoPreview.isRequested(in: ["-EnrichedDemo", "ON"]))
        #expect(!EnrichedDemoPreview.isRequested(in: ["-EnrichedDemo"]))
        #expect(!EnrichedDemoPreview.isRequested(in: ["on"]))
        #expect(!EnrichedDemoPreview.isRequested(in: []))
    }

    /// Die Galerie deckt alle Zustände der Querkarten-Bildregel ab: Querbild, nur Plakat, 2,4:1-
    /// Szenenbild, ohne Bild — mit lokal erzeugten Bildern, ohne Netz.
    @Test func enrichedDemoCoversEveryLandscapeImageState() throws {
        let states = EnrichedDemoData.landscapes.map { LandscapeCardImagePlan.first(for: $0.item) }
        #expect(states.map { $0?.mode } == [.fill, .fit, .fill, nil])
        for entry in EnrichedDemoData.landscapes {
            for candidate in LandscapeCardImagePlan.candidates(for: entry.item) {
                let url = try #require(candidate.url)
                #expect(url.isFileURL, "Demo-Bild muss lokal sein: \(url)")
                #expect(FileManager.default.fileExists(atPath: url.path), "Datei fehlt: \(url.lastPathComponent)")
            }
        }
        #expect(EnrichedDemoData.ratedPosters.allSatisfy { !$0.rating.isEmpty })
        #expect(EnrichedDemoData.cast.contains { $0.imageURL != nil } && EnrichedDemoData.cast.contains { $0.imageURL == nil })
    }

    /// Die Galerie rendert die Querkarten mit Querbild, nur Plakat und ohne Bild mit gleichen Maßen.
    @Test func enrichedDemoLandscapeRailRendersEqualCards() async {
        let width: CGFloat = 393
        let grid = GridMetrics(windowWidth: width)
        let result = await render(width: width) {
            ContentRailStrip(
                label: "Querkarten", entries: EnrichedDemoData.landscapes.map(\.item), kind: .landscape,
                grid: grid, item: { $0 },
                caption: { item in EnrichedDemoData.landscapes.first { $0.item.id == item.id }?.caption },
                measureID: "demo"
            )
        }
        let cards = cards(result.frames, prefix: "demo.card")
        #expect(cards.count >= 2)
        guard let first = cards.first else { return }
        for card in cards {
            #expect(abs(card.width - first.width) <= result.pixel)
            #expect(abs(card.height - first.height) <= result.pixel)
        }
    }
}
#endif

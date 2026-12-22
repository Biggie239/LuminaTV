import SwiftUI

/// **Nur DEBUG: reproduzierbarer angereicherter Demo-Zustand** (B-898 R2, Plan R2 und 10.1; Muster
/// `GridOverlayPreview`, `ArtworkPresentationPreview`).
///
/// Startargument `-EnrichedDemo on` legt eine Galerie der Bausteine über die laufende App: Plakate
/// mit Wertung, Querkarten **mit Querbild, mit nur Plakat, mit 2,4:1-Szenenbild und ohne Bild**
/// (samt Fortschritt und Restzeit), Besetzungskreise mit Bild und mit Initialen, Wertungskapseln,
/// Chips und Knöpfe. Die Bilder werden beim ersten Aufruf lokal erzeugt (Dateien im temporären
/// Ordner) — **kein Netz, keine öffentliche Demo-Playlist, keine Produktionsdaten, kein Eingriff in
/// Datenmodell, Sync oder Speicher**. Jeder andere oder fehlende Wert tut nichts. Gelesen wird
/// ausschließlich `ProcessInfo.processInfo.arguments`.
///
/// Der gesamte Block steht nicht im Release-Build: kein Argument-String, kein Code.
public enum EnrichedDemoPreview {
    /// Ob die Galerie in dieser Sitzung verlangt ist; im Release-Build immer `false`.
    public static var isRequested: Bool {
        #if DEBUG
        debugIsRequested
        #else
        false
        #endif
    }

    #if DEBUG
    public static let argument = "-EnrichedDemo"

    private static let debugIsRequested = isRequested(in: ProcessInfo.processInfo.arguments)

    /// Streng validiert: nur `on`, genau so geschrieben, direkt hinter dem Argument.
    public static func isRequested(in arguments: [String]) -> Bool {
        guard let index = arguments.firstIndex(of: argument),
              arguments.indices.contains(index + 1) else { return false }
        return arguments[index + 1] == "on"
    }
    #endif
}

extension View {
    #if os(tvOS)
    /// Legt die Galerie über die Ansicht, wenn `-EnrichedDemo on` gesetzt ist. Im Release-Build
    /// ohne Wirkung.
    @ViewBuilder
    public func enrichedDemoIfRequested() -> some View {
        #if DEBUG
        if EnrichedDemoPreview.isRequested {
            overlay { EnrichedDemoGallery(ratingRows: []) }
        } else {
            self
        }
        #else
        self
        #endif
    }
    #else
    /// Legt die Galerie über die Ansicht, wenn `-EnrichedDemo on` gesetzt ist. Im Release-Build
    /// ohne Wirkung.
    ///
    /// - Parameter ratingRows: Wertungsreihen des Detailkopfs (B-909 PR 3), **von der App mit ihrem echten
    ///   Zusammensetzer gebaut** — damit die Fremdwertungen ohne MDBList-Schlüssel sichtbar sind (rote Tomate,
    ///   Klecks, Wegfall der TMDB-Kapsel, Wort-Rückfall). Der Baustein selbst erfindet nichts.
    @ViewBuilder
    public func enrichedDemoIfRequested(ratingRows: [[DetailRating]] = []) -> some View {
        #if DEBUG
        if EnrichedDemoPreview.isRequested {
            overlay { EnrichedDemoGallery(ratingRows: ratingRows) }
        } else {
            self
        }
        #else
        self
        #endif
    }
    #endif
}

#if DEBUG
import ImageIO
import UniformTypeIdentifiers

/// Die Demo-Daten: Karten mit lokal erzeugten Bildern. Öffentlich nur für die Hosted-Tests.
public enum EnrichedDemoData {
    public struct CastMember: Identifiable, Sendable {
        public let id: Int
        public let name: String
        public let imageURL: URL?
    }

    /// Plakate mit Wertung (Titel, Wertung).
    public static let ratedPosters: [(item: CatalogItem, rating: String)] = [
        (card("Glas und Gezeiten", poster: Images.poster(0)), "7.8"),
        (card("Der letzte Zug", poster: Images.poster(1)), "8.4"),
        (card("Kupferregen", poster: Images.poster(2)), "6.9"),
        (card("Stille Umlaufbahn", poster: Images.poster(3)), "7.1")
    ]

    /// Querkarten in den vier Zuständen der Bildregel (`LandscapeCardImagePlan`).
    public static let landscapes: [(item: CatalogItem, caption: String?)] = [
        (card("Mit Querbild", poster: Images.poster(0), backdrop: Images.scene(), progress: 0.4), "Noch 31 Min"),
        (card("Nur Plakat", poster: Images.poster(1), progress: 0.7), "Noch 12 Min"),
        (card("Kinoformat 2,4:1", poster: Images.poster(2), backdrop: Images.wideScene(), progress: 0.2), "Noch 1 Std. 5 Min"),
        (card("Ohne Bild", progress: 0.9), nil)
    ]

    /// **Weißes Testbild für die Bühne** (Plan 11.1/5.2, ungünstigster Fall im dunklen Modus): ein rein
    /// weißes, lokal erzeugtes Szenenbild mit langem Titel, damit der Textblock im Auslauf an echtem
    /// Kontrast geprüft werden kann.
    public static let whiteStageItem: CatalogItem = card(
        "Ein außergewöhnlich langer Titel, der über zwei Zeilen hinausreicht und gekürzt wird",
        backdrop: Images.whiteScene()
    )

    /// **Kleines Anbieterplakat** für den Detailkopf (B-898 R5a): 300 × 450 px, unter der Grenze von
    /// 400 px Breite (`PosterStageDecision.minimumStagePosterPixelWidth`), ohne Szenenbild.
    public static let smallPosterItem: CatalogItem = card("Kleines Anbieterplakat", poster: Images.smallPoster())

    public static let cast: [CastMember] = [
        CastMember(id: 0, name: "Lina Voss", imageURL: Images.portrait(0)),
        CastMember(id: 1, name: "Tomas Ader", imageURL: Images.portrait(1)),
        CastMember(id: 2, name: "Anna-Lena Brandt", imageURL: nil),
        CastMember(id: 3, name: "Jon", imageURL: nil)
    ]

    private static func card(
        _ title: String, poster: URL? = nil, backdrop: URL? = nil, progress: Double? = nil
    ) -> CatalogItem {
        CatalogItem(
            title: title, year: "2026", genre: "Drama", kind: .film,
            gradientTop: .gray, gradientBottom: .black, watchProgress: progress,
            posterURLString: poster?.absoluteString, posterIsArtwork: poster != nil,
            backdropURLString: backdrop?.absoluteString
        )
    }

    /// Lokal erzeugte Bilder als Dateien (PNG) im temporären Ordner — einmal je Sitzung.
    enum Images {
        static func poster(_ index: Int) -> URL? { make("poster-\(index)", width: 500, height: 750, hue: Double(index) * 0.23 + 0.05) }
        static func smallPoster() -> URL? { make("poster-small", width: 300, height: 450, hue: 0.77) }
        static func scene() -> URL? { make("scene", width: 1280, height: 720, hue: 0.58) }
        static func wideScene() -> URL? { make("scene-wide", width: 1280, height: 536, hue: 0.08) }
        static func whiteScene() -> URL? { make("scene-white", width: 1280, height: 1280, hue: 0, white: true) }
        static func portrait(_ index: Int) -> URL? { make("portrait-\(index)", width: 300, height: 300, hue: Double(index) * 0.3 + 0.35) }

        private static func make(_ name: String, width: Int, height: Int, hue: Double, white: Bool = false) -> URL? {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("enriched-demo", isDirectory: true)
            let url = directory.appendingPathComponent("\(name).png")
            if FileManager.default.fileExists(atPath: url.path) { return url }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let space = CGColorSpaceCreateDeviceRGB()
            guard let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            if white {
                context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                guard let image = context.makeImage(),
                      let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
                else { return nil }
                CGImageDestinationAddImage(destination, image, nil)
                return CGImageDestinationFinalize(destination) ? url : nil
            }
            let top = UIColorComponents.rgb(hue: hue, saturation: 0.45, brightness: 0.85)
            let bottom = UIColorComponents.rgb(hue: hue + 0.05, saturation: 0.7, brightness: 0.25)
            guard let gradient = CGGradient(
                colorsSpace: space, colors: [top, bottom] as CFArray, locations: [0, 1]
            ) else { return nil }
            context.drawLinearGradient(
                gradient, start: CGPoint(x: 0, y: CGFloat(height)), end: .zero, options: []
            )
            guard let image = context.makeImage(),
                  let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
            else { return nil }
            CGImageDestinationAddImage(destination, image, nil)
            return CGImageDestinationFinalize(destination) ? url : nil
        }
    }
}

/// HSB nach RGB für die erzeugten Bilder (ohne UIKit).
private enum UIColorComponents {
    static func rgb(hue: Double, saturation: Double, brightness: Double) -> CGColor {
        let color = Color(hue: hue.truncatingRemainder(dividingBy: 1), saturation: saturation, brightness: brightness)
        return color.resolve(in: EnvironmentValues()).cgColor
    }
}

/// Die Galerie selbst: deckende Fläche über der App, scrollbar, hell/dunkel folgt dem System.
private struct EnrichedDemoGallery: View {
    #if os(tvOS)
    let ratingRows: [[Never]]
    #else
    let ratingRows: [[DetailRating]]
    #endif
    @Environment(\.colorScheme) private var colorScheme
    @State private var width: CGFloat = 0

    var body: some View {
        let grid = GridMetrics(windowWidth: width > 0 ? width : 393, isTV: CardMetrics.isTV)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                #if !os(tvOS)
                whiteStageSamples(grid: grid)
                #endif
                ContentRailStrip(
                    label: "Plakate mit Wertung", entries: EnrichedDemoData.ratedPosters.map(\.item),
                    grid: grid, showsCardText: true,
                    ratingText: { item in EnrichedDemoData.ratedPosters.first { $0.item.id == item.id }?.rating },
                    item: { $0 }, measureID: "demo.poster"
                )
                ContentRailStrip(
                    label: "Querkarten", entries: EnrichedDemoData.landscapes.map(\.item), kind: .landscape,
                    grid: grid, item: { $0 },
                    caption: { item in EnrichedDemoData.landscapes.first { $0.item.id == item.id }?.caption },
                    measureID: "demo.landscape"
                )
                section("Besetzung", grid: grid) {
                    HStack(alignment: .top, spacing: grid.columnGap) {
                        ForEach(EnrichedDemoData.cast) { CastCircle(name: $0.name, imageURL: $0.imageURL) }
                    }
                }
                section("Wertungen, Chips, Knöpfe", grid: grid) {
                    VStack(alignment: .leading, spacing: grid.headerBlocks) {
                        HStack(spacing: grid.chip.gap) {
                            RatingCapsule(value: "7.8", source: "TMDB")
                            RatingCapsule(value: "8.4")
                        }
                        #if !os(tvOS)
                        ForEach(Array(ratingRows.enumerated()), id: \.offset) { _, row in
                            DetailRatingRow(ratings: row, rowHeight: DetailStageMetrics.ratingRowHitHeight)
                        }
                        #endif
                        HStack(spacing: grid.chip.gap) {
                            Button { } label: { Text(verbatim: "Alle") }.buttonStyle(.leinwandChip(isSelected: true))
                            Button { } label: { Text(verbatim: "Drama") }.buttonStyle(.leinwandChip(isSelected: false))
                        }
                        HStack(spacing: grid.buttonGap) {
                            Button { } label: { Text(verbatim: "Abspielen") }.buttonStyle(.leinwandPrimary)
                            Button { } label: { Text(verbatim: "Details") }.buttonStyle(.leinwandSecondary)
                            Button { } label: { Image(systemName: "heart") }.buttonStyle(.leinwandGlassCircle)
                        }
                    }
                }
            }
            .padding(.vertical, grid.verticalMargin)
        }
        .background(DesignTokens.background(for: colorScheme))
        .coordinateSpace(.named(DesignMeasure.space))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    #if !os(tvOS)
    /// Zwei Bühnen-Proben im Szenenbild-Aufbau mit rein weißem Testbild: hell und dunkel. Gekürzte
    /// sichtbare Höhe, damit beide oben auf einen Bildschirm passen.
    private func whiteStageSamples(grid: GridMetrics) -> some View {
        VStack(spacing: 0) {
            ForEach([ColorScheme.light, .dark], id: \.self) { scheme in
                let metrics = HomeStageMetrics(
                    arrangement: .scene, windowWidth: grid.windowWidth, visibleHeight: Spacing.s96 * 4 + Spacing.s16
                )
                HeroBannerView(
                    item: EnrichedDemoData.whiteStageItem, metrics: metrics, showsNewBadge: true,
                    meta: DetailMetaRow.Content(
                        year: 2026, runtimeMinutes: 132, ageRating: "FSK 12", genre: "Drama · Thriller"
                    ),
                    ratings: [DetailRating(id: "rating", value: "7,8")],
                    onTap: {}
                )
                .frame(maxWidth: .infinity)
                .background(DesignTokens.background(for: scheme))
                .environment(\.colorScheme, scheme)
            }
        }
    }
    #endif

    private func section<Content: View>(
        _ title: String, grid: GridMetrics, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: grid.rowTitleToCards) {
            RailTitle(label: title)
            content()
        }
        .padding(.horizontal, grid.margin)
        .padding(.top, grid.rowToNextRowTitle)
    }
}
#endif

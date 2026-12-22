import SwiftUI

/// Bewegter Hintergrund des Import- und Quellenwechsel-Vollbilds (B-970): zwei leicht geneigte
/// Filmstreifen mit flachen Genre-Plakaten, die langsam gegenläufig ziehen.
///
/// Leistung: Je Streifen wird **eine** Kachel (ein Durchlauf) einmal pro Größe, Erscheinungsbild und
/// Anzeigeskala per `ImageRenderer` gerastert und dreimal nebeneinander als fertiges Bild gesetzt; je
/// Bild ändert sich nur der Versatz. Die Zeit tickt höchstens 30-mal pro Sekunde und steht ganz, wenn
/// sich nichts bewegt (angehalten, ausgebremst, App im Hintergrund, „Bewegung reduzieren“). Zeitbasis
/// ist die monotone Systemlaufzeit, damit eine Uhrkorrektur die Streifen nicht springen lässt. Für
/// VoiceOver unsichtbar, nimmt keine Berührungen an. Den Lese-Schleier trägt der Inhalt selbst
/// (`readingScrim()`), damit er ihm überallhin folgt.
public struct FilmStripBackdrop: View {
    /// Was die Arbeit dahinter gerade tut.
    public enum Activity: Equatable, Sendable {
        /// Läuft: volle Fahrt.
        case running
        /// Erfolgreich fertig: weich ausbremsen.
        case finished
        /// Fehler oder angehalten: sofort stehen bleiben.
        case stopped
    }

    let activity: Activity

    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var clock = FilmStripClock()
    @State private var size: CGSize = .zero
    @State private var tiles: FilmStripTiles?

    public init(activity: Activity) {
        self.activity = activity
    }

    private var tileKey: FilmStripTileKey {
        FilmStripTileKey(layout: FilmStripLayout(size: size), scheme: scheme, scale: displayScale)
    }

    public var body: some View {
        ZStack {
            if let tiles, tiles.key.layout.size == size {
                TimelineView(.animation(minimumInterval: Motion.filmStripFrameInterval, paused: clock.phase == .stopped)) { _ in
                    let distance = clock.distance(at: Self.now)
                    ZStack {
                        strip(tiles: tiles, lane: 0, distance: distance)
                        strip(tiles: tiles, lane: 1, distance: distance)
                    }
                }
                .opacity(FilmStripPalette.opacity(for: scheme))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .onChange(of: tileKey, initial: true) { _, key in
            tiles = key.layout.size.width > 0 ? FilmStripTiles(key: key) : nil
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { update(activity: activity, active: scenePhase == .active) }
        .onChange(of: activity) { _, newValue in update(activity: newValue, active: scenePhase == .active) }
        .onChange(of: scenePhase) { _, phase in update(activity: activity, active: phase == .active) }
        .onChange(of: reduceMotion) { update(activity: activity, active: scenePhase == .active) }
        // Nach dem Ausbremsen die Zeit ganz anhalten, damit nichts mehr tickt. Die Prüfung sitzt an der
        // Schreibstelle: nur wenn diese Aufgabe noch gilt und die Uhr in diesem Moment noch bremst.
        .task(id: activity) {
            guard activity == .finished else { return }
            try? await Task.sleep(for: .seconds(Motion.ringClose))
            guard !Task.isCancelled, case .braking = clock.phase else { return }
            clock.stop(at: Self.now)
        }
    }

    /// Monotone Zeitbasis (Systemlaufzeit), unabhängig von Uhrkorrekturen.
    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func strip(tiles: FilmStripTiles, lane: Int, distance: TimeInterval) -> some View {
        let layout = tiles.key.layout
        let loopSeconds = lane == 0 ? Motion.filmStripLoopA : Motion.filmStripLoopB
        let progress = (distance / loopSeconds).truncatingRemainder(dividingBy: 1)
        // Streifen 0 zieht nach links, Streifen 1 nach rechts.
        let shift = (lane == 0 ? -progress : progress - 1) * layout.loopWidth
        return HStack(spacing: 0) {
            if let image = tiles.images[lane] {
                ForEach(0..<3, id: \.self) { _ in image }
            }
        }
        .frame(width: layout.loopWidth * 3, height: layout.bandHeight)
        .offset(x: shift)
        .position(x: layout.size.width / 2, y: layout.size.height * layout.laneCenters[lane])
        .rotationEffect(.degrees(Motion.filmStripTilt))
    }

    private func update(activity: Activity, active: Bool) {
        let now = Self.now
        guard !reduceMotion, active else {
            clock.stop(at: now)
            return
        }
        switch activity {
        case .running: clock.run(at: now)
        case .finished: clock.brake(at: now, duration: Motion.ringClose)
        case .stopped: clock.stop(at: now)
        }
    }
}

/// Eingaben, von denen die gerasterten Kacheln abhängen. Ändert sich keine, wird nichts neu gerastert.
struct FilmStripTileKey: Equatable {
    let layout: FilmStripLayout
    let scheme: ColorScheme
    let scale: CGFloat
}

/// Die zwei gerasterten Kacheln (ein Durchlauf je Streifen).
@MainActor
struct FilmStripTiles {
    let key: FilmStripTileKey
    /// `nil`, wenn das Rastern scheiterte; der Streifen bleibt dann leer statt falsch.
    let images: [Image?]

    init(key: FilmStripTileKey) {
        self.key = key
        images = (0..<2).map { lane in
            let renderer = ImageRenderer(content: FilmStripTile(layout: key.layout, motifOffset: lane * 3, scheme: key.scheme))
            renderer.scale = key.scale
            return renderer.cgImage.map { Image(decorative: $0, scale: key.scale) }
        }
    }
}

/// Maße der Streifen für eine Flächengröße.
struct FilmStripLayout: Equatable {
    let size: CGSize
    let posterWidth: CGFloat
    let posterHeight: CGFloat
    let gap: CGFloat
    let bandInset: CGFloat
    let postersPerLoop: Int
    let laneCenters: [CGFloat]

    init(size: CGSize) {
        self.size = size
        // Plakatbreite folgt der kürzeren Seite: iPhone rund 44, Apple TV rund 96.
        posterWidth = max(36, min(size.width, size.height) * 0.11) // raster-ausnahme: Illustration
        posterHeight = posterWidth / GenrePosterArt.aspectRatio
        gap = posterWidth * 0.18
        bandInset = posterWidth * 0.24
        // Ein Durchlauf muss die geneigte Fläche überdecken.
        let visible = size.width * 1.25 + size.height * 0.2
        postersPerLoop = max(4, Int((visible / (posterWidth + gap)).rounded(.up)))
        laneCenters = size.width > size.height ? [0.14, 0.86] : [0.15, 0.86]
    }

    var loopWidth: CGFloat { CGFloat(postersPerLoop) * (posterWidth + gap) }
    var bandHeight: CGFloat { posterHeight + 2 * bandInset }
    /// Kantenlänge eines Perforationslochs.
    var holeSize: CGFloat { bandInset * 0.42 }
    /// Ganzzahlige Lochzahl je Durchlauf, damit die Perforation am Kachelübergang nicht springt.
    var holesPerLoop: Int { max(1, Int((loopWidth / (holeSize * 2)).rounded())) }
    var holePitch: CGFloat { loopWidth / CGFloat(holesPerLoop) }
}

/// Eine Kachel: genau ein Durchlauf eines Streifens. Wird nur zum Rastern gezeichnet.
struct FilmStripTile: View {
    let layout: FilmStripLayout
    let motifOffset: Int
    let scheme: ColorScheme

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(FilmStripPalette.band(for: scheme)))
            drawPerforation(in: &context)
            let step = layout.posterWidth + layout.gap
            for slot in 0..<layout.postersPerLoop {
                let index = slot + motifOffset
                let rect = CGRect(
                    x: CGFloat(slot) * step + layout.gap / 2, y: layout.bandInset,
                    width: layout.posterWidth, height: layout.posterHeight
                )
                let fill = FilmStripPalette.posterFill(index, for: scheme)
                context.fill(Path(roundedRect: rect, cornerRadius: layout.posterWidth * 0.08), with: .color(fill))
                let art = GenrePosterArt.drawing(index * 5 + 1, in: rect)
                context.fill(art.motif, with: .color(FilmStripPalette.posterMotif(index, for: scheme)))
                context.fill(art.cutout, with: .color(fill))
            }
        }
        .frame(width: layout.loopWidth, height: layout.bandHeight)
        .environment(\.colorScheme, scheme)
    }

    private func drawPerforation(in context: inout GraphicsContext) {
        let hole = layout.holeSize
        let topY = (layout.bandInset - hole) / 2
        let bottomY = layout.bandHeight - layout.bandInset + topY
        let corner = CGSize(width: hole * 0.2, height: hole * 0.2)
        var path = Path()
        for index in 0..<layout.holesPerLoop {
            let x = (CGFloat(index) + 0.5) * layout.holePitch - hole / 2
            path.addRoundedRect(in: CGRect(x: x, y: topY, width: hole, height: hole), cornerSize: corner)
            path.addRoundedRect(in: CGRect(x: x, y: bottomY, width: hole, height: hole), cornerSize: corner)
        }
        context.fill(path, with: .color(FilmStripPalette.perforation(for: scheme)))
    }
}

// MARK: - Lese-Schleier

/// Lese-Schleier hinter einer Inhaltsgruppe (B-970): Bodenfarbe in der Deckung von
/// `FilmStripPalette.scrimCoverage` unmittelbar hinter dem Inhalt, nach außen in zwei flachen Stufen
/// auslaufend. Er hängt am Inhalt und folgt ihm deshalb bei großer Schrift, beim Scrollen und in
/// jeder Anordnung.
public struct ReadingScrim: ViewModifier {
    /// Ein Schleierring: Abstand nach außen und Anteil der vollen Deckung.
    public struct Layer: Equatable, Sendable {
        public let outset: CGFloat
        public let share: Double
    }

    /// Innen volle Deckung, außen zwei auslaufende Ringe.
    public static let layers: [Layer] = [
        Layer(outset: Spacing.s8, share: 1),
        Layer(outset: Spacing.s16, share: 0.6),
        Layer(outset: Spacing.s32, share: 0.3)
    ]

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    public func body(content: Content) -> some View {
        let coverage = FilmStripPalette.scrimCoverage(scheme: scheme, increasedContrast: contrast == .increased)
        let ground = DesignTokens.background(for: scheme)
        return content.background {
            ZStack {
                ForEach(Self.layers.reversed(), id: \.outset) { layer in
                    RoundedRectangle(cornerRadius: Radius.current.surface + layer.outset, style: .continuous)
                        .fill(ground.opacity(coverage * layer.share))
                        .padding(-layer.outset)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

extension View {
    /// Legt den Lese-Schleier der Filmstreifen-Flächen hinter diese Inhaltsgruppe.
    public func readingScrim() -> some View {
        modifier(ReadingScrim())
    }
}

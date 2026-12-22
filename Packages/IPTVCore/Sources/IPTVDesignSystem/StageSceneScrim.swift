import CoreGraphics
import SwiftUI

/// **Schatten hinter dem Text der Kinobühne, nur so stark wie nötig** (Nutzerentscheid 2026-12-21, ersetzt den festen
/// Schleier über die ganze Breite): Gemessen wird, wie hell das Bild hinter dem Infoblock ist; abgedunkelt wird nur so
/// weit, dass heller Text dort den Zielkontrast hält. Steht der Text nur links (iPad, Apple TV), läuft der Schatten nach
/// rechts aus und lässt das Bild dort frei. Reine Rechnung; gezeichnet wird in `StageSceneScrimLayer`.
public struct StageSceneScrim: Hashable, Sendable {
    /// Fläche, in der das Bild steht (in pt).
    public let area: CGSize
    /// Fläche des Textes darin; hier wird gemessen.
    public let textFrame: CGRect
    /// Füllt das Bild die Fläche immer (Szenenbild)? Ein Plakat füllt sie nur bei passendem Format (`PosterFit`).
    public let fillsArea: Bool
    /// Liegt hinter dem eingepassten Plakat seine weiche Fassung (`SoftPosterBackdrop`)? Sonst steht dort dunkler Boden.
    public let hasSoftBackdrop: Bool

    /// Schmalste Deckung: Auch auf einem dunklen Bild setzt sich der Text leicht ab.
    static let minimumCoverage = 0.2
    /// Anteil der Restdeckung, um den der Schatten von der Textoberkante bis zum Fuß dichter wird.
    static let footDeepening = 0.45
    /// Nimmt der Text mehr als diesen Anteil der Breite ein, bleibt der Schatten in voller Breite (iPhone).
    static let sideFadeLimit: CGFloat = 0.75 // raster-ausnahme: Anteil der Breite, keine Maßzahl
    /// Weg des seitlichen Auslaufs, Anteil der Breite.
    static let sideFadeShare: CGFloat = 0.43 // raster-ausnahme: Anteil der Breite, keine Maßzahl
    /// Weg über der Textoberkante, wenn der Schatten seitlich ausläuft: länger und weicher als auf dem iPhone.
    static let wideRunUp: CGFloat = Spacing.s96 * 3 + Spacing.s48
    /// Raster der Messung.
    static let sampleColumns = 32
    static let sampleRows = 16
    /// Gemessen wird an den hellsten Stellen; das oberste Zwanzigstel darf darüber liegen (dort trägt der Lichthof).
    static let brightShare = 0.95

    public init(area: CGSize, textFrame: CGRect, fillsArea: Bool, hasSoftBackdrop: Bool = false) {
        self.area = area
        self.textFrame = textFrame
        self.fillsArea = fillsArea
        self.hasSoftBackdrop = hasSoftBackdrop
    }

    // MARK: - Form

    /// Läuft der Schatten neben dem Text aus?
    public var fadesSideways: Bool { area.width > 0 && textFrame.maxX <= area.width * Self.sideFadeLimit }

    /// Verlauf von oben nach unten: an der Textoberkante `coverage`, zum Fuß dichter. Ein eingepasstes Plakat endet über
    /// dem Fuß der Bühne und läuft deshalb ganz in den Boden.
    public func fade(coverage: Double) -> ImageFade {
        ImageFade(
            imageHeight: area.height, scrimTextTop: textFrame.minY,
            runUp: fadesSideways ? Self.wideRunUp : HomeStageMetrics.scrimRunUp, coverage: coverage,
            bottomCoverage: fillsArea ? coverage + (1 - coverage) * Self.footDeepening : ImageFade.coverageAtBottom
        )
    }

    /// Seitlicher Verlauf (1 = voller Schatten): bis zur rechten Textkante voll, dahinter als S-Kurve auf null.
    public var sideStops: [ImageFade.Stop] {
        guard fadesSideways else { return [ImageFade.Stop(location: 0, opacity: 1), ImageFade.Stop(location: 1, opacity: 1)] }
        let end = min(textFrame.maxX + area.width * Self.sideFadeShare, area.width)
        return [ImageFade.Stop(location: 0, opacity: 1)]
            + ImageFade.easedStops(from: textFrame.maxX, to: end, low: 1, high: 0, height: area.width)
    }

    // MARK: - Messung

    /// Ein sichtbares Stück Bild hinter dem Text: Ausschnitt der Bitmap in Pixeln und wie stark es schon abgedunkelt ist.
    struct Surface: Equatable {
        let region: CGRect
        let dimming: Double
    }

    /// Wo das Bild in der Fläche steht: mittig, eingepasst oder füllend (dann ragt es über).
    private func drawnRect(imageSize: CGSize, filling: Bool) -> CGRect? {
        guard imageSize.width > 0, imageSize.height > 0, area.width > 0, area.height > 0 else { return nil }
        let widthScale = area.width / imageSize.width, heightScale = area.height / imageSize.height
        let scale = filling ? max(widthScale, heightScale) : min(widthScale, heightScale)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(x: (area.width - size.width) / 2, y: (area.height - size.height) / 2, width: size.width, height: size.height)
    }

    /// Alles, was hinter dem Text von der Bitmap **zu sehen** ist, sonst nichts: das scharfe Bild und, wo der Text über ein
    /// eingepasstes Plakat hinausragt, die Streifen seiner weichen Fassung. Jeder Streifen zählt für sich, damit ein
    /// schmaler heller nicht in einer großen dunklen Fläche untergeht. Leer, wenn der Text neben dem Bild steht.
    func visibleSurfaces(imageSize: CGSize) -> [Surface] {
        let fills = fillsArea || PosterFit.fills(imageSize: imageSize, area: area)
        guard let shown = drawnRect(imageSize: imageSize, filling: fills) else { return [] }
        let text = textFrame.intersection(CGRect(origin: .zero, size: area))
        guard !text.isNull else { return [] }

        func surface(_ rect: CGRect, of drawn: CGRect, dimming: Double) -> Surface? {
            let part = rect.intersection(drawn)
            guard !part.isNull, part.width >= 1, part.height >= 1 else { return nil }
            let scale = drawn.width / imageSize.width
            return Surface(region: CGRect(
                x: (part.minX - drawn.minX) / scale, y: (part.minY - drawn.minY) / scale,
                width: part.width / scale, height: part.height / scale
            ), dimming: dimming)
        }

        let sharp = surface(text, of: shown, dimming: 0).map { [$0] } ?? []
        guard hasSoftBackdrop, !fills, let backdrop = drawnRect(imageSize: imageSize, filling: true) else { return sharp }
        let beside = [
            CGRect(x: 0, y: 0, width: shown.minX, height: area.height),
            CGRect(x: shown.maxX, y: 0, width: max(area.width - shown.maxX, 0), height: area.height),
            CGRect(x: 0, y: 0, width: area.width, height: shown.minY),
            CGRect(x: 0, y: shown.maxY, width: area.width, height: max(area.height - shown.maxY, 0))
        ]
        return sharp + beside.compactMap { surface(text.intersection($0), of: backdrop, dimming: SoftPosterBackdrop.dimming) }
    }

    /// Nötige Deckung für dieses Bild: Die hellste sichtbare Fläche entscheidet; ohne messbare Fläche die volle.
    func coverage(for bitmap: CGImage, increasedContrast: Bool) -> Double {
        let full = ImageFade.stageScrimCoverage(increasedContrast: increasedContrast)
        return visibleSurfaces(imageSize: CGSize(width: bitmap.width, height: bitmap.height)).map { surface in
            guard let pixels = Self.samples(of: bitmap, region: surface.region) else { return full }
            return Self.coverage(
                for: pixels.map { Self.covered($0, by: surface.dimming) }, increasedContrast: increasedContrast
            )
        }.max() ?? full
    }

    /// Kleinste Deckung (in Hundertsteln), mit der heller Text auf den hellen Stellen von `pixels` den Zielkontrast hält.
    static func coverage(for pixels: [[Double]], increasedContrast: Bool) -> Double {
        let full = ImageFade.stageScrimCoverage(increasedContrast: increasedContrast)
        guard !pixels.isEmpty else { return full }
        let sorted = pixels.map { (luminance: luminance($0), pixel: $0) }.sorted { $0.luminance < $1.luminance }
        let bright = sorted[min(Int(Double(sorted.count) * brightShare), sorted.count - 1)].pixel
        let target = targetContrast(increasedContrast: increasedContrast)
        for step in Int(minimumCoverage * 100)...Int((full * 100).rounded()) {
            let coverage = Double(step) / 100
            if contrast(onPixel: bright, coverage: coverage) >= target { return coverage }
        }
        return full
    }

    /// Zielkontrast hinter dem Text: über der Leseregel (4,5:1), mit „Kontrast erhöhen“ deutlich mehr.
    static func targetContrast(increasedContrast: Bool) -> Double { increasedContrast ? 9 : 5.5 }

    /// Kontrast des hellen Bühnentextes auf einem Bildpunkt unter `coverage` Bühnenboden.
    static func contrast(onPixel pixel: [Double], coverage: Double) -> Double {
        (luminance(text) + 0.05) / (luminance(covered(pixel, by: coverage)) + 0.05)
    }

    /// Ein Bildpunkt unter `coverage` Bühnenboden.
    private static func covered(_ pixel: [Double], by coverage: Double) -> [Double] {
        zip(pixel, floor).map { $0 * (1 - coverage) + $1 * coverage }
    }

    static let floor = channels(DesignTokens.background(for: HomeStageMetrics.stageScheme))
    static let text = channels(DesignTokens.primaryText(for: HomeStageMetrics.stageScheme))

    private static func channels(_ color: Color) -> [Double] {
        var environment = EnvironmentValues()
        environment.colorScheme = HomeStageMetrics.stageScheme
        let resolved = color.resolve(in: environment)
        return [Double(resolved.red), Double(resolved.green), Double(resolved.blue)]
    }

    private static func luminance(_ rgb: [Double]) -> Double {
        let linear = rgb.map { $0 <= 0.03928 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }

    /// Der Ausschnitt, verkleinert auf das Messraster; Kanäle 0…1.
    private static func samples(of bitmap: CGImage, region: CGRect) -> [[Double]]? {
        guard let crop = bitmap.cropping(to: region.integral) else { return nil }
        var bytes = [UInt8](repeating: 0, count: sampleColumns * sampleRows * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: sampleColumns, height: sampleRows, bitsPerComponent: 8,
                bytesPerRow: sampleColumns * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(crop, in: CGRect(x: 0, y: 0, width: sampleColumns, height: sampleRows))
            return true
        }
        guard drawn else { return nil }
        return stride(from: 0, to: bytes.count, by: 4).map { base in
            (0..<3).map { Double(bytes[base + $0]) / 255 }
        }
    }
}

/// Gemessene Deckungen der zuletzt gezeigten Bühnenbilder: Eine wiederkehrende Folie steht sofort richtig da. Der Wert
/// gehört zur **Bitmap**, nicht zur Adresse: Ein neu geladenes Bild wird neu gemessen, auch unter derselben Adresse. Die
/// Bitmap wird nur schwach gehalten; der Bildspeicher entscheidet allein, wie lange sie lebt.
@MainActor
enum StageScrimCoverageCache {
    private struct Key: Hashable {
        let bitmap: ObjectIdentifier
        let request: StageScrimRequest
    }

    private struct Entry {
        weak var bitmap: CGImage?
        let coverage: Double
    }

    static let limit = 64
    private static var entries: [Key: Entry] = [:]

    static func coverage(for bitmap: CGImage, _ request: StageScrimRequest) -> Double? {
        // Eine freigegebene Bitmap kann ihre Kennung an eine neue vererben; dann ist der schwache Verweis leer.
        guard let entry = entries[Key(bitmap: ObjectIdentifier(bitmap), request: request)], entry.bitmap === bitmap else { return nil }
        return entry.coverage
    }

    static func store(_ coverage: Double, for bitmap: CGImage, _ request: StageScrimRequest) {
        if entries.count >= limit { entries.removeAll() }
        entries[Key(bitmap: ObjectIdentifier(bitmap), request: request)] = Entry(bitmap: bitmap, coverage: coverage)
    }
}

/// Was gemessen wird: Lage des Textes im Bild und verlangter Kontrast.
struct StageScrimRequest: Hashable, Sendable {
    let scrim: StageSceneScrim
    let increasedContrast: Bool
}

/// Zeichnet den Schatten über **sein** Bild. Bis zur Messung gilt die volle Deckung (immer lesbar), danach blendet er auf
/// das Nötige zurück. Er gehört in den Bildinhalt: Beim Folienwechsel verschwindet er mit seinem Bild, eine Messung kann
/// nie an einem anderen landen.
public struct StageSceneScrimLayer: View {
    let scrim: StageSceneScrim
    let bitmap: CGImage

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var measured: Measurement?

    /// Ergebnis samt der Bitmap, für die es gilt. Sie wird festgehalten, damit ihre Kennung nicht neu vergeben wird.
    private struct Measurement {
        let bitmap: CGImage
        let request: StageScrimRequest
        let coverage: Double
    }

    private struct TaskIdentity: Equatable {
        let bitmap: ObjectIdentifier
        let request: StageScrimRequest
    }

    public init(scrim: StageSceneScrim, bitmap: CGImage) {
        self.scrim = scrim
        self.bitmap = bitmap
    }

    private var request: StageScrimRequest { StageScrimRequest(scrim: scrim, increasedContrast: contrast == .increased) }

    private var coverage: Double {
        if let measured, measured.bitmap === bitmap, measured.request == request { return measured.coverage }
        return StageScrimCoverageCache.coverage(for: bitmap, request)
            ?? ImageFade.stageScrimCoverage(increasedContrast: request.increasedContrast)
    }

    public var body: some View {
        Rectangle()
            .fill(scrim.fade(coverage: coverage).gradient(color: DesignTokens.background(for: HomeStageMetrics.stageScheme)))
            .mask {
                LinearGradient(
                    stops: scrim.sideStops.map { Gradient.Stop(color: .black.opacity($0.opacity), location: $0.location) },
                    startPoint: .leading, endPoint: .trailing
                )
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: TaskIdentity(bitmap: ObjectIdentifier(bitmap), request: request)) { await measure(bitmap, request) }
    }

    private func measure(_ bitmap: CGImage, _ request: StageScrimRequest) async {
        // Auch einen Treffer festhalten: Der Zwischenspeicher kann später geleert werden, dieses Bild bleibt dann richtig.
        if let known = StageScrimCoverageCache.coverage(for: bitmap, request) {
            measured = Measurement(bitmap: bitmap, request: request, coverage: known)
            return
        }
        // Das Verkleinern läuft abseits des Hauptakteurs.
        let value = await Task.detached(priority: .userInitiated) {
            request.scrim.coverage(for: bitmap, increasedContrast: request.increasedContrast)
        }.value
        guard !Task.isCancelled else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
            measured = Measurement(bitmap: bitmap, request: request, coverage: value)
        }
        StageScrimCoverageCache.store(value, for: bitmap, request)
    }
}

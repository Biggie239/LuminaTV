import SwiftUI

/// **Weicher Hintergrund hinter einem eingepassten Plakat — ohne Live-Unschärfe** (Plan 9). Aus der
/// bereits dekodierten Bitmap entsteht einmal eine winzige Fassung (rund 48 px breit), die mit
/// Interpolation über die Bühne hochskaliert und über Tokens abgedunkelt wird. Kein zweiter
/// Bildabruf, kein Weichzeichner im Scroll-Inhalt.
///
/// Seit B-898 R4 öffentlich und für alle Plattformen: iPhone und iPad stellen es hinter das
/// eingepasste Plakat der Bühne, die Apple TV hinter das Plakat der Start-Bühne.
public struct SoftPosterBackdrop: View {
    /// Breite der winzigen Fassung in Pixeln.
    static let tinyWidth = Spacing.s48
    /// Abdunklung der weichen Fassung; die Schattenmessung rechnet damit (`StageSceneScrim`).
    nonisolated static let dimming = 0.4

    let bitmap: CGImage
    /// Identität des Bildes (die Adresse). Die kleine Fassung hängt daran **und** an den Maßen: Zwei
    /// gleich große Plakate nacheinander (derselbe Bildauftrag, andere Adresse) bekommen so je ihre
    /// eigene Fassung statt der des vorigen (B-898 R5a, Fassung 2 Punkt 9).
    let identity: AnyHashable?
    @Environment(\.colorScheme) private var colorScheme
    @State private var tiny: CGImage?

    private struct Source: Hashable {
        let width: Int
        let height: Int
        let identity: AnyHashable?
    }

    public init(bitmap: CGImage, identity: AnyHashable? = nil) {
        self.bitmap = bitmap
        self.identity = identity
    }

    public var body: some View {
        ZStack {
            DesignTokens.surface2(for: colorScheme)
            if let tiny {
                // Der Überstand des Füllens ändert die Größe nicht: `Color.clear` gibt sie vor.
                Color.clear.overlay {
                    Image(decorative: tiny, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                }
                .clipped()
            }
            // Abdunklung über das Token des dunklen Bodens, damit das Plakat davor trägt.
            DesignTokens.background(for: .dark).opacity(Self.dimming)
        }
        .task(id: Source(width: bitmap.width, height: bitmap.height, identity: identity)) {
            // Ein anderes Bild (Identität oder Maße) verwirft die alte Fassung: nie die Farben des
            // vorigen Plakats unter dem neuen.
            tiny = nil
            // Das Zeichnen läuft abseits des Hauptakteurs; das Ergebnis ist dasselbe.
            let source = bitmap
            let width = Int(Self.tinyWidth)
            tiny = await Task.detached(priority: .utility) {
                Self.tinyVersion(of: source, width: width)
            }.value
        }
    }

    /// Zeichnet die Bitmap einmal in `width` Pixel Breite (Seitenverhältnis bleibt).
    nonisolated static func tinyVersion(of bitmap: CGImage, width: Int) -> CGImage? {
        guard bitmap.width > 0, bitmap.height > 0, width > 0 else { return nil }
        let height = max(1, Int((Double(width) * Double(bitmap.height) / Double(bitmap.width)).rounded()))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(bitmap, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

import CoreGraphics
import Foundation

/// **Welches Bild eine Querkarte zeigt — eine Regel für Rendern und Vorwärmen** (B-898 R2).
/// Reihenfolge der Kandidaten:
///
/// 1. **Szenenbild** (`backdropURLString`, dann das Anbieter-Querbild): füllt die Karte.
/// 2. **Plakat** (`posterURLString`): **eingepasst** und mittig auf der flachen Fläche 2, nie
///    beschnitten (Plan 4.7).
/// 3. Keiner: Titelfläche.
///
/// **Warum nicht `CatalogItem.heroImageURLString`:** Es liefert bei fehlendem Querbild schon das
/// Plakat, und das füllte die breite Karte dann beschnitten. Hier stehen Szenenbild und Plakat
/// getrennt, damit der Modus (füllen oder einpassen) zum Bild passt. Meldet der Bildlader eine
/// Adresse als endgültig tot (`isUnavailable`), rückt der nächste Kandidat nach.
///
/// Der Plan liefert zusätzlich die **Zielgröße und den Modus** des Ladeauftrags. Das Vorwärmen
/// (Quellenwechsel) bestellt exakt dasselbe wie die Karte beim Zeichnen — sonst reicht ein
/// vorgewärmter Eintrag für die Fläche nicht, und die Karte dekodiert erneut: Ein 2,4:1-Quellbild
/// in einer 491 × 276 großen Karte braucht gefüllt rund 662 × 276 Pixel, nicht 491 × 205.
public enum LandscapeCardImagePlan {
    /// Nur ein endgültiger Fehler (Bytes kamen an, dekodieren nicht) schließt eine Adresse für
    /// diese Karte aus. Ein vorübergehender (offline, Frist abgelaufen) sagt nichts über die Adresse
    /// und bleibt über den Wiederholungsweg des Bildladers erreichbar.
    public static func excludes(after kind: PosterFailureKind) -> Bool {
        kind == .definitive
    }

    public enum Mode: Equatable, Sendable {
        /// Füllt die ganze Fläche, der Überstand wird beschnitten (Szenenbild).
        case fill
        /// Passt ein, nichts wird beschnitten (Plakat).
        case fit
    }

    public struct Candidate: Equatable, Sendable {
        public let urlString: String
        public let mode: Mode

        public var url: URL? { URL(string: urlString) }
        public var fillsTarget: Bool { mode == .fill }

        /// Zielgröße in Punkten, mit der der Ladeauftrag geplant und das Bild gezeichnet wird:
        /// die ganze Karte beim Füllen, die Plakatfläche (2:3 in Kartenhöhe) beim Einpassen.
        public func targetSize(cardWidth: CGFloat, cardHeight: CGFloat) -> CGSize {
            switch mode {
            case .fill: CGSize(width: cardWidth, height: cardHeight)
            case .fit: CGSize(width: cardHeight * 2 / 3, height: cardHeight)
            }
        }
    }

    /// Alle brauchbaren Kandidaten in Reihenfolge; als tot gemeldete Adressen fallen aus.
    public static func candidates(
        for item: CatalogItem,
        isUnavailable: (String) -> Bool = { _ in false }
    ) -> [Candidate] {
        var result: [Candidate] = []
        for scene in [item.backdropURLString, item.providerBackdropURLString] {
            guard let value = DisplayArtworkPriority.usable(scene), !isUnavailable(value),
                  !result.contains(where: { $0.urlString == value }) else { continue }
            result.append(Candidate(urlString: value, mode: .fill))
        }
        if let poster = DisplayArtworkPriority.usable(item.posterURLString), !isUnavailable(poster) {
            result.append(Candidate(urlString: poster, mode: .fit))
        }
        return result
    }

    /// Der erste Kandidat — das, was Karte und Vorwärmen anfordern.
    public static func first(
        for item: CatalogItem,
        isUnavailable: (String) -> Bool = { _ in false }
    ) -> Candidate? {
        candidates(for: item, isUnavailable: isUnavailable).first
    }
}

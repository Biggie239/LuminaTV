import SwiftUI

/// **Höhen der Startseiten-Bühne: Bild oben, Beschriftung darunter** (B-839, Nutzerentscheid
/// 2026-10-28).
///
/// Titel, NEU-Markierung und Meta-Zeile stehen nicht mehr auf dem Szenenbild, sondern darunter auf
/// der App-Fläche. Das Bild wird dadurch nicht mehr abgedunkelt; es braucht weder Schleier noch
/// Schatten.
///
/// Die Rechnung liegt als reine Funktion hier und nicht in den Ansichten, weil die Bühne eine
/// strukturelle Garantie trägt (B-427): **Ihre Höhe darf sich beim Folienwechsel nie ändern** —
/// weder mit noch ohne NEU-Markierung, noch mit oder ohne Meta-Zeile. Die Beschriftungshöhe hängt
/// deshalb ausschließlich von der Plattform-Form und der Dynamic-Type-Größe ab, nie vom Inhalt.
public struct HeroStageLayout: Equatable, Sendable {
    /// Wo die Bühne läuft. iPhone und iPad unterscheiden sich in Maßen und Schriftstilen, die
    /// Apple TV trägt zusätzlich Beschreibung und Knopfreihe.
    public enum Form: Sendable {
        case compact
        case regular
        case tv
    }

    /// Höhe des Szenenbilds ab Oberkante der Bühne.
    public let imageHeight: CGFloat
    /// Höhe des Beschriftungsblocks unter dem Bild.
    public let captionHeight: CGFloat

    public var stageHeight: CGFloat { imageHeight + captionHeight }

    public init(imageHeight: CGFloat, captionHeight: CGFloat) {
        self.imageHeight = imageHeight
        self.captionHeight = captionHeight
    }

    // MARK: - Maße

    /// Bildhöhe auf iPhone und iPad. Die Bühne wächst mit der Beschriftung; das Bild bleibt gleich.
    /// `.tv` hat kein festes Bild (die Apple TV rechnet über `TVHomeStageMetrics`); der iPad-Wert
    /// steht nur, damit der Schalter vollständig ist. Nachjustiert nach der ersten Geräteabnahme (Nutzerwunsch
    /// 2026-10-28): mehr Bild, weil die Bühne ohnehin oft Hochformat-Poster zeigt.
    private static func phoneImageHeight(_ form: Form) -> CGFloat {
        switch form {
        case .compact: 460
        case .regular, .tv: 520
        }
    }

    /// Beschriftungshöhe bei normaler Textgröße.
    private static func baseCaptionHeight(_ form: Form) -> CGFloat {
        switch form {
        // Knapp gehalten (Nutzerwunsch 2026-10-28): Die Lücke bis zur ersten Reihe war zu groß.
        // 12 + Titel 28 + 2 + Meta 18 + 13 Luft + Haarlinie 1 + 6 Luft darunter
        // (iPad: 14 + 34 + 4 + 20 + 13 + 1 + 6).
        case .compact: 80
        case .regular: 92
        // Titel (52), Meta (24), zwei Zeilen Beschreibung (24), Knopfreihe, Luft nach unten.
        case .tv: 286
        }
    }

    /// Zusatzhöhe für große Textgrößen auf iPhone und iPad. Die Bühne wächst in Stufen mit der
    /// Schrift, statt zu kürzen, solange die Zeilen noch hineinpassen; darüber hinaus bleibt es
    /// bei einem festen Deckel, und der Titel wird verkleinert beziehungsweise gekürzt.
    private static func extraCaptionHeight(for size: DynamicTypeSize) -> CGFloat {
        switch size {
        case .xSmall, .small, .medium, .large, .xLarge, .xxLarge: 0
        case .xxxLarge: 8
        case .accessibility1: 16
        case .accessibility2: 28
        case .accessibility3: 40
        case .accessibility4: 52
        case .accessibility5: 64
        @unknown default: 64
        }
    }

    // MARK: - Rechnung

    /// Beschriftungshöhe je Form und Textgröße. Die Apple TV skaliert nicht mit Dynamic Type, ihre
    /// Schriften sind feste Punktgrößen.
    public static func captionHeight(form: Form, dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        switch form {
        case .compact, .regular:
            baseCaptionHeight(form) + extraCaptionHeight(for: dynamicTypeSize)
        case .tv:
            baseCaptionHeight(form)
        }
    }

    /// iPhone und iPad: festes Bild, die Bühne ergibt sich aus Bild plus Beschriftung.
    public static func fixedImage(form: Form, dynamicTypeSize: DynamicTypeSize) -> HeroStageLayout {
        HeroStageLayout(
            imageHeight: phoneImageHeight(form),
            captionHeight: captionHeight(form: form, dynamicTypeSize: dynamicTypeSize)
        )
    }

    /// **Plakat-Bühne (B-882):** Bildhöhe = Breite × 1,5 (volle Plakathöhe, unbeschnitten, rund 600 pt
    /// auf dem iPhone), keine Beschriftung — Titel und Angaben stehen im Plakat beziehungsweise
    /// auf der Detailseite. Hängt nur von der Breite ab, nie vom Inhalt (B-427). `form` ist für die
    /// zweigeteilten Maße von iPad und Apple TV (B-882 PR 4/5) vorgesehen und ändert die Rechnung
    /// bis dahin nicht.
    public static func posterStage(form: Form, containerWidth: CGFloat) -> HeroStageLayout {
        _ = form
        return HeroStageLayout(imageHeight: max(containerWidth, 0) * 1.5, captionHeight: 0)
    }
}

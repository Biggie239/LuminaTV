import SwiftUI

/// Geometrie- und Stil-Konstanten des Marken-Glyphs „LuminaTV" (Design-Handoff
/// „LuminaTV Icons", Solar-Variante, Abschnitt 1b). Alle Punkte sind im
/// 100×100-Koordinatenraum des Handoffs definiert und werden beim Rendern
/// proportional auf die Zielgröße skaliert.
public enum LuminaTVGlyphMetrics {
    /// Design-Koordinatenraum (Handoff-viewBox `0 0 100 100`).
    /// raster-ausnahme: Glyph-Geometrie im Handoff-Raster 100 × 100, kein Layoutmaß
    public static let canvasSize: CGFloat = 100

    /// Relative Strichbreiten (× Renderbreite) — aus dem Handoff übernommen.
    /// raster-ausnahme: Glyph-Geometrie (Strichbreite 8 von 100)
    public static let antennaLineWidthRatio: CGFloat = 8.0 / 100.0
    /// raster-ausnahme: Glyph-Geometrie (Strichbreite 9 von 100)
    public static let bodyLineWidthRatio: CGFloat = 9.0 / 100.0
    /// raster-ausnahme: Glyph-Geometrie (Strichbreite 8 von 100)
    public static let playLineWidthRatio: CGFloat = 8.0 / 100.0
}

/// Feste Farben der Marke, die nicht auf `DesignTokens` gehen (B-898, R10a-9, Nutzerentscheid
/// N6 = c): der Amber-Verlauf des App-Icons und die Töne, die nur auf ihm stehen. Jeder Wert ist
/// eine benannte Ausnahme; alles andere am Splash liest `DesignTokens`.
public enum LuminaTVBrandColors {
    /// Verlauf des App-Icons (hell hinter dem Splash): `#FFC84F` → `#FF9420` (58 %) → `#F26F0D`.
    /// raster-ausnahme: Icon-Verlauf der Marke
    public static let iconGradientStops: [Gradient.Stop] = [
        .init(color: Color(designHex: 0xFFC84F), location: 0),
        .init(color: Color(designHex: 0xFF9420), location: 0.58),
        .init(color: Color(designHex: 0xF26F0D), location: 1)
    ]

    /// Tiefes Braun für „TV“ und die Unterzeile auf dem Amber-Verlauf: `#4A2408`
    /// (4,6:1 am dunkelsten Ende des Verlaufs, 8,8:1 am hellsten).
    /// raster-ausnahme: Markenton auf dem Icon-Verlauf
    public static let onIconGradient = Color(designHex: 0x4A2408)

    /// Zweites Ende des hellen CRT-Blitzes (Anfang ist Weiß): `#FFE9C4`.
    /// raster-ausnahme: Blitzton auf dem Icon-Verlauf
    public static let flashLightEnd = Color(designHex: 0xFFE9C4)

    /// Strichverlauf des Glyphs im Dunkelmodus: `#FFC866` → `#FF7D15`.
    /// raster-ausnahme: Amber-Verlauf des Icons
    public static let glyphDarkTop = Color(designHex: 0xFFC866)
    /// raster-ausnahme: Amber-Verlauf des Icons
    public static let glyphDarkBottom = Color(designHex: 0xFF7D15)

    /// Warmer Schlagschatten des hellen Glyphs: `#963700` mit 30 %.
    /// raster-ausnahme: Schatten der Marke auf dem Icon-Verlauf
    public static let glyphLightShadow = Color(designHex: 0x963700).opacity(0.3)

    /// Glow des dunklen Glyphs (nur dort, wo `LuminaTVGlyphView` ihn zeigt, nicht im Splash).
    /// raster-ausnahme: Glow der Marke
    public static let glyphDarkGlow = Color(designHex: 0xFF8C28).opacity(0.45)

    /// Flacher Glyph auf hellem Boden (B-970): tieferer Amber-Verlauf `#C2680A` → `#A04E00`, damit
    /// die Kontur gegen `#F6F4F0` mindestens 3:1 erreicht (der Icon-Verlauf schafft dort nur ~1,4:1).
    /// raster-ausnahme: Farbe der Marke
    public static let glyphFlatLightTop = Color(designHex: 0xC2680A)
    /// raster-ausnahme: Farbe der Marke
    public static let glyphFlatLightBottom = Color(designHex: 0xA04E00)
}

/// Skaliert einen Punkt aus dem 100×100-Designraum in ein beliebiges (quadratisch
/// erwartetes) Ziel-Rect.
private func luminaTVScaledPoint(_ unitX: CGFloat, _ unitY: CGFloat, in rect: CGRect) -> CGPoint {
    let scale = rect.width / LuminaTVGlyphMetrics.canvasSize
    return CGPoint(x: rect.minX + unitX * scale, y: rect.minY + unitY * scale)
}

/// Antenne links: Linie `(50,26) → (34,9)`. Eigene `Shape`, damit der Splashscreen
/// den Konturzug (`trim(from:to:)`) unabhängig von der rechten Antenne animieren kann.
public struct LuminaTVLeftAntennaShape: Shape {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: luminaTVScaledPoint(50, 26, in: rect))
        path.addLine(to: luminaTVScaledPoint(34, 9, in: rect))
        return path
    }
}

/// Antenne rechts: Linie `(50,26) → (66,9)`.
public struct LuminaTVRightAntennaShape: Shape {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: luminaTVScaledPoint(50, 26, in: rect))
        path.addLine(to: luminaTVScaledPoint(66, 9, in: rect))
        return path
    }
}

/// TV-Korpus: abgerundetes Rechteck `x=13 y=26 w=74 h=56 rx=14` — reine Kontur (kein
/// Fill). Als geschlossene Kontur weiterhin `trim(from:to:)`-tauglich für den
/// Konturzug-Effekt des Splashscreens.
public struct LuminaTVBodyShape: Shape {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        let scale = rect.width / LuminaTVGlyphMetrics.canvasSize
        let bodyRect = CGRect(
            x: rect.minX + 13 * scale,
            y: rect.minY + 26 * scale,
            width: 74 * scale,
            height: 56 * scale
        )
        // raster-ausnahme: Glyph-Geometrie (Eckenradius 14 von 100)
        return Path(roundedRect: bodyRect, cornerRadius: 14 * scale)
    }
}

/// Play-Dreieck: Polygon `(43,44) (62,54) (43,64)` — im Splash gefüllt **und**
/// umrandet (`lineJoin: .round` wirkt wie die abgerundeten Ecken im Handoff).
public struct LuminaTVPlayTriangleShape: Shape {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: luminaTVScaledPoint(43, 44, in: rect))
        path.addLine(to: luminaTVScaledPoint(62, 54, in: rect))
        path.addLine(to: luminaTVScaledPoint(43, 64, in: rect))
        path.closeSubpath()
        return path
    }
}

/// Farbwelt des Glyphs — hell (weiß, warmer Schlagschatten) oder dunkel
/// (Amber-Verlauf + Glow), siehe Design-Spec „Farbwelten".
public enum LuminaTVGlyphStyle: Sendable, Equatable {
    case light
    case dark
    /// Flach auf dunklem Boden: Amber-Verlauf wie `.dark`, aber ohne Glow (B-970, Import und
    /// Quellenwechsel: dort ist kein Schein erlaubt).
    case flatDark
    /// Flach auf hellem Boden: tieferer Amber-Verlauf ohne Schatten (B-970).
    case flatLight

    /// Flache Variante für den jeweiligen Boden.
    public static func flat(for scheme: ColorScheme) -> LuminaTVGlyphStyle {
        scheme == .dark ? .flatDark : .flatLight
    }

    /// Konturfarbe für Antennen/Korpus/Play. Beide Fälle liefern denselben konkreten
    /// Typ (`LinearGradient`) — hell ist dabei ein "Verlauf" aus zwei identischen
    /// Weiß-Stops, damit kein Type-Erasure (`AnyShapeStyle`) nötig ist.
    public var strokeGradient: LinearGradient {
        switch self {
        case .light:
            LinearGradient(colors: [.white, .white], startPoint: .top, endPoint: .bottom)
        case .dark, .flatDark:
            LinearGradient(
                colors: [LuminaTVBrandColors.glyphDarkTop, LuminaTVBrandColors.glyphDarkBottom],
                startPoint: .top,
                endPoint: .bottom
            )
        case .flatLight:
            LinearGradient(
                colors: [LuminaTVBrandColors.glyphFlatLightTop, LuminaTVBrandColors.glyphFlatLightBottom],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    /// Weicher Schlagschatten (hell) bzw. Glow (dunkel) hinter dem Glyph.
    public var shadowColor: Color {
        switch self {
        case .light:
            LuminaTVBrandColors.glyphLightShadow
        case .dark:
            LuminaTVBrandColors.glyphDarkGlow
        case .flatDark, .flatLight:
            .clear
        }
    }

    public var shadowRadius: CGFloat {
        switch self {
        case .light: 6
        case .dark: 10
        case .flatDark, .flatLight: 0
        }
    }
}

/// Statischer, vollständig gezeichneter Marken-Glyph für Wiederverwendung außerhalb
/// des Splashscreens (z.B. Settings/About). Der Splash selbst nutzt die einzelnen
/// Shapes oben direkt, um Konturzug/Pop-Animationen pro Bauteil zu steuern.
public struct LuminaTVGlyphView: View {
    public let style: LuminaTVGlyphStyle
    public let size: CGFloat

    public init(style: LuminaTVGlyphStyle, size: CGFloat) {
        self.style = style
        self.size = size
    }

    public var body: some View {
        ZStack {
            LuminaTVBodyShape()
                .stroke(style.strokeGradient, style: bodyStrokeStyle)
            LuminaTVLeftAntennaShape()
                .stroke(style.strokeGradient, style: antennaStrokeStyle)
            LuminaTVRightAntennaShape()
                .stroke(style.strokeGradient, style: antennaStrokeStyle)
            LuminaTVPlayTriangleShape()
                .fill(style.strokeGradient)
            LuminaTVPlayTriangleShape()
                .stroke(style.strokeGradient, style: playStrokeStyle)
        }
        .frame(width: size, height: size)
        .shadow(color: style.shadowColor, radius: style.shadowRadius)
    }

    private var bodyStrokeStyle: StrokeStyle {
        StrokeStyle(lineWidth: size * LuminaTVGlyphMetrics.bodyLineWidthRatio, lineCap: .round, lineJoin: .round)
    }

    private var antennaStrokeStyle: StrokeStyle {
        StrokeStyle(lineWidth: size * LuminaTVGlyphMetrics.antennaLineWidthRatio, lineCap: .round)
    }

    private var playStrokeStyle: StrokeStyle {
        StrokeStyle(lineWidth: size * LuminaTVGlyphMetrics.playLineWidthRatio, lineCap: .round, lineJoin: .round)
    }
}

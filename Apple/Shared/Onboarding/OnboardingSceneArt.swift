import SwiftUI
import IPTVDesignSystem
#if canImport(UIKit)
import UIKit
#endif

/// Gemeinsame Farbwelt und dekorative Atome der Onboarding-Szenen (Design-Handoff „Canvas-4").
///
/// B-898 R10a-8 / R10b-1 (Nutzerentscheide N4 und N5): Die frühere eigene Espresso-/Creme-Palette
/// ist aufgegeben. Alle Szenen (iOS, iPadOS und tvOS) stehen auf dem Boden der Leinwand-Sprache
/// und lesen ihre Farben aus den Rollen von `DesignTokens`; Amber gehört allein dem Knopf.
enum OnboardingPalette {
    /// Grundfläche der Szene: der Boden.
    static func base(_ scheme: ColorScheme) -> Color {
        DesignTokens.background(for: scheme)
    }

    /// Haupttext (Titel, Kartentexte): Text primär.
    static func text(_ scheme: ColorScheme) -> Color {
        DesignTokens.primaryText(for: scheme)
    }

    /// Sekundärtext (Untertitel, „Überspringen“): Text sekundär.
    static func secondary(_ scheme: ColorScheme) -> Color {
        DesignTokens.secondaryText(for: scheme)
    }

    /// Gedämpfter Tertiärton (Metazeilen): Text tertiär.
    static func muted(_ scheme: ColorScheme) -> Color {
        DesignTokens.tertiaryText(for: scheme)
    }
}

/// Poster-Farbverläufe der Illustrationen — als kleine, wiederverwendbare Sammlung, damit die
/// schwebenden Poster-Wände auf beiden Plattformen denselben Satz nutzen. Nutzerentscheid
/// 2026-12-06: Der reine Grauverlauf (N4) wirkte leblos; die Plakate tragen wieder fünf stark
/// gedämpfte Farbfamilien (Braun/Amber, Lila, Grün, Petrol, Blaugrau), hell als zurückgenommene
/// Pastelle über dem hellen Boden, dunkel als tiefe, entsättigte Töne über dem dunklen Boden. Kein
/// Neon, kein Glow; Schrift auf Plakaten bleibt Text primär und trägt in beiden Modi. Die Farbe
/// wechselt mit dem Erscheinungsbild der Umgebung, deshalb ist der Satz auch ohne `ColorScheme`-Wert
/// lesbar.
enum OnboardingPosterGradients {
    /// Eine gedämpfte Plakat-Farbfamilie: Verlaufspaar je Modus (oben, unten), als Hexwert.
    private struct Tone {
        let lightTop: String
        let lightBottom: String
        let darkTop: String
        let darkBottom: String
    }

    // Benannte Illustrations-Farben (raster-ausnahme: Illustration, einzige Stelle der Plakattöne).
    private static let amber = Tone(lightTop: "DDCDB0", lightBottom: "C9B590", darkTop: "5C4B34", darkBottom: "40342A")
    private static let violet = Tone(lightTop: "D3C9DD", lightBottom: "BDB0CD", darkTop: "4C4362", darkBottom: "383049")
    private static let green = Tone(lightTop: "C9D6C6", lightBottom: "AEC2AB", darkTop: "3D5443", darkBottom: "2C3E32")
    private static let petrol = Tone(lightTop: "C0D5D7", lightBottom: "A4BFC2", darkTop: "30515A", darkBottom: "233C43")
    private static let slate = Tone(lightTop: "C8D0DD", lightBottom: "ADB8CA", darkTop: "3E4B61", darkBottom: "2E394C")

    static let all: [LinearGradient] = [
        gradient(160, amber), gradient(200, petrol), gradient(150, violet), gradient(165, green), gradient(185, slate),
        gradient(150, petrol), gradient(160, violet), gradient(200, amber), gradient(140, green)
    ]

    private static func adaptive(light: String, dark: String) -> Color {
        #if canImport(UIKit)
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(color(hex: dark)) : UIColor(color(hex: light))
        })
        #else
        color(hex: dark)
        #endif
    }

    /// Kompakter Hex-Helfer (6-stellig, „rrggbb“), bewusst privat auf die Plakattöne begrenzt.
    private static func color(hex: String) -> Color {
        let scanner = Scanner(string: hex)
        var value: UInt64 = 0
        scanner.scanHexInt64(&value)
        // raster-ausnahme: Illustration, privater Hex-Helfer für die benannten Plakattöne (N4)
        return Color(
            red: Double((value & 0xFF0000) >> 16) / 255,
            green: Double((value & 0x00FF00) >> 8) / 255,
            blue: Double(value & 0x0000FF) / 255
        )
    }

    private static func gradient(_ angleDegrees: Double, _ tone: Tone) -> LinearGradient {
        let top = adaptive(light: tone.lightTop, dark: tone.darkTop)
        let bottom = adaptive(light: tone.lightBottom, dark: tone.darkBottom)
        let radians = Angle(degrees: angleDegrees - 90).radians
        let unit = CGPoint(x: cos(radians), y: sin(radians))
        return LinearGradient(
            colors: [top, bottom],
            startPoint: UnitPoint(x: 0.5 - unit.x / 2, y: 0.5 - unit.y / 2),
            endPoint: UnitPoint(x: 0.5 + unit.x / 2, y: 0.5 + unit.y / 2)
        )
    }
}

/// Ein einzelnes Poster (abgerundetes Rechteck mit Flächenverlauf, weichem Schatten und optionalem
/// Rahmen in Text primär für das „aktive" Poster). Grundbaustein der schwebenden Poster-Wände.
struct OnboardingPosterCard: View {
    let width: CGFloat
    let height: CGFloat
    let gradient: LinearGradient
    var highlighted = false
    var cornerRadius: CGFloat = Radius.touch.surface
    var shadowColor: Color = .black.opacity(0.55)
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(gradient)
            .frame(width: width, height: height)
            .overlay {
                if highlighted {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(DesignTokens.primaryText(for: scheme), lineWidth: max(3, width * 0.026))
                }
            }
            .shadow(color: shadowColor, radius: height * 0.14, y: height * 0.08)
    }
}

/// Blinkender Punkt (LIVE-Indikator, aktiver Phasen-Chip). Respektiert Reduce Motion.
struct OnboardingBlinkingDot: View {
    let diameter: CGFloat
    var color: Color = .white
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: diameter, height: diameter)
            .opacity(reduceMotion ? 1 : (dim ? 0.25 : 1))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.6).repeatForever(autoreverses: true), value: dim)
            .onAppear { dim = true }
    }
}

/// Rotes LIVE-Pill mit blinkendem Punkt (Handoff-Matchkarte). Fläche `ageRatingFill`: Weiß darauf
/// trägt mit rund 6,5:1 (das helle Statusrot dunkel kam nur auf rund 3,4:1).
struct OnboardingLiveBadge: View {
    // raster-ausnahme: Illustration, Maß der Kartengrafik (N4)
    var fontSize: CGFloat = 22
    var body: some View {
        HStack(spacing: fontSize * 0.45) {
            OnboardingBlinkingDot(diameter: fontSize * 0.55)
            Text(verbatim: "LIVE")
                .font(.system(size: fontSize, weight: .heavy)) // raster-ausnahme: Illustration, ausgeblendet für VoiceOver (N4)
                .tracking(fontSize * 0.08)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, fontSize * 0.9)
        .padding(.vertical, fontSize * 0.36)
        .background(DesignTokens.ageRatingFill, in: Capsule())
    }
}

/// „Nächste Folge"-Countdown-Ring: ein zu ~83 % gefüllter Ring mit einer Zahl in der Mitte. Er sitzt
/// immer auf einer dunklen Kapsel und nimmt deshalb die Aktionsfüllung (`actionFill`), nie Text.
struct OnboardingCountdownRing: View {
    let size: CGFloat
    var number: Int = 5

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.15), lineWidth: size * 0.13)
            Circle()
                .trim(from: 0, to: 0.83)
                .stroke(
                    DesignTokens.actionFill,
                    style: StrokeStyle(lineWidth: size * 0.13, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
            Text("\(number.formatted())")
                .font(.system(size: size * 0.46, weight: .heavy)) // raster-ausnahme: Illustration, folgt der Ringgröße (N4)
                .foregroundStyle(DesignTokens.actionFill)
        }
        .frame(width: size, height: size)
    }
}

/// Horizontale „Speed-Streaks" (Sport-Szene): dünne, von links nach rechts ziehende Lichtlinien.
/// Rein dekorativ, Reduce Motion friert sie in Ruheposition ein.
struct OnboardingSpeedStreaks: View {
    struct Streak: Identifiable {
        let id = UUID()
        let y: CGFloat
        let width: CGFloat
        let thickness: CGFloat
        let color: Color
        let duration: Double
        let delay: Double
    }

    let streaks: [Streak]
    let travel: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animate = false

    var body: some View {
        ZStack(alignment: .leading) {
            ForEach(streaks) { streak in
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [.clear, streak.color, .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: streak.width, height: streak.thickness)
                    // Reduce Motion: die Streaks bleiben in einer sichtbaren RUHEPOSITION stehen.
                    // Vorher lief `animate` auch dort auf `true`, nur ohne Animation — die Linien
                    // sprangen damit sofort auf `travel` und lagen unsichtbar außerhalb des Bildes.
                    .offset(x: restingOffset(for: streak), y: streak.y)
                    .animation(
                        reduceMotion
                            ? nil
                            : .linear(duration: streak.duration).repeatForever(autoreverses: false).delay(streak.delay),
                        value: animate
                    )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .onAppear { animate = true }
    }

    /// Bei Reduce Motion eine feste, SICHTBARE Ruheposition im linken Bilddrittel; sonst der
    /// normale Lauf von links außerhalb (`-width`) bis `travel`.
    private func restingOffset(for streak: Streak) -> CGFloat {
        guard !reduceMotion else { return travel * 0.12 }
        return animate ? travel : -streak.width
    }
}

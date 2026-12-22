import SwiftUI
import IPTVDesignSystem

/// Hintergrund-, Bloom-, Wortmarke- und Lichtsweep-Layer des Splashscreens —
/// ausgelagert aus `SplashScreenView.swift`, damit weder Datei noch Struct-Body zu
/// groß werden. Reine Darstellungs-Bausteine ohne eigene Choreografie-Logik; die
/// Werte kommen aus `phase` (siehe `ChoreographyPhase` in `SplashScreenView.swift`).
extension SplashScreenView {
    // MARK: - Hintergrund

    @ViewBuilder
    var background: some View {
        gradientBackground
        toplightOverlay
    }

    /// Dunkel: der Boden der Leinwand, damit kein Sprung zur Startseite entsteht (N6 = c).
    /// Hell: der Amber-Verlauf des App-Icons.
    @ViewBuilder
    var gradientBackground: some View {
        if colorScheme == .dark {
            DesignTokens.background(for: .dark)
        } else {
            LinearGradient(gradient: Gradient(stops: LuminaTVBrandColors.iconGradientStops), startPoint: lightStart, endPoint: lightEnd)
        }
    }

    #if os(tvOS)
    // 120°-Verlauf (CSS-Winkelkonvention, 0° = nach oben, im Uhrzeigersinn) —
    // Richtungsvektor (sin120°, -cos120°) ≈ (.87, .5), auf Unit-Punkte abgebildet.
    private var lightStart: UnitPoint { UnitPoint(x: 0.07, y: 0.25) }
    private var lightEnd: UnitPoint { UnitPoint(x: 0.93, y: 0.75) }
    #else
    private var lightStart: UnitPoint { .top }
    private var lightEnd: UnitPoint { .bottom }
    #endif

    /// Radiales Toplight (nur hell) — SwiftUIs `RadialGradient` ist kreisförmig, das Handoff nutzt
    /// eine breite Ellipse; `scaleEffect(y:)` nähert die Elliptizität an. Dunkel gibt es kein
    /// Amber-Glimmen mehr (kein Glow auf dem Boden).
    @ViewBuilder
    var toplightOverlay: some View {
        if colorScheme != .dark {
            RadialGradient(
                colors: [Color.white.opacity(0.32), .clear],
                center: UnitPoint(x: 0.5, y: -0.12),
                startRadius: 0,
                endRadius: 420
            )
            .scaleEffect(x: 1.3, y: 0.7, anchor: .top)
            .allowsHitTesting(false)
        }
    }

    // MARK: - Bloom

    /// Weißer Schein hinter dem Glyph, nur hell auf dem Icon-Verlauf. Dunkel entfällt er ganz
    /// (kein Glow auf dem Boden, N6 = c); `.background` bestimmt die Layoutgröße nicht mit.
    @ViewBuilder
    var bloomView: some View {
        if colorScheme != .dark {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [Color.white.opacity(0.55), .clear],
                        center: .center,
                        startRadius: 0,
                        endRadius: glyphSize * 0.9
                    )
                )
                .frame(width: glyphSize * 1.8, height: glyphSize * 1.8)
                .scaleEffect(phase.bloomScale)
                .opacity(phase.bloomOpacity)
                .allowsHitTesting(false)
        }
    }

    // MARK: - Wortmarke + Subtitle

    var wordmarkStack: some View {
        VStack(spacing: brandGroupSpacing) {
            // Wortmarke/Subtitle sind Markenzeichen, bewusst NICHT lokalisiert
            // (`Text(verbatim:)` verhindert die implizite LocalizedStringKey-Deutung
            // von String-Literalen in `Text`) — siehe Task-Vorgabe.
            wordmarkText
                .opacity(phase.wordmarkOpacity)
                .offset(y: phase.wordmarkOffset)
            #if os(iOS)
            subtitleText
                .opacity(phase.subtitleOpacity)
                .offset(y: phase.subtitleOffset)
            #endif
        }
    }

    var wordmarkText: some View {
        // Text-Interpolation statt deprecated `+`-Verkettung (iOS 26):
        // beide Teile bleiben ein einziges Text-Element.
        let lumina = Text(verbatim: "Lumina")
            // raster-ausnahme: Wortmarke ist ein Logo und skaliert nicht mit Dynamic Type
            .font(.system(size: wordmarkFontSize, weight: .semibold))
            .foregroundStyle(luminaLetterColor)
        let tvSuffix = Text(verbatim: "TV")
            // raster-ausnahme: Wortmarke ist ein Logo und skaliert nicht mit Dynamic Type
            .font(.system(size: wordmarkFontSize, weight: .heavy))
            .foregroundStyle(tvLetterColor)
        // `lumina`/`tvSuffix` sind bereits Text-Bausteine, keine Zeichenketten (B-598-Ausnahme).
        return Text("\(lumina)\(tvSuffix)")
    }

    /// „Lumina": hell Weiß auf dem Icon-Verlauf (Logo, vom Kontrastmaß ausgenommen), dunkel Text primär.
    var luminaLetterColor: Color {
        colorScheme == .dark ? DesignTokens.primaryText(for: .dark) : .white
    }

    /// „TV" in der Wortmarke: hell tiefes Braun der Marke, dunkel Akzent.
    var tvLetterColor: Color {
        colorScheme == .dark ? DesignTokens.accent(for: .dark) : LuminaTVBrandColors.onIconGradient
    }

    var subtitleText: some View {
        Text(verbatim: "LIVE TV · IPTV")
            .font(TextRole.small.font)
            .tracking(3)
            .foregroundStyle(subtitleColor)
            // Die Unterzeile wächst mit Dynamic Type; bricht sie um, bleibt sie mittig und vom Rand entfernt.
            .multilineTextAlignment(.center)
            .padding(.horizontal, Spacing.s24)
    }

    /// Unterzeile: hell volles Braun der Marke (4,6:1 und mehr auf dem Verlauf), dunkel Text sekundär.
    var subtitleColor: Color {
        colorScheme == .dark ? DesignTokens.secondaryText(for: .dark) : LuminaTVBrandColors.onIconGradient
    }

    var wordmarkFontSize: CGFloat {
        #if os(tvOS)
        102 // Mock: 34px in der 640px-Miniatur, ×3 auf 1920pt
        #else
        30
        #endif
    }

    // MARK: - tvOS-Lichtsweep

    #if os(tvOS)
    func sweepOverlay(in geo: GeometryProxy) -> some View {
        let width = geo.size.width * 0.26
        let height = geo.size.height * 2.4
        // Horizontaler Fußabdruck des um -16° rotierten Balkens — erst damit liegen
        // Start- und Endposition wirklich außerhalb des Bildes.
        let rotatedFootprint = width * cos(.pi * 16 / 180) + height * sin(.pi * 16 / 180)
        let travel = geo.size.width + rotatedFootprint
        return Rectangle()
            .fill(Color.white.opacity(colorScheme == .dark ? 0.25 : 0.4))
            .frame(width: width, height: height)
            .rotationEffect(.degrees(-16))
            .offset(x: -travel / 2 + phase.sweepOffset * travel)
            .opacity(phase.sweepOpacity)
            .allowsHitTesting(false)
    }
    #endif
}

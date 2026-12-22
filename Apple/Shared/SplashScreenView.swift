import SwiftUI
import IPTVDesignSystem

/// Animierter Marken-Splash beim App-Start — „Bloom → TV zeichnet sich → CRT-Blitz →
/// Play → Wortmarke" (tvOS zusätzlich Lichtsweep). Timing exakt nach Design-Spec.
///
/// Choreografie-Mechanik: **ein** strukturierter `.task` schläft (`Task.sleep`) zwischen
/// den Phasenwechseln und schaltet dabei `@State`-Werte um, die per `withAnimation`
/// animiert werden. Kein Timer, keine unstrukturierten Tasks — der Task endet mit der
/// View-Lifetime (structured concurrency). Der CRT-Blitz mit seiner nicht-monotonen
/// Opacity (0→1→.85→0) und unabhängiger X/Y-Skalierung ist als Folge kurzer,
/// überlappend gestarteter `withAnimation`-Aufrufe an denselben Task-Sleep-Punkten
/// modelliert statt über `KeyframeAnimator` — dieselbe Mechanik wie der Rest der
/// Choreografie, ohne einen zweiten Animations-Mechanismus im selben View.
struct SplashScreenView: View {
    /// Wird nach Abschluss der Choreografie (bzw. sofort bei Reduce Motion) aufgerufen.
    var onFinished: () -> Void

    // `colorScheme`/`phase`/`glyphSize` sind (nur innerhalb des Moduls) nicht `private`,
    // damit die ausgelagerten Hintergrund-/Wortmarke-Layer in
    // `SplashScreenView+Layers.swift` (dieselbe App-Zielumgebung) darauf zugreifen können.
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State var phase = ChoreographyPhase()

    private var glyphStyle: LuminaTVGlyphStyle { colorScheme == .dark ? .dark : .light }

    // tvOS-Werte: Der Mock ist eine 640px-Miniatur des TV-Screens — alle Maße
    // werden ×3 auf die echte 1920pt-Leinwand skaliert (150→450, 16→48, 34→102).
    var glyphSize: CGFloat {
        #if os(tvOS)
        450
        #else
        180
        #endif
    }

    /// Abstand Glyph → Wortmarke → Subtitle (Mock: iOS `gap: 24`, tvOS `gap: 16` ×3).
    var brandGroupSpacing: CGFloat {
        #if os(tvOS)
        Spacing.s48
        #else
        Spacing.s24
        #endif
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                background
                // Markengruppe wie im Mock: Glyph + Wortmarke (+ Subtitle) als eine
                // zentrierte Säule; der Bloom liegt hinter dem Glyph, nicht hinter
                // der Screen-Mitte.
                VStack(spacing: brandGroupSpacing) {
                    glyphAndCRT
                        .background { bloomView }
                    wordmarkStack
                }
                #if os(tvOS)
                sweepOverlay(in: geo)
                #endif
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
        // Für VoiceOver ist der Splash EIN Element, keine einzeln fokussierbaren Teile —
        // die Wortmarke ist der einzige sinnvolle Sprech-Text hier.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "LuminaTV"))
        .accessibilityAddTraits(.isImage)
        // Splash ist überspringbar: Zwei-Finger-Z (Escape-Geste) beendet ihn sofort.
        .accessibilityAction(.escape) { onFinished() }
        .task {
            if reduceMotion {
                await runStaticPresentation()
            } else {
                await runChoreography()
            }
        }
    }

    // MARK: - Choreografie

    /// Reduce-Motion-Pfad: keine Animationen, sofort das fertige Markenbild, kurze
    /// Gesamtdauer (~1.2s) bis `onFinished`.
    @MainActor
    private func runStaticPresentation() async {
        phase = .finalStatic
        try? await Task.sleep(for: .seconds(1.2))
        onFinished()
    }

    /// Normale Choreografie — Zeiten unten sind Deltas zwischen den absoluten
    /// Zeitpunkten aus der Spec-Tabelle (0.05 / 0.25 / 1.05 / 1.20 / 1.50 / 1.95 /
    /// 2.35 / 2.60 (iOS) / 2.75 (tvOS)), zusammen 3.9s. Seit B-972 läuft die ganze
    /// Choreografie über `SplashTimeline` schneller ab: 1.5s bis `onFinished`.
    /// Aufgeteilt in zwei Teil-Funktionen (Glyph-Aufbau / Play+Wortmarke+Outro) nur
    /// der Lesbarkeit wegen — beide laufen im selben strukturierten `.task`.
    @MainActor
    private func runChoreography() async {
        await runGlyphReveal()
        await runPlayAndOutro()
    }

    /// Wartet bis zum nächsten Schritt der Choreografie (`SplashTimeline`).
    private func pause(_ step: SplashTimeline.Step) async {
        try? await Task.sleep(for: .seconds(step.pause))
    }

    /// t=0.05…1.85 — Bloom, Korpus-/Antennen-Konturzug, CRT-Blitz.
    @MainActor
    private func runGlyphReveal() async {
        // t=0.05 — Bloom erscheint.
        await pause(.bloom)
        withAnimation(.easeOut(duration: SplashTimeline.scaled(0.8))) {
            phase.bloomOpacity = 0.85
            phase.bloomScale = 1
        }

        // t=0.25 — Korpus-Konturzug.
        await pause(.body)
        withAnimation(.timingCurve(0.6, 0.05, 0.3, 0.95, duration: SplashTimeline.scaled(0.9))) {
            phase.bodyTrim = 1
        }

        // t=0.85 (0.05+0.8, Ende der Bloom-Reveal) — ab hier sanftes Dauer-Pulsieren.
        await pause(.pulse)
        phase.bloomOpacity = 0.55
        withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: true)) {
            phase.bloomOpacity = 0.95
        }

        // t=1.05 — Antenne links.
        await pause(.leftAntenna)
        withAnimation(.easeOut(duration: SplashTimeline.scaled(0.35))) {
            phase.leftAntennaTrim = 1
        }

        // t=1.20 — Antenne rechts.
        await pause(.rightAntenna)
        withAnimation(.easeOut(duration: SplashTimeline.scaled(0.35))) {
            phase.rightAntennaTrim = 1
        }

        // t=1.50 — CRT-Blitz Stufe 1: Auf-Skalieren + Aufblitzen.
        await pause(.flash)
        withAnimation(.linear(duration: SplashTimeline.scaled(0.55))) {
            phase.crtScaleY = 1
        }
        withAnimation(.linear(duration: SplashTimeline.scaled(0.165))) { // 30% von 0.55s
            phase.crtScaleX = 1
        }
        withAnimation(.linear(duration: SplashTimeline.scaled(0.20))) {
            phase.crtOpacity = 1
        }

        // t=1.70 — CRT-Blitz Stufe 2: erstes Abklingen.
        await pause(.flashFade)
        withAnimation(.linear(duration: SplashTimeline.scaled(0.15))) {
            phase.crtOpacity = 0.85
        }

        // t=1.85 — CRT-Blitz Stufe 3: vollständiges Ausblenden (Ende bei t=2.05).
        await pause(.flashEnd)
        withAnimation(.linear(duration: SplashTimeline.scaled(0.20))) {
            phase.crtOpacity = 0
        }
    }

    /// t=1.95…Ende — Play-Pop, Wortmarke, Subtitle (iOS) / Sweep (tvOS), Abschluss.
    @MainActor
    private func runPlayAndOutro() async {
        // t=1.95 — Play-Dreieck poppt (Overshoot-Spring).
        await pause(.play)
        withAnimation(.spring(duration: SplashTimeline.scaled(0.5), bounce: 0.45)) {
            phase.playScale = 1
        }

        // t=2.35 — Wortmarke.
        await pause(.wordmark)
        withAnimation(.easeOut(duration: SplashTimeline.scaled(0.6))) {
            phase.wordmarkOpacity = 1
            phase.wordmarkOffset = 0
        }

        #if os(iOS)
        // t=2.60 — Subtitle (nur iOS).
        await pause(.subtitle)
        withAnimation(.easeInOut(duration: SplashTimeline.scaled(0.6))) {
            phase.subtitleOpacity = 1
            phase.subtitleOffset = 0
        }
        // Restdauer bis ~3.9s Gesamtlaufzeit (Subtitle-Animation läuft bis ~3.2s aus).
        await pause(.subtitleHold)
        #else
        // t=2.75 — Lichtsweep (nur tvOS). Wie im Mock (`lm-sweep`) ist der Balken
        // nur während des Laufs sichtbar: opacity 0 → 1 (15%) → 0 (100%).
        await pause(.sweep)
        withAnimation(.easeIn(duration: SplashTimeline.scaled(0.15))) {
            phase.sweepOpacity = 1
        }
        withAnimation(.easeInOut(duration: SplashTimeline.scaled(1.0))) {
            phase.sweepOffset = 1
        }
        withAnimation(.easeOut(duration: SplashTimeline.scaled(0.85)).delay(SplashTimeline.scaled(0.15))) {
            phase.sweepOpacity = 0
        }
        // Restdauer bis ~3.9s Gesamtlaufzeit (Sweep läuft bis ~3.75s aus).
        await pause(.sweepHold)
        #endif

        onFinished()
    }

    // MARK: - Glyph + CRT-Blitz

    private var glyphAndCRT: some View {
        ZStack {
            LuminaTVBodyShape()
                .trim(from: 0, to: phase.bodyTrim)
                .stroke(glyphStyle.strokeGradient, style: bodyStrokeStyle)

            crtOverlay

            LuminaTVLeftAntennaShape()
                .trim(from: 0, to: phase.leftAntennaTrim)
                .stroke(glyphStyle.strokeGradient, style: antennaStrokeStyle)

            LuminaTVRightAntennaShape()
                .trim(from: 0, to: phase.rightAntennaTrim)
                .stroke(glyphStyle.strokeGradient, style: antennaStrokeStyle)

            LuminaTVPlayTriangleShape()
                .fill(glyphStyle.strokeGradient)
                .overlay {
                    LuminaTVPlayTriangleShape()
                        .stroke(glyphStyle.strokeGradient, style: playStrokeStyle)
                }
                .scaleEffect(phase.playScale)
        }
        .frame(width: glyphSize, height: glyphSize)
        // Dunkel steht der Glyph ohne Glow auf dem Boden (N6 = c); hell bleibt der warme Schatten.
        .shadow(color: colorScheme == .dark ? .clear : glyphStyle.shadowColor, radius: glyphStyle.shadowRadius)
    }

    private var bodyStrokeStyle: StrokeStyle {
        StrokeStyle(lineWidth: glyphSize * LuminaTVGlyphMetrics.bodyLineWidthRatio, lineCap: .round, lineJoin: .round)
    }

    private var antennaStrokeStyle: StrokeStyle {
        StrokeStyle(lineWidth: glyphSize * LuminaTVGlyphMetrics.antennaLineWidthRatio, lineCap: .round)
    }

    private var playStrokeStyle: StrokeStyle {
        StrokeStyle(lineWidth: glyphSize * LuminaTVGlyphMetrics.playLineWidthRatio, lineCap: .round, lineJoin: .round)
    }

    /// „Screen"-Fläche im Korpus (relativ 18%/31%, 64%×46% des 100er-Glyph-Rasters),
    /// blitzt einmalig auf, wenn der Konturzug fertig ist. Opacity/Skalierung werden
    /// direkt von `phase.crt…` getrieben — die drei `withAnimation`-Stufen in
    /// `runChoreography()` bilden die nicht-monotone Opacity (0→1→.85→0) und die
    /// unabhängige X/Y-Skalierung ab.
    private var crtOverlay: some View {
        let crtWidth = glyphSize * 0.64
        let crtHeight = glyphSize * 0.46
        let crtCornerRadius = glyphSize * 0.14
        // Dunkel flach in der Aktionsfüllung (kein Verlauf), hell weiß → Blitzton der Marke.
        let darkColors = [DesignTokens.actionFill, DesignTokens.actionFill]
        let lightColors = [Color.white, LuminaTVBrandColors.flashLightEnd]
        let colors: [Color] = colorScheme == .dark ? darkColors : lightColors

        return RoundedRectangle(cornerRadius: crtCornerRadius, style: .continuous)
            .fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
            .frame(width: crtWidth, height: crtHeight)
            .blur(radius: 1)
            .scaleEffect(x: phase.crtScaleX, y: phase.crtScaleY)
            .opacity(phase.crtOpacity)
            .allowsHitTesting(false)
            .offset(x: glyphSize * -0.04, y: 0) // grob mittig im Korpus, minimale Feinjustage
    }

}

/// Alle animierbaren Splash-Werte an einem Ort — von genau einem `.task` getrieben.
/// Nicht `private`: die Hintergrund-/Wortmarke-Layer in `SplashScreenView+Layers.swift`
/// lesen einzelne Felder (z.B. `wordmarkOpacity`) — ein privater Typ würde deren
/// Member ebenfalls auf `private` (dateiweit) zurückstufen (Swifts Default-Access-
/// Kaskade für Member ohne eigenen Modifier).
struct ChoreographyPhase {
    var bloomOpacity: Double = 0
    var bloomScale: CGFloat = 0.35 // raster-ausnahme: Splash-Choreografie (Startfaktor)
    var bodyTrim: CGFloat = 0
    var leftAntennaTrim: CGFloat = 0
    var rightAntennaTrim: CGFloat = 0
    var crtOpacity: Double = 0
    var crtScaleX: CGFloat = 0
    var crtScaleY: CGFloat = 0.06 // raster-ausnahme: Splash-Choreografie (Startfaktor)
    var playScale: CGFloat = 0
    var wordmarkOpacity: Double = 0
    var wordmarkOffset: CGFloat = 14 // raster-ausnahme: Splash-Choreografie (Startversatz)
    var subtitleOpacity: Double = 0
    var subtitleOffset: CGFloat = 14 // raster-ausnahme: Splash-Choreografie (Startversatz)
    /// 0 = links außerhalb, 1 = rechts außerhalb (nur tvOS-Sweep).
    var sweepOffset: CGFloat = 0
    var sweepOpacity: Double = 0

    /// Reduce-Motion-Endzustand: alles fertig gezeichnet, keine Animation nötig.
    static var finalStatic: ChoreographyPhase {
        var phase = ChoreographyPhase()
        phase.bloomOpacity = 0.85
        phase.bloomScale = 1
        phase.bodyTrim = 1
        phase.leftAntennaTrim = 1
        phase.rightAntennaTrim = 1
        phase.playScale = 1
        phase.wordmarkOpacity = 1
        phase.wordmarkOffset = 0
        phase.subtitleOpacity = 1
        phase.subtitleOffset = 0
        return phase
    }
}

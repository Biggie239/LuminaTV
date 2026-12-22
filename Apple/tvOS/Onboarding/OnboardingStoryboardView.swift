import SwiftUI
import IPTVDesignSystem

/// Apple-TV-Onboarding (Design-Handoff „Canvas-4", 13a/12a–c; B-898 R10b-1 auf Leinwand):
/// cinematisches Storyboard der drei Wertversprechen (Filme, Serien, Live-Sport). Die Szene läuft
/// kinetisch ein und schaltet von selbst weiter (Auto-Advance, außer bei Reduce Motion); „Weiter"
/// springt sofort zur nächsten Szene, „Überspringen" beendet das Onboarding, die letzte Szene bietet
/// „Los geht's". Vollflächig auf dem Leinwand-Boden, folgt dem System-/Nutzer-Erscheinungsbild.
///
/// Fokus: Die Bedienleiste (Primär-CTA + „Überspringen") liegt PERSISTENT unter der wechselnden
/// Szene — der Primär-CTA ist Startfokus und Fokus-Anker, damit die Siri-Remote nie ins Leere
/// greift und die Menü-Taste sauber funktioniert (dieselbe Lehre wie bei den QR-Screens).
struct OnboardingStoryboardView: View {
    let onFinish: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var index = 0
    @FocusState private var primaryFocused: Bool

    private let scenes = OnboardingScene.all
    private let metrics = GridMetrics(windowWidth: 0, isTV: true)
    /// Auto-Advance-Takt pro Szene (Sekunden). Bewusst ruhig, damit TV-Betrachter mitlesen können.
    private static let autoAdvanceSeconds: UInt64 = 7

    private var scene: OnboardingScene { scenes[index] }

    var body: some View {
        ZStack {
            OnboardingPalette.base(scheme).ignoresSafeArea()

            // Szenen-spezifische Illustration auf dem flachen Boden — wechselt animiert.
            sceneVisuals
                .id(index)
                .transition(.opacity)

            // Lese-Scrim von links, damit Headline und Text auf jeder Kulisse ruhig sitzen.
            LinearGradient(
                stops: [
                    .init(color: OnboardingPalette.base(scheme).opacity(0.92), location: 0),
                    .init(color: OnboardingPalette.base(scheme).opacity(0.5), location: 0.4),
                    .init(color: .clear, location: 0.62)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .ignoresSafeArea()

            content
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.55), value: index)
        // Auto-Advance: an die aktuelle Szene gebunden; „Weiter" ändert `index` → Timer startet neu.
        // Endet auf der letzten Szene und entfällt bei Reduce Motion (dann steuert die Nutzerin).
        .task(id: index) {
            guard !reduceMotion, !scene.isFinal else { return }
            try? await Task.sleep(for: .seconds(Self.autoAdvanceSeconds))
            guard !Task.isCancelled else { return }
            advance()
        }
        .onAppear { primaryFocused = true }
    }

    // MARK: - Steuerung

    private func advance() {
        if scene.isFinal {
            onFinish()
        } else {
            index = min(index + 1, scenes.count - 1)
        }
    }

    // MARK: - Kulisse

    @ViewBuilder
    private var sceneVisuals: some View {
        illustration
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            .padding(.trailing, metrics.margin)
    }

    @ViewBuilder
    private var illustration: some View {
        switch scene.id {
        case 0: TVPosterWall()
        case 1: TVEpisodeStack()
        default: TVSportCard()
        }
    }

    // MARK: - Text + Bedienleiste

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            wordmark
                .padding(.top, Spacing.s40)

            Spacer()

            textBlock
                .id(index)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .asymmetric(
                            insertion: .move(edge: .bottom).combined(with: .opacity),
                            removal: .opacity
                        )
                )

            controlBar
                .padding(.top, Spacing.s32)

            dots
                .frame(maxWidth: .infinity)
                .padding(.top, Spacing.s32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(.horizontal, metrics.margin)
        .padding(.vertical, metrics.verticalMargin)
    }

    private var wordmark: some View {
        // Zwei getrennte Text-Views (kein `Text + Text` — ab tvOS 26 deprecated), spacing 0 hält sie
        // auf einer Zeile zu „LuminaTV" zusammen. „TV“ trägt das Marken-Amber (Plan 3, Punkt 3).
        HStack(spacing: 0) {
            Text(verbatim: "Lumina")
                .foregroundStyle(OnboardingPalette.text(scheme))
            Text(verbatim: "TV")
                .foregroundStyle(DesignTokens.accent(for: scheme))
        }
        .font(TextRole.rowTitle.font.weight(.heavy))
        .accessibilityElement()
        .accessibilityLabel(Text(verbatim: "LuminaTV"))
        .accessibilityAddTraits(.isHeader)
    }

    private var textBlock: some View {
        VStack(alignment: .leading, spacing: Spacing.s24) {
            Text(scene.eyebrow)
                .font(TextRole.small.font)
                .tracking(TextRole.smallTracking)
                .foregroundStyle(scene.eyebrowTint.color(for: scheme))

            // Zwei Zeilen als VStack statt verketteter Text-Views mit Zeilenumbruch (ab tvOS 26
            // deprecated). Beide Zeilen stehen seit N5 neutral in Text primär; Amber gehört allein
            // dem Hauptknopf.
            VStack(alignment: .leading, spacing: 0) {
                Text(scene.titleLead)
                Text(scene.titleAccent)
            }
            .foregroundStyle(OnboardingPalette.text(scheme))
            .font(TextRole.display.font)
            .minimumScaleFactor(TextRole.displayMinimumScaleFactor)
            .fixedSize(horizontal: false, vertical: true)

            Text(scene.subtitleTV)
                .font(TextRole.description.font)
                .lineSpacing(Spacing.s8)
                .foregroundStyle(OnboardingPalette.secondary(scheme))
                .frame(maxWidth: metrics.readableTextWidth, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var controlBar: some View {
        HStack(spacing: Spacing.s24) {
            Button(action: advance) {
                Text(scene.primaryButtonTitle)
            }
            .buttonStyle(.leinwandPrimary)
            .focused($primaryFocused)

            if !scene.isFinal {
                Button(action: onFinish) {
                    Text("Überspringen")
                }
                .buttonStyle(.leinwandSecondary)
            }
        }
    }

    private var dots: some View {
        HStack(spacing: Spacing.s16) {
            ForEach(scenes.indices, id: \.self) { i in
                Capsule()
                    .fill(
                        i == index
                            ? OnboardingPalette.text(scheme)
                            : OnboardingPalette.text(scheme).opacity(0.45)
                    )
                    .frame(width: i == index ? Spacing.s40 : Spacing.s12, height: Spacing.s12)
            }
        }
        .accessibilityHidden(true)
    }
}

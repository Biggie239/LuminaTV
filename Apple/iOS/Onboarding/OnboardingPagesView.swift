import SwiftUI
import IPTVDesignSystem

/// iPhone-/iPad-Onboarding (Design-Handoff „Canvas-4", 12d–f dunkel / 13e–g hell): drei
/// durchwischbare Seiten (Filme, Serien, Live-Sport) mit „Weiter"/„Überspringen" und Seiten-Punkten.
/// Vollflächig auf dem Boden der Leinwand-Sprache (B-898 R10a-8), folgt dem System-/Nutzer-
/// Erscheinungsbild (Hell/Dunkel). `onFinish` wird beim
/// Abschließen (letzte Seite „Los geht's") oder „Überspringen" aufgerufen — `AppEntryView` setzt
/// daraufhin das Erststart-Flag und blendet das Onboarding aus.
struct OnboardingPagesView: View {
    let onFinish: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var index = 0

    private let scenes = OnboardingScene.all

    var body: some View {
        // Nur der Boden läuft randlos; die Seiten selbst liegen innerhalb der Safe Area. So gelten
        // Statusbereich, Dynamic Island, Home-Indicator und die seitlichen Ränder des Duo-Außenbildschirms
        // (Uhr und WLAN stehen dort in einer Spalte rechts) für jede Seite von selbst, und jede Seite
        // ist genau so groß wie der sichtbare Bereich — alle drei stehen gleich eingerückt. Eine
        // randlose TabView mit kleineren Seiten schob ab Seite 2 den Inhalt seitlich ins Bild.
        ZStack {
            OnboardingPalette.base(scheme).ignoresSafeArea()

            GeometryReader { proxy in
                TabView(selection: $index) {
                    ForEach(scenes) { scene in
                        OnboardingPage(
                            scene: scene,
                            currentIndex: index,
                            total: scenes.count,
                            onPrimary: { advance(from: scene) },
                            onSkip: onFinish
                        )
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .tag(scene.id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: index)
    }

    private func advance(from scene: OnboardingScene) {
        if scene.isFinal {
            onFinish()
        } else {
            index = min(index + 1, scenes.count - 1)
        }
    }
}

/// Eine vollständige Onboarding-Seite: Übersprung-Aktion oben rechts, darunter Illustration (nimmt die
/// Höhe über dem Textblock) und unten Kicker + Headline + Subtitel + Seiten-Punkte + CTA. Alle Bestandteile wandern beim Wischen
/// zusammen (Handoff-Anmutung), deshalb sitzt die Steuerleiste in der Seite, nicht als Overlay.
private struct OnboardingPage: View {
    let scene: OnboardingScene
    let currentIndex: Int
    let total: Int
    let onPrimary: () -> Void
    let onSkip: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // Eine zentrierte Spalte mit Lesebreite: Auf breiten Fenstern (iPad, Duo offen, iPhone quer)
        // steht der Inhalt in der Mitte, auf schmalen füllt die Spalte die Breite. Die Seite liegt
        // in der Safe Area, „Überspringen“ sitzt damit nie unter Uhr oder WLAN-Symbol.
        VStack(spacing: 0) {
            skipRow
            content
        }
        .frame(maxWidth: OnboardingLayout.columnMaxWidth)
        .padding(.horizontal, Spacing.s24)
        .padding(.top, Spacing.s8)
        .padding(.bottom, Spacing.s12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Die Zeile bleibt auf allen Seiten gleich hoch (auch ohne Knopf auf der letzten), damit der
    /// Inhalt darunter nicht von Seite zu Seite springt.
    private var skipRow: some View {
        HStack {
            Spacer()
            if !scene.isFinal {
                Button(action: onSkip) {
                    Text("Überspringen")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(OnboardingPalette.secondary(scheme))
                        .frame(minWidth: ChipButtonStyle.hitHeight, minHeight: ChipButtonStyle.hitHeight, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        // Trefferfläche mindestens 44 hoch, wie die Seitenpunkte der Start-Bühne.
        .frame(minHeight: ChipButtonStyle.hitHeight)
    }

    @ViewBuilder
    private var content: some View {
        if dynamicTypeSize.isAccessibilitySize {
            // B-846: Bei Bedienungshilfe-Größen füllt der Text die Seite. Die rein dekorative
            // Illustration läge dann unter der Schrift, deshalb entfällt sie dort. Passt der
            // Textblock nicht mehr, scrollt er — sonst lägen Text und CTA außerhalb des Bildschirms.
            scrollingText
        } else {
            // Passt neben dem Text nicht einmal die kleinste Illustration, scrollt der Text allein.
            ViewThatFits(in: .vertical) {
                OnboardingStageLayout {
                    OnboardingFittedIllustration { illustration }
                        .mask(illustrationFade)
                    textBlock
                }
                scrollingText
            }
        }
    }

    private var scrollingText: some View {
        ViewThatFits(in: .vertical) {
            textBlock
                .frame(maxHeight: .infinity, alignment: .bottom)
            ScrollView {
                textBlock
            }
        }
    }

    /// Lässt die Illustration nach unten in den Boden auslaufen, damit der Text darunter ruhig sitzt.
    private var illustrationFade: some View {
        LinearGradient(
            stops: [
                .init(color: .black, location: 0.8),
                .init(color: .black.opacity(0), location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    // MARK: - Illustration je Szene

    @ViewBuilder
    private var illustration: some View {
        switch scene.id {
        case 0: PhonePosterWall(scheme: scheme)
        case 1: PhoneEpisodeStack(scheme: scheme)
        default: PhoneSportScene(scheme: scheme)
        }
    }

    // MARK: - Textblock

    private var textBlock: some View {
        VStack(alignment: .leading, spacing: Spacing.s12) {
            Text(scene.eyebrow)
                .font(TextRole.small.font)
                .tracking(TextRole.smallTracking)
                .foregroundStyle(scene.eyebrowTint.color(for: scheme))

            // Zwei Zeilen als VStack statt verketteter Text-Views mit Zeilenumbruch (ab iOS 26
            // deprecated). Seit N5 stehen beide Zeilen in Text primär, Amber gehört dem Knopf.
            VStack(alignment: .leading, spacing: 0) {
                Text(scene.titleLead)
                Text(scene.titleAccent)
            }
            .foregroundStyle(OnboardingPalette.text(scheme))
            .font(TextRole.display.font)
            .minimumScaleFactor(TextRole.displayMinimumScaleFactor)
            .fixedSize(horizontal: false, vertical: true)

            Text(scene.subtitlePhone)
                .font(TextRole.description.font)
                .foregroundStyle(OnboardingPalette.secondary(scheme))
                .fixedSize(horizontal: false, vertical: true)

            OnboardingPageDots(count: total, active: currentIndex, scheme: scheme)
                .frame(maxWidth: .infinity)
                .padding(.top, Spacing.s8)

            Button(action: onPrimary) {
                Text(scene.primaryButtonTitle)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.leinwandPrimary)
        }
    }
}

/// Seiten-Punkte wie auf der Start-Bühne: neutral in Text primär, der aktive Punkt als längere
/// Pille, die übrigen blasser. Kein Amber.
struct OnboardingPageDots: View {
    let count: Int
    let active: Int
    let scheme: ColorScheme

    var body: some View {
        HStack(spacing: Spacing.s8) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(i == active
                          ? OnboardingPalette.text(scheme)
                          : OnboardingPalette.text(scheme).opacity(0.45))
                    .frame(width: i == active ? Spacing.s24 : Spacing.s8, height: Spacing.s8)
            }
        }
        .accessibilityElement()
        // String-Interpolation (nicht Int) → Lookup-Schlüssel „Seite %@ von %@" deckt sich mit der
        // statischen Extraktion (`localization_key` normalisiert jede Interpolation auf %@).
        .accessibilityLabel(Text("Seite \(String(active + 1)) von \(count.formatted())"))
    }
}

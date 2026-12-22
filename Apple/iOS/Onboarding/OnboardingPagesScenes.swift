import SwiftUI
import IPTVDesignSystem

/// iPhone-/iPad-Illustrationen der drei Onboarding-Seiten (ausgelagert aus `OnboardingPagesView`,
/// file_length). Poster-Wand, Episoden-Stapel mit Countdown-Ring und Live-Matchkarte mit
/// Speed-Streaks — Maße aus dem Design-Handoff „Canvas-4" (13e–g hell / 12d–f dunkel), Farben seit
/// B-898 R10a-8 (N4) aus den Rollen der Leinwand. Die Maße der Grafik stehen als benannte
/// Illustrations-Ausnahmen (`raster-ausnahme: Illustration`); die Szenen sind für VoiceOver ausgeblendet.

/// Schwebende Poster-Wand in leichter Perspektive (Szene 1 · Filme).
struct PhonePosterWall: View {
    let scheme: ColorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var float = false

    private var shadow: Color { scheme == .dark ? .black.opacity(0.6) : .black.opacity(0.18) }

    var body: some View {
        HStack(spacing: Spacing.s16) {
            column(gradients: [0, 1], highlight: nil, offset: 12, duration: 12)
            column(gradients: [4, 5], highlight: 0, offset: -14, duration: 14)
            column(gradients: [6, 8], highlight: nil, offset: 8, duration: 11)
        }
        .rotation3DEffect(.degrees(-14), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
        .frame(height: 430) // raster-ausnahme: Illustration, Höhe der Bühne (N4)
        .accessibilityHidden(true)
        .onAppear { float = true }
    }

    private func column(gradients: [Int], highlight: Int?, offset: CGFloat, duration: Double) -> some View {
        VStack(spacing: Spacing.s12) {
            ForEach(Array(gradients.enumerated()), id: \.offset) { pair in
                OnboardingPosterCard(
                    width: highlight == pair.offset ? 114 : 104,
                    height: highlight == pair.offset ? 171 : 156,
                    gradient: OnboardingPosterGradients.all[pair.element],
                    highlighted: highlight == pair.offset,
                    cornerRadius: Radius.touch.card,
                    shadowColor: shadow
                )
            }
        }
        .offset(y: float && !reduceMotion ? offset : 0)
        .animation(reduceMotion ? nil : .easeInOut(duration: duration).repeatForever(autoreverses: true), value: float)
    }
}

/// Gestaffelter Episoden-Stapel mit „Nächste Folge"-Countdown-Ring (Szene 2 · Serien).
struct PhoneEpisodeStack: View {
    let scheme: ColorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var float = false

    var body: some View {
        ZStack {
            OnboardingPosterCard(width: 260, height: 146, gradient: OnboardingPosterGradients.all[5],
                                 cornerRadius: Radius.touch.card, shadowColor: shadow)
                .opacity(0.4).scaleEffect(0.88).offset(x: 6, y: -96)
            OnboardingPosterCard(width: 280, height: 158, gradient: OnboardingPosterGradients.all[6],
                                 cornerRadius: Radius.touch.card, shadowColor: shadow)
                .opacity(0.65).scaleEffect(0.94).offset(x: -8, y: -18)

            featuredCard
                .offset(y: float && !reduceMotion ? 8 : 0)
                .animation(reduceMotion ? nil : .easeInOut(duration: 10).repeatForever(autoreverses: true), value: float)
                .offset(y: 78)
        }
        .frame(height: 430) // raster-ausnahme: Illustration
        .accessibilityHidden(true)
        .onAppear { float = true }
    }

    private var shadow: Color { scheme == .dark ? .black.opacity(0.7) : .black.opacity(0.22) }

    private var featuredCard: some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: Radius.touch.surface, style: .continuous)
                .fill(OnboardingPosterGradients.all[3])
                .overlay {
                    RoundedRectangle(cornerRadius: Radius.touch.surface, style: .continuous)
                        .strokeBorder(DesignTokens.primaryText(for: scheme), lineWidth: 3)
                }
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [.clear, DesignTokens.background(for: scheme).opacity(0.75)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 64) // raster-ausnahme: Illustration
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .clipShape(RoundedRectangle(cornerRadius: Radius.touch.surface, style: .continuous))
                }
                .frame(width: 320, height: 180) // raster-ausnahme: Illustration
                .shadow(color: shadow, radius: 26, y: 14)

            VStack(alignment: .leading, spacing: Spacing.s8) {
                Text(verbatim: "S02 E07")
                    .font(.system(size: 15, weight: .heavy)) // raster-ausnahme: Illustration
                    .foregroundStyle(OnboardingPalette.text(scheme))
                ProgressCapsule(fraction: 0.82, width: 292, track: OnboardingPalette.text(scheme).opacity(0.18))
            }
            .padding(Spacing.s12)

            HStack(spacing: Spacing.s8) {
                OnboardingCountdownRing(size: 30)
                Text("Nächste Folge")
                    .font(.system(size: 12, weight: .bold)) // raster-ausnahme: Illustration
                    // Die Kapsel ist immer dunkel, die Schrift deshalb Text primär des dunklen Modus.
                    .foregroundStyle(DesignTokens.primaryText(for: .dark))
            }
            .padding(.horizontal, Spacing.s12).padding(.vertical, Spacing.s8)
            .background(.black.opacity(0.7), in: Capsule())
            .padding(Spacing.s12)
            .frame(width: 320, height: 180, alignment: .topTrailing) // raster-ausnahme: Illustration
        }
        .frame(width: 320, height: 180) // raster-ausnahme: Illustration
    }
}

/// Live-Matchkarte mit Speed-Streaks (Szene 3 · Live-Sport).
struct PhoneSportScene: View {
    let scheme: ColorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var float = false

    var body: some View {
        ZStack(alignment: .top) {
            OnboardingSpeedStreaks(
                streaks: [
                    .init(y: 50, width: 220, thickness: 3, color: streakColor(0), duration: 2.6, delay: 0),
                    .init(y: 130, width: 160, thickness: 2, color: DesignTokens.statusRed(for: scheme).opacity(0.45), duration: 2.1, delay: 0.4),
                    .init(y: 260, width: 260, thickness: 2, color: streakColor(1), duration: 3.1, delay: 0.9)
                ],
                travel: 420
            )
            .frame(height: 430) // raster-ausnahme: Illustration, Höhe der Bühne (N4)

            matchCard
                .offset(y: float && !reduceMotion ? 8 : 0)
                .animation(reduceMotion ? nil : .easeInOut(duration: 12).repeatForever(autoreverses: true), value: float)
                .padding(.top, 42) // raster-ausnahme: Illustration, Lage der Karte (N4)
                .padding(.horizontal, Spacing.s8)
        }
        .frame(height: 430) // raster-ausnahme: Illustration, Höhe der Bühne (N4)
        .accessibilityHidden(true)
        .onAppear { float = true }
    }

    private func streakColor(_ i: Int) -> Color {
        [DesignTokens.accent(for: scheme).opacity(0.55), DesignTokens.primaryText(for: scheme).opacity(0.3)][i]
    }

    private var cardBackground: Color { DesignTokens.elevatedBackground(for: scheme) }

    private var matchCard: some View {
        VStack(spacing: Spacing.s12) {
            HStack(spacing: Spacing.s12) {
                RoundedRectangle(cornerRadius: Radius.touch.medium, style: .continuous)
                    .fill(OnboardingPosterGradients.all[1])
                    .frame(width: 34, height: 34) // raster-ausnahme: Illustration, Senderkachel (N4)
                    // raster-ausnahme: Illustration
                    .overlay(Text(verbatim: "M").font(.system(size: 13, weight: .heavy)).foregroundStyle(OnboardingPalette.secondary(scheme)))
                Text(verbatim: "MATCH HD")
                    .font(.system(size: 15, weight: .bold)) // raster-ausnahme: Illustration
                    .foregroundStyle(OnboardingPalette.text(scheme))
                Spacer()
                OnboardingLiveBadge(fontSize: 12)
            }

            HStack(alignment: .firstTextBaseline, spacing: Spacing.s12) {
                // raster-ausnahme: Illustration
                Text(verbatim: "TEAM A").font(.system(size: 18, weight: .bold)).foregroundStyle(OnboardingPalette.secondary(scheme))
                    .lineLimit(1).fixedSize()
                // raster-ausnahme: Illustration
                Text(verbatim: "2 : 1").font(.system(size: 46, weight: .heavy)).foregroundStyle(OnboardingPalette.text(scheme))
                    .lineLimit(1).fixedSize()
                // raster-ausnahme: Illustration
                Text(verbatim: "TEAM B").font(.system(size: 18, weight: .bold)).foregroundStyle(OnboardingPalette.secondary(scheme))
                    .lineLimit(1).fixedSize()
                Spacer()
                Text(verbatim: "89′")
                    .lineLimit(1).fixedSize()
                    .font(.system(size: 15, weight: .heavy)) // raster-ausnahme: Illustration
                    .foregroundStyle(scene3AccentText)
                    .padding(.horizontal, Spacing.s12).padding(.vertical, Spacing.s4)
                    .background(scene3AccentFill, in: Capsule())
            }

            VStack(alignment: .leading, spacing: Spacing.s8) {
                ProgressCapsule(fraction: 0.91, width: 300, track: OnboardingPalette.text(scheme).opacity(0.1))
                Text("Topspiel · seit 20:30 · danach: Highlights")
                    .font(.system(size: 12)) // raster-ausnahme: Illustration
                    .foregroundStyle(OnboardingPalette.muted(scheme))
            }
        }
        .padding(Spacing.s16)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: Radius.touch.surface, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Radius.touch.surface, style: .continuous)
                .strokeBorder(DesignTokens.separator(for: scheme))
        }
        .shadow(color: scheme == .dark ? .black.opacity(0.6) : .black.opacity(0.14), radius: 24, y: 12)
    }

    private var scene3AccentText: Color { DesignTokens.accent(for: scheme) }
    private var scene3AccentFill: Color { DesignTokens.actionFill.opacity(0.16) }
}

/// Fortschritts-Pille (Akzent auf gedämpftem Track) — wiederkehrend in Serien- und Sport-Karte.
struct ProgressCapsule: View {
    let fraction: CGFloat
    let width: CGFloat
    var track: Color = .white.opacity(0.22)
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(track).frame(width: width, height: Spacing.progressBar)
            Capsule().fill(DesignTokens.accent(for: scheme)).frame(width: width * fraction, height: Spacing.progressBar)
        }
    }
}

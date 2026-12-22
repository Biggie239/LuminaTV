import SwiftUI
import IPTVDesignSystem

/// tvOS-Illustrationen der drei Onboarding-Szenen (ausgelagert aus `OnboardingStoryboardView`,
/// file_length). Jede Szene füllt den rechten Bildbereich; die Textbühne links liegt separat in der
/// Storyboard-Shell. Maße stammen aus dem Design-Handoff „Canvas-4" (13a/12a–c), Farben seit
/// B-898 R10b-1 aus den Rollen der Leinwand. Die festen Grafikmaße tragen `raster-ausnahme:
/// Illustration`; alle Szenen sind für VoiceOver ausgeblendet.

/// Eine Spalte der schwebenden Poster-Wand — als Struct statt Tupel (SwiftLint `large_tuple`).
private struct PosterColumn {
    let gradients: [Int]
    let highlight: Int?
    let top: CGFloat
    let offset: CGFloat
    let duration: Double
}

/// Schwebende Poster-Wand in Perspektive (Szene 1 · Filme) — drei Spalten à drei Poster.
struct TVPosterWall: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var float = false

    private let columns: [PosterColumn] = [
        PosterColumn(gradients: [0, 1, 2], highlight: nil, top: 110, offset: 22, duration: 12),
        PosterColumn(gradients: [3, 4, 5], highlight: 1, top: -20, offset: -26, duration: 14),
        PosterColumn(gradients: [6, 7, 8], highlight: nil, top: 70, offset: 18, duration: 11)
    ]

    private var shadow: Color { scheme == .dark ? .black.opacity(0.6) : .black.opacity(0.18) }

    var body: some View {
        HStack(spacing: Spacing.s32) {
            ForEach(Array(columns.enumerated()), id: \.offset) { entry in
                let column = entry.element
                VStack(spacing: Spacing.s24) {
                    ForEach(Array(column.gradients.enumerated()), id: \.offset) { poster in
                        let isHighlight = column.highlight == poster.offset
                        OnboardingPosterCard(
                            width: isHighlight ? 250 : 230,
                            height: isHighlight ? 375 : 345,
                            gradient: OnboardingPosterGradients.all[poster.element],
                            highlighted: isHighlight,
                            cornerRadius: Radius.tv.card,
                            shadowColor: shadow
                        )
                    }
                }
                .padding(.top, column.top)
                .offset(y: float && !reduceMotion ? column.offset : 0)
                .animation(
                    reduceMotion ? nil : .easeInOut(duration: column.duration).repeatForever(autoreverses: true),
                    value: float
                )
            }
        }
        .rotation3DEffect(.degrees(-17), axis: (x: 0, y: 1, z: 0), perspective: 0.55)
        .frame(width: 900, height: 1000) // raster-ausnahme: Illustration, Bühne Poster-Wand (N4)
        .accessibilityHidden(true)
        .onAppear { float = true }
    }
}

/// Gestaffelter Episoden-Stapel mit „Nächste Folge"-Countdown-Ring (Szene 2 · Serien).
struct TVEpisodeStack: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var float = false

    private var shadow: Color { scheme == .dark ? .black.opacity(0.7) : .black.opacity(0.22) }

    var body: some View {
        ZStack {
            episodeGhost(text: "S02 E05", gradient: 5, scale: 0.86, opacity: 0.4, offset: CGSize(width: 120, height: -230))
            episodeGhost(text: "S02 E06", gradient: 6, scale: 0.93, opacity: 0.65, offset: CGSize(width: 40, height: -70))

            featuredCard
                .offset(y: float && !reduceMotion ? 12 : 0)
                .animation(reduceMotion ? nil : .easeInOut(duration: 10).repeatForever(autoreverses: true), value: float)
                .offset(y: 160)
        }
        .frame(width: 840, height: 820) // raster-ausnahme: Illustration, Bühne Episoden-Stapel (N4)
        .accessibilityHidden(true)
        .onAppear { float = true }
    }

    private func episodeGhost(text: String, gradient: Int, scale: CGFloat, opacity: Double, offset: CGSize) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s16) {
            OnboardingPosterCard(
                width: 560,
                height: 315,
                gradient: OnboardingPosterGradients.all[gradient],
                cornerRadius: Radius.tv.card,
                shadowColor: shadow
            )
            Text(text)
                .font(TextRole.meta.font.weight(.bold))
                .foregroundStyle(OnboardingPalette.secondary(scheme))
        }
        .scaleEffect(scale)
        .opacity(opacity)
        .offset(offset)
    }

    private var featuredCard: some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: Radius.tv.surface, style: .continuous)
                .fill(OnboardingPosterGradients.all[3])
                .overlay {
                    RoundedRectangle(cornerRadius: Radius.tv.surface, style: .continuous)
                        .strokeBorder(DesignTokens.primaryText(for: scheme), lineWidth: 6)
                }
                .overlay(alignment: .bottom) {
                    LinearGradient(
                        colors: [.clear, DesignTokens.background(for: scheme).opacity(0.75)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 110) // raster-ausnahme: Illustration, Auslauf Episodenkarte (N4)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.tv.surface, style: .continuous))
                }
                .frame(width: 600, height: 338) // raster-ausnahme: Illustration, Episodenkarte (N4)
                .shadow(color: shadow, radius: 45, y: 22)

            VStack(alignment: .leading, spacing: Spacing.s12) {
                Text(verbatim: "S02 E07")
                    .font(TextRole.lineTitle.font.weight(.heavy))
                    .foregroundStyle(OnboardingPalette.text(scheme))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(OnboardingPalette.text(scheme).opacity(0.18))
                        .frame(width: 552, height: Spacing.progressBarTV) // raster-ausnahme: Illustration
                    Capsule()
                        .fill(DesignTokens.accent(for: scheme))
                        .frame(width: 552 * 0.82, height: Spacing.progressBarTV) // raster-ausnahme: Illustration
                }
            }
            .padding(Spacing.s24)

            HStack(spacing: Spacing.s16) {
                OnboardingCountdownRing(size: 56)
                Text("Nächste Folge")
                    .font(TextRole.meta.font.weight(.bold))
                    // Die Kapsel ist immer dunkel, die Schrift deshalb Text primär des dunklen Modus.
                    .foregroundStyle(DesignTokens.primaryText(for: .dark))
            }
            .padding(.horizontal, Spacing.s24)
            .padding(.vertical, Spacing.s12)
            .background(.black.opacity(0.7), in: Capsule())
            .padding(Spacing.s24)
            .frame(width: 600, height: 338, alignment: .topTrailing) // raster-ausnahme: Illustration
        }
        .frame(width: 600, height: 338) // raster-ausnahme: Illustration
    }
}

/// Live-Matchkarte mit Speed-Streaks und Sender-/Favoritenleiste (Szene 3 · Live-Sport).
struct TVSportCard: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var float = false

    var body: some View {
        ZStack(alignment: .top) {
            OnboardingSpeedStreaks(
                streaks: [
                    .init(y: 60, width: 600, thickness: 5, color: streak(0), duration: 2.6, delay: 0),
                    .init(y: 200, width: 420, thickness: 3, color: DesignTokens.statusRed(for: scheme).opacity(0.45), duration: 2.1, delay: 0.5),
                    .init(y: 420, width: 700, thickness: 4, color: streak(1), duration: 3.1, delay: 1.0)
                ],
                travel: 900
            )
            .frame(width: 900, height: 900) // raster-ausnahme: Illustration, Speed-Streaks (N4)

            VStack(spacing: Spacing.s24) {
                matchCard
                zappingRow
            }
            .frame(width: 640) // raster-ausnahme: Illustration, Matchkarte (N4)
            .offset(y: float && !reduceMotion ? 14 : 0)
            .animation(reduceMotion ? nil : .easeInOut(duration: 12).repeatForever(autoreverses: true), value: float)
            .padding(.top, 180) // raster-ausnahme: Illustration, Lage der Matchkarte (N4)
        }
        .frame(width: 900, height: 1000) // raster-ausnahme: Illustration, Sportbühne (N4)
        .accessibilityHidden(true)
        .onAppear { float = true }
    }

    private func streak(_ i: Int) -> Color {
        [DesignTokens.accent(for: scheme).opacity(0.55), DesignTokens.primaryText(for: scheme).opacity(0.3)][i]
    }

    private var cardBackground: Color { DesignTokens.elevatedBackground(for: scheme) }

    private var matchCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: Spacing.s16) {
                RoundedRectangle(cornerRadius: Radius.tv.medium, style: .continuous)
                    .fill(OnboardingPosterGradients.all[1])
                    .frame(width: 58, height: 58) // raster-ausnahme: Illustration, Senderkachel (N4)
                    .overlay(
                        Text(verbatim: "M")
                            .font(.system(size: 22, weight: .heavy)) // raster-ausnahme: Illustration
                            .foregroundStyle(OnboardingPalette.text(scheme))
                    )
                Text(verbatim: "MATCH HD")
                    .font(TextRole.lineTitle.font.weight(.bold))
                    .foregroundStyle(OnboardingPalette.text(scheme))
                Spacer()
                OnboardingLiveBadge(fontSize: 22)
            }

            HStack(alignment: .firstTextBaseline, spacing: Spacing.s16) {
                Text(verbatim: "TEAM A")
                    .font(.system(size: 34, weight: .bold)) // raster-ausnahme: Illustration
                    .foregroundStyle(OnboardingPalette.secondary(scheme))
                    .lineLimit(1).fixedSize()
                Text(verbatim: "2 : 1")
                    .font(.system(size: 88, weight: .heavy)) // raster-ausnahme: Illustration
                    .foregroundStyle(OnboardingPalette.text(scheme))
                    .lineLimit(1).fixedSize()
                Text(verbatim: "TEAM B")
                    .font(.system(size: 34, weight: .bold)) // raster-ausnahme: Illustration
                    .foregroundStyle(OnboardingPalette.secondary(scheme))
                    .lineLimit(1).fixedSize()
                Spacer()
                Text(verbatim: "89′")
                    .lineLimit(1).fixedSize()
                    .font(TextRole.lineTitle.font.weight(.heavy))
                    .foregroundStyle(DesignTokens.accent(for: scheme))
                    .padding(.horizontal, Spacing.s16)
                    .padding(.vertical, Spacing.s8)
                    .background(DesignTokens.actionFill.opacity(0.16), in: Capsule())
            }
            .padding(.top, Spacing.s24)

            VStack(alignment: .leading, spacing: Spacing.s12) {
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(OnboardingPalette.text(scheme).opacity(0.12))
                        .frame(height: Spacing.progressBarTV)
                    Capsule()
                        .fill(DesignTokens.accent(for: scheme))
                        .frame(width: 540 * 0.91, height: Spacing.progressBarTV) // raster-ausnahme: Illustration
                }
                Text("Topspiel der Woche · seit 20:30 · danach: Highlights")
                    .font(TextRole.meta.font)
                    .foregroundStyle(OnboardingPalette.muted(scheme))
            }
            .padding(.top, Spacing.s24)
        }
        .padding(Spacing.s32)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: Radius.tv.surface, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Radius.tv.surface, style: .continuous)
                .strokeBorder(DesignTokens.separator(for: scheme))
        }
        .shadow(color: scheme == .dark ? .black.opacity(0.6) : .black.opacity(0.14), radius: 40, y: 20)
    }

    private var zappingRow: some View {
        HStack(spacing: Spacing.s16) {
            // Senderleiste als Illustration — die Texte nennen die neuen Links/Rechts-Gesten.
            zapChip("LIGA HD", active: false)
            zapChip("MATCH HD", active: true)
            zapChip("ARENA", active: false)
            zapChip("TOPSPORT", active: false)
        }
    }

    private func zapChip(_ title: String, active: Bool) -> some View {
        Text(title)
            .font(.system(size: active ? 21 : 20, weight: active ? .heavy : .bold)) // raster-ausnahme: Illustration
            .foregroundStyle(active ? DesignTokens.background(for: scheme) : OnboardingPalette.muted(scheme))
            .frame(width: active ? 126 : 118, height: active ? 78 : 72) // raster-ausnahme: Illustration, Senderchip (N4)
            .background(
                active ? DesignTokens.primaryText(for: scheme) : DesignTokens.chipFill(for: scheme),
                in: RoundedRectangle(cornerRadius: Radius.tv.medium, style: .continuous)
            )
            .overlay {
                if !active {
                    RoundedRectangle(cornerRadius: Radius.tv.medium, style: .continuous)
                        .strokeBorder(DesignTokens.separator(for: scheme))
                }
            }
    }
}

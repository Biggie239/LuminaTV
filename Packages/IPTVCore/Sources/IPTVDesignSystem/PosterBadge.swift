import SwiftUI

/// Abzeichen auf Plakaten und Querkarten (LIVE, NEU, Wertung, Rang, Favorit) — B-898 R2, Plan 6.3:
/// **deckende kleine Flächen statt Glas**, Radius „klein“ (4; Apple TV 8), kein Amber (Plan 3: Amber
/// ist Aktion und Fortschritt, nie Abzeichen), keine Unschärfe und kein Material je Zelle (Plan 9).
///
/// Die Fläche ist unabhängig vom Modus, weil das Abzeichen auf wechselndem Bildinhalt steht: dunkle
/// deckende Fläche mit hellem Text (16,3:1), NEU invertiert (heller Grund, dunkler Text). Die Zahlen
/// kommen aus den getesteten Rollen `DesignTokens.background(for:)` und `primaryText(for:)`.
/// Der Zustand steht zusätzlich im Text oder Symbol, nie nur in der Farbe. Abzeichen sind rein
/// dekorativ: Das Karten-Label trägt die Auskunft, deshalb sind sie für VoiceOver stumm.
public struct PosterBadge: View {
    public enum Kind: Equatable, Sendable {
        /// Roter Punkt plus „LIVE“.
        case live
        /// „NEU“ — invertiert (heller Grund).
        case new
        /// Wertung, fertig formatiert vom Aufrufer, mit Stern.
        case rating(String)
        /// Rangziffer der Trend-Reihen.
        case rank(String)
        /// Favoriten-Stern, ohne Text.
        case favorite
    }

    public let kind: Kind

    public init(_ kind: Kind) {
        self.kind = kind
    }

    public var body: some View {
        content
            // Gedeckelt wie bisher: Das Abzeichen sitzt auf einem schmalen Plakat. Bis
            // `accessibility1` wächst es mit, danach bleibt es stehen.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .padding(.horizontal, CardMetrics.badgePadding.horizontal)
            .padding(.vertical, CardMetrics.badgePadding.vertical)
            .background(surface, in: .rect(cornerRadius: CardMetrics.badgeRadius, style: .continuous))
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }

    private var surface: Color {
        switch kind {
        case .new: DesignTokens.primaryText(for: .dark)
        case .live, .rating, .rank, .favorite: DesignTokens.background(for: .dark)
        }
    }

    private var foreground: Color {
        switch kind {
        case .new: DesignTokens.background(for: .dark)
        case .live, .rating, .rank, .favorite: DesignTokens.primaryText(for: .dark)
        }
    }

    private var font: Font {
        TextRole.mini.font.weight(.heavy)
    }

    @ViewBuilder
    private var content: some View {
        switch kind {
        case .live:
            HStack(spacing: Spacing.s4) {
                Circle()
                    .fill(DesignTokens.liveRed)
                    .frame(width: dotSize, height: dotSize)
                // **Host-Lokalisierungsvertrag (B-808):** `IPTVDesignSystem` liefert keine String-
                // Kataloge. LIVE und NEU liegen in `Apple/Shared/Localizable.xcstrings`, deshalb
                // bewusst `bundle: .main`, nicht `#bundle`.
                Text("LIVE", bundle: .main)
                    .font(font)
                    .tracking(TextRole.smallTracking)
                    .foregroundStyle(foreground)
            }
        case .new:
            Text("NEU", bundle: .main)
                .font(font)
                .tracking(TextRole.smallTracking)
                .foregroundStyle(foreground)
        case .rating(let text):
            HStack(spacing: Spacing.s4) {
                Image(systemName: "star.fill")
                    .font(font)
                    .foregroundStyle(DesignTokens.secondaryText(for: .dark))
                Text(text)
                    .font(font)
                    .foregroundStyle(foreground)
            }
        case .rank(let text):
            Text(text)
                .font(font)
                .foregroundStyle(foreground)
        case .favorite:
            Image(systemName: "star.fill")
                .font(font)
                .foregroundStyle(foreground)
        }
    }

    /// Statuspunkt der LIVE-Marke (Vielfaches von 4 ginge über die Textzeile hinaus).
    private var dotSize: CGFloat { CardMetrics.isTV ? Spacing.s12 : Spacing.s8 }
}

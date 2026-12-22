import SwiftUI

/// **Radio-Abzeichen** (B-893 Teil 3): neutrale Kapsel mit Radio-Symbol und dem Wort „Radio",
/// hinter dem Sendernamen in Senderzeilen und in der Senderwahl des Players.
///
/// **Neutral mit Absicht** (Nutzerentscheid 2026-11-16): Amber steht in der App für Fortschritt,
/// Rot für LIVE/LÄUFT — das Abzeichen nimmt deshalb nur die Chip-Tokens des Design-Systems
/// (`chipFill`, `separator`, `primaryText`), in Hell und Dunkel. Das Symbol (`radio`) ist ein
/// anderes als das des LiveTV-Tabs (`dot.radiowaves.left.and.right`).
///
/// **Ab Bedienungshilfe-Textgrößen nur das Symbol:** Das Wort würde dort die Namensspalte
/// verdrängen; die Information steht ohnehin in der Ansage der Zeile.
///
/// **Für VoiceOver versteckt** — die Zeile sagt „Radio" direkt nach dem Sendernamen an
/// (in der App, `String(localized: "Radio")`); ein eigenes Element wäre doppelt.
///
/// **Host-Lokalisierungsvertrag** wie bei LIVE/NEU (`ContentPosterCard`): `IPTVDesignSystem`
/// liefert keine String-Kataloge, „Radio" liegt in `Apple/Shared/Localizable.xcstrings`; deshalb
/// `bundle: .main`.
public struct RadioBadge: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init() {}

    /// Ob statt der Kapsel nur das Symbol erscheint — eine Regel, die ein Test festhalten kann.
    public static func showsTextLabel(for size: DynamicTypeSize) -> Bool {
        !size.isAccessibilitySize
    }

    /// Innenabstand der Kapsel auf der Skala (R12 F3a/F3b): iPhone/iPad 7 zu 8 und 3 zu 4, Apple TV nach der
    /// Regel „nie unter 8“ 7 zu 8 und 3 zu 8.
    #if os(tvOS)
    private static let horizontalPadding = Spacing.s8
    private static let verticalPadding = Spacing.s8
    #else
    private static let horizontalPadding = Spacing.s8
    private static let verticalPadding = Spacing.s4
    #endif

    public var body: some View {
        HStack(spacing: Spacing.s4) {
            Image(systemName: "radio")
                .font(.caption2.weight(.semibold))
            if Self.showsTextLabel(for: dynamicTypeSize) {
                Text("Radio", bundle: .main)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
            }
        }
        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
        .padding(.horizontal, Self.horizontalPadding)
        .padding(.vertical, Self.verticalPadding)
        .background(DesignTokens.chipFill(for: colorScheme), in: Capsule())
        .overlay(Capsule().stroke(DesignTokens.separator(for: colorScheme), lineWidth: 1))
        .fixedSize()
        .accessibilityHidden(true)
    }
}

/// Nur das Symbol, ohne Kapsel — für das EPG-Raster, wo die Senderspalte schmal ist
/// (B-893 Teil 3). Wie `RadioBadge` für VoiceOver versteckt; die Ansage trägt die Spur.
public struct RadioGlyph: View {
    @Environment(\.colorScheme) private var colorScheme

    public init() {}

    public var body: some View {
        Image(systemName: "radio")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .accessibilityHidden(true)
    }
}

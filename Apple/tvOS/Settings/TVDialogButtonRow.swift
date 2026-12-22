import SwiftUI
import IPTVDesignSystem

/// Knopfreihe aller Vollbild-Dialoge auf dem Apple TV (B-898 R10 E8a, N2/N7): neutrale Sekundärknöpfe
/// (`TVDialogButtonStyle`, Kapsel 64 pt), alle gleich breit, am längsten Text ausgerichtet, mindestens 340 pt.
/// Die Breitenregel steht in `DialogButtonLayout`.
///
/// Reihenfolge und Vorfokus bleiben bei jedem Dialog wie sie waren (N10): Die Hierarchie entsteht nur
/// über Reihenfolge und Vorfokus, nie über Farbe oder Größe. Die Knöpfe tragen `TVDialogButtonStyle`
/// (Aussehen von `.leinwandSecondary`, ohne feste Höhe), damit die Beschriftung nie schrumpft.
///
/// ```swift
/// TVDialogButtonRow {
///     Button(action: …) { DialogButtonLabel(title: "Fertig") }
///         .tvDialogButtonStyle(on: .floor)
/// }
/// ```
struct TVDialogButtonRow<Content: View>: View {
    @ViewBuilder let content: Content
    var stacked: Bool
    var spacing: CGFloat

    /// - Parameters:
    ///   - stacked: Die Knöpfe stehen immer untereinander (gleiche Breite), auch wenn sie nebeneinander passten. Nur für
    ///     Seiten mit senkrechtem Fokusweg (Reset-Flächen, N10).
    ///   - spacing: Abstand der Knöpfe, Vorgabe `Spacing.s24`.
    init(stacked: Bool = false, spacing: CGFloat = Spacing.s24, @ViewBuilder content: () -> Content) {
        self.stacked = stacked
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        DialogButtonLayout(spacing: spacing, forcesVertical: stacked) { content }
    }
}

/// Dialogknopf-Stil (E8, N7): das Aussehen von `.leinwandSecondary` (Fläche `chipFill`, Kapsel, Fokusring) plus der
/// Rand `controlOutline`, wenn die Fläche allein nicht trägt (`DialogButtonLayout.showsOutline`: ohne Fokus, hell oder
/// auf einer Karte). Ein eigener Stil, weil der Rand **Fokus und Untergrund kennen** muss: Als äußeres Overlay überdeckte
/// er den Fokusring, und auf einer Karte (`elevatedBackground` = `chipFill`) wäre die Kapsel sonst unsichtbar (Plan 3.6).
///
/// **Warum kein Aufruf von `SecondaryActionButtonStyle().makeBody`:** Ein von Hand erzeugter Stil hat keine Umgebung
/// (`isFocused`, `isEnabled`, `colorScheme` lesen dann Vorgabewerte); der Fokusring bliebe aus. Der Stil im Paket bleibt
/// unverändert, die Maße und Rollen sind dieselben (`labelColor`, `iptvTvFocusRing`, 64 pt Mindesthöhe).
struct TVDialogButtonStyle: ButtonStyle {
    /// Worauf der Knopf steht: Boden der Seite oder eine Karte mit der Fläche `elevatedBackground`.
    enum Placement {
        case floor
        case card
    }

    var placement: Placement = .floor

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(TextRole.lineTitle.font)
            .foregroundStyle(SecondaryActionButtonStyle.labelColor(isEnabled: isEnabled, scheme: colorScheme))
            .padding(.horizontal, Spacing.s32)
            .frame(minHeight: ControlMetrics.tv.buttonHeight)
            .background(
                configuration.isPressed
                    ? DesignTokens.surface2(for: colorScheme)
                    : DesignTokens.chipFill(for: colorScheme),
                in: Capsule()
            )
            .overlay {
                if DialogButtonLayout.showsOutline(
                    isLight: colorScheme == .light, onCard: placement == .card, isFocused: isFocused
                ) {
                    Capsule()
                        .strokeBorder(DesignTokens.controlOutline(for: colorScheme), lineWidth: Spacing.hairlineTV)
                        .allowsHitTesting(false)
                }
            }
            .iptvTvFocusRing(Capsule(), isFocused: isFocused, scheme: colorScheme)
            .contentShape(Capsule())
    }
}

extension View {
    /// Stil der Dialogknöpfe (`TVDialogButtonStyle`). `placement` nennt den Untergrund: `.floor` auf dem Boden der Seite,
    /// `.card` in einer Karte mit der Fläche `elevatedBackground`.
    func tvDialogButtonStyle(on placement: TVDialogButtonStyle.Placement = .floor) -> some View {
        buttonStyle(TVDialogButtonStyle(placement: placement))
    }
}

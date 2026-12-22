import SwiftUI

/// Zerlegt die Überschrift einer Startseiten-Reihe in Titel und Untertitel (B-965). Entdecken-Reihen
/// tragen die Quell-Kategorie als „<Titel> · <Kategorie>“; Reihentitel und „Alle anzeigen“-Kachel
/// lesen dieselbe Aufteilung. Ohne Trenner steht der ganze Text im Titel.
public struct RailLabelParts: Equatable, Sendable {
    public let title: String
    public let subtitle: String?

    public init(label: String) {
        // Nur der erste Trenner zählt: Auch ein Kategoriename darf „ · “ enthalten.
        if let separator = label.range(of: " · ") {
            title = String(label[..<separator.lowerBound])
            subtitle = String(label[separator.upperBound...])
        } else {
            title = label
            subtitle = nil
        }
    }
}

/// Letzte Kachel einer Startseiten-Reihe (B-965, Nutzerentscheide 2026-12-11 für die Apple TV und
/// 2026-12-17 für iPhone und iPad): öffnet die Reihenübersicht; die Reihenüberschrift ist reiner
/// Text. Dieselbe Bildgröße wie die Karten der Reihe (Plakat oder Querkarte), Fläche 2 und Radius
/// der Karten, Symbol und Beschriftung mittig. Auf der Apple TV liegt der Fokusring der Karten darum.
public struct RailSeeAllTile: View {
    public let title: String
    public let subtitle: String?
    public let size: CGSize
    public let onSelect: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    public init(title: String, subtitle: String? = nil, size: CGSize, onSelect: @escaping () -> Void) {
        self.title = title
        self.subtitle = subtitle
        self.size = size
        self.onSelect = onSelect
    }

    public var body: some View {
        #if os(tvOS)
        button.buttonStyle(.iptvTvFocus(cornerRadius: CardMetrics.radius))
        #else
        button.buttonStyle(.plain)
        #endif
    }

    private var button: some View {
        let shape = RoundedRectangle(cornerRadius: CardMetrics.radius, style: .continuous)
        return Button(action: onSelect) {
            VStack(spacing: Spacing.s16) {
                Image(systemName: "chevron.right.circle")
                    .font(TextRole.rowTitle.font)
                    .accessibilityHidden(true)
                Text("Alle anzeigen")
                    .font(TextRole.meta.font.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
            // Die Kachel hat die feste Größe der Nachbarkarten; ihr Text wächst deshalb wie der
            // Kartentext bis zur ersten Bedienungshilfe-Stufe.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            .padding(Spacing.s16)
            .frame(width: size.width, height: size.height)
            .background(DesignTokens.surface2(for: colorScheme), in: shape)
            .contentShape(shape)
        }
        .accessibilityLabel(accessibilityLabel)
    }

    /// VoiceOver nennt die Reihe mit, sonst klingt jede Kachel gleich („Favoriten, alle anzeigen“).
    private var accessibilityLabel: Text {
        guard let subtitle else { return Text("\(String(title)), alle anzeigen") }
        return Text("\(String(title)), \(String(subtitle)), alle anzeigen")
    }
}

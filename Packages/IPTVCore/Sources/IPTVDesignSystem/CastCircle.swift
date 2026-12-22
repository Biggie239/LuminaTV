import SwiftUI

/// Initialen für den Rückfall des Besetzungskreises (B-898 R2, Plan 4.3). Reine Funktion: höchstens
/// zwei Buchstaben, erster Buchstabe des ersten und des letzten Wortes, in Großschreibung. Ein
/// einzelnes Wort liefert nur seinen ersten Buchstaben; leer oder nur Leerraum liefert nichts.
public enum CastInitials {
    /// Größte Schriftstufe der Initialen im festen Kreis: Der Kreis wächst nicht mit, also hören die Initialen
    /// hier auf zu wachsen — der Name daneben trägt die Information (B-898 R5b, Abnahmebefund).
    public static let largestTypeSize: DynamicTypeSize = .xxxLarge

    public static func initials(from name: String) -> String {
        let words = name.split(whereSeparator: { $0.isWhitespace || $0 == "-" })
            .map(String.init)
            .filter { !$0.isEmpty }
        guard let first = words.first?.first else { return "" }
        guard words.count > 1, let last = words.last?.first else {
            return String(first).uppercased()
        }
        return (String(first) + String(last)).uppercased()
    }
}

/// Besetzungskreis (1:1, Durchmesser aus `ControlMetrics.castCircle`: 56 · 64 · 120) mit Name
/// darunter (Plan 4.5/5.3, Rolle „Mini“). Ohne Bild stehen die Initialen auf Fläche 2 — Kreise sind
/// Platzhalter-Flächen (Plan 5.1), keine bunten Verläufe. Die Karte ist ein Element für VoiceOver
/// (Name, mit Rolle); das Bild und die Initialen sind stumm.
///
/// Auf den Detailseiten steht die **Rolle** unter dem Namen (B-898 R5b, Nutzerentscheid), der Durchmesser
/// kommt dort aus der Fensterbreite (`diameter`), und bei Bedienungshilfe-Größen steht der Kreis links
/// neben Name und Rolle (`Layout.row`, senkrechte Liste).
public struct CastCircle: View {
    /// Anordnung von Kreis und Text.
    public enum Layout: Sendable {
        /// Kreis, darunter Name und Rolle (Reihe).
        case stacked
        /// Kreis links, rechts Name und Rolle (senkrechte Liste).
        case row
    }

    public let name: String
    public let imageURL: URL?
    public let role: String?
    /// Ausdrücklicher Durchmesser; ohne ihn gilt die Größenklasse der Umgebung.
    public let diameter: CGFloat?
    public let layout: Layout

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme

    public init(
        name: String, imageURL: URL? = nil, role: String? = nil, diameter: CGFloat? = nil, layout: Layout = .stacked
    ) {
        self.name = name
        self.imageURL = imageURL
        self.role = role
        self.diameter = diameter
        self.layout = layout
    }

    public var body: some View {
        let diameter = diameter ?? CardMetrics.controls(isRegularWidth: horizontalSizeClass == .regular).castCircle
        Group {
            switch layout {
            case .stacked:
                VStack(spacing: CardMetrics.cardToText) {
                    circle(diameter: diameter)
                    VStack(spacing: 0) {
                        nameText(font: TextRole.mini.font, alignment: .center)
                        roleText(font: TextRole.mini.font, alignment: .center)
                    }
                    .frame(width: diameter + Spacing.s16)
                }
            case .row:
                HStack(spacing: Spacing.s12) {
                    circle(diameter: diameter)
                    VStack(alignment: .leading, spacing: 0) {
                        nameText(font: TextRole.description.font.weight(.semibold), alignment: .leading)
                        roleText(font: TextRole.meta.font, alignment: .leading)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: DetailCastRailLayout.accessibilityLabel(name: name, role: role)))
    }

    private func nameText(font: Font, alignment: TextAlignment) -> some View {
        Text(verbatim: name)
            .font(font)
            .foregroundStyle(layout == .row ? DesignTokens.primaryText(for: colorScheme) : DesignTokens.secondaryText(for: colorScheme))
            .lineLimit(2)
            .multilineTextAlignment(alignment)
    }

    @ViewBuilder
    private func roleText(font: Font, alignment: TextAlignment) -> some View {
        if let role, !role.isEmpty {
            Text(verbatim: role)
                .font(font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .lineLimit(layout == .row ? 2 : 1)
                .multilineTextAlignment(alignment)
        }
    }

    @ViewBuilder
    private func circle(diameter: CGFloat) -> some View {
        if let imageURL {
            CachedPosterImage(url: imageURL, targetSize: CGSize(width: diameter, height: diameter)) {
                $0.resizable().scaledToFill()
                    .frame(width: diameter, height: diameter)
                    .clipShape(Circle())
            } placeholder: {
                initialsCircle(diameter: diameter)
            }
            .id(imageURL)
        } else {
            initialsCircle(diameter: diameter)
        }
    }

    private func initialsCircle(diameter: CGFloat) -> some View {
        Circle()
            .fill(DesignTokens.surface2(for: colorScheme))
            .frame(width: diameter, height: diameter)
            .overlay {
                Text(verbatim: CastInitials.initials(from: name))
                    .font(TextRole.lineTitle.font)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    // Der Kreis ist fest, die Initialen wachsen nicht über die größte Standardstufe hinaus
                    // (Abnahmebefund R5b: bei AX3/AX5 wurden sie zu „…“). Der Name daneben trägt die
                    // Information; für VoiceOver ändert sich nichts.
                    .dynamicTypeSize(...CastInitials.largestTypeSize)
                    .designMeasured("cast.initials")
            }
    }
}

import SwiftUI
import IPTVDesignSystem

/// Aktionszeile der Apple-TV-Einstellungen (B-898 R10 E8a, V2): ein neutraler Knopf in voller
/// Zeilenbreite. Fläche, Text primär, Zeichen sekundär; Amber gibt es nur im Fokusring.
/// Ersetzt `TVResetActionLabel` und `TVParentalActionLabel` sowie die Eigenbauten der
/// EPG-, Quellen- und Formularseiten.
///
/// - `role == .destructive`: gleiche Form und Größe, das **Zeichen** steht in Statusrot
///   (`DestructiveActionLabel`), der Text bleibt neutral.
/// - `placement == .card`: Fläche `surface2` für Knöpfe **innerhalb** einer Karte (Plan 3.6: Ein
///   Knopf in `elevatedBackground` stünde unsichtbar auf der Karte).
/// - `isWorking` ersetzt das Zeichen durch einen Fortschrittskreisel.
/// - Gesperrt (`.disabled`) blendet die Zeile mit `disabledCardOpacity` ab; mit laufendem Fortschritt
///   (`isWorking`) bleibt sie sichtbar, damit der Kreisel nicht matt unter der Fläche liegt.
///
/// Der Ring kommt vom Knopfstil: `.tvActionRowButtonStyle()` am Knopf.
struct TVActionRowLabel: View {
    enum Placement {
        case pane
        case card
    }

    let title: LocalizedStringKey
    var symbol: String?
    var role: ActionRole = .neutral
    var placement: Placement = .pane
    var isWorking = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    init(
        title: LocalizedStringKey,
        symbol: String? = nil,
        role: ActionRole = .neutral,
        placement: Placement = .pane,
        isWorking: Bool = false
    ) {
        self.title = title
        self.symbol = symbol
        self.role = role
        self.placement = placement
        self.isWorking = isWorking
    }

    var body: some View {
        HStack(spacing: Spacing.s8) {
            content
            Spacer(minLength: Spacing.s12)
        }
        .font(TextRole.lineTitle.font)
        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
        .padding(.horizontal, Spacing.s40)
        .padding(.vertical, Spacing.s24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(fill, in: RoundedRectangle(cornerRadius: Radius.tv.surface))
        .opacity(isEnabled || isWorking ? 1 : DesignTokens.disabledCardOpacity)
    }

    @ViewBuilder
    private var content: some View {
        if isWorking {
            ProgressView()
                .accessibilityHidden(true)
            Text(title)
        } else if role == .destructive {
            DestructiveActionLabel(title, symbol: symbol ?? "trash")
        } else if let symbol {
            Image(systemName: symbol)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .accessibilityHidden(true)
            Text(title)
        } else {
            Text(title)
        }
    }

    private var fill: Color {
        switch placement {
        case .pane: DesignTokens.elevatedBackground(for: colorScheme)
        case .card: DesignTokens.surface2(for: colorScheme)
        }
    }
}

extension View {
    /// Fokusring, der dem Radius der Fläche folgt (V1). `leinwandFocusableButtonStyle()` bleibt für
    /// die Rail, die PIN-Tasten und alle Flächen mit Radius 18.
    func tvFocus(radius: CGFloat) -> some View {
        buttonStyle(.iptvTvFocus(cornerRadius: radius))
    }

    /// Fokusring für Aktions- und Auswahlzeilen (Fläche `Radius.tv.surface`).
    func tvActionRowButtonStyle() -> some View {
        tvFocus(radius: Radius.tv.surface)
    }
}

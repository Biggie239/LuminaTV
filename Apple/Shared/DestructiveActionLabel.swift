import SwiftUI
import IPTVDesignSystem

/// Beschriftung eines zerstörerischen Knopfs (B-898 R10a-6, A-P2-2; Apple TV seit R10b-3): rotes **Zeichen**, Text neutral.
/// Rote Schrift auf der dunklen Fläche trägt nicht; die Systemrolle `.destructive` bleibt am Knopf.
struct DestructiveActionLabel: View {
    @Environment(\.colorScheme) private var colorScheme
    private let title: LocalizedStringKey
    private let symbol: String

    init(_ title: LocalizedStringKey, symbol: String) {
        self.title = title
        self.symbol = symbol
    }

    var body: some View {
        HStack(spacing: Spacing.s8) {
            Image(systemName: symbol)
                .foregroundStyle(DesignTokens.statusRed(for: colorScheme))
                .accessibilityHidden(true)
            Text(title)
        }
    }
}

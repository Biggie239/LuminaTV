import SwiftUI

/// Farben der Meta-Chips auf dem Boden (B-841). Alle Plattformen zeigen die Meta-Zeile `DetailMetaRow` (iPhone und
/// iPad seit B-898 R5a, Apple TV seit R6a); ihr FSK-Abzeichen trägt die Farbpaarung `.ageRating` (Weiß auf
/// `ageRatingFill`). Die frühere Chip-Reihe `TVFactChipRow` ist mit R6c entfallen.
///
/// Sie liegt als reine Funktion hier, damit die tatsächlich verwendeten Paarungen testbar sind
/// (`DetailChipGroundContrastTests`) und nicht nur die Tokens, aus denen sie bestehen.
public enum DetailChipPalette {
    public enum Role: Sendable {
        /// Jahr, Laufzeit, Genre.
        case standard
        /// Bewertung.
        case rating
        /// Altersfreigabe (FSK).
        case ageRating
    }

    public static func foreground(_ role: Role, scheme: ColorScheme) -> Color {
        switch role {
        case .standard: DesignTokens.primaryText(for: scheme)
        // `accent(for:)` statt `amberSolid` (B-808): auf der hellen Fläche hätte Letzteres nur ~2:1.
        case .rating: DesignTokens.accent(for: scheme)
        case .ageRating: .white
        }
    }

    public static func fill(_ role: Role, scheme: ColorScheme) -> Color {
        switch role {
        case .standard, .rating: DesignTokens.chipFill(for: scheme)
        case .ageRating: DesignTokens.ageRatingFill
        }
    }
}

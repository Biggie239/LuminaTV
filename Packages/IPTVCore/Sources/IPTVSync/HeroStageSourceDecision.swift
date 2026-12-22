import Foundation
import IPTVModels

/// Woraus die Start-Bühne ihre Titel nimmt (B-979).
public enum HeroStageSource: Sendable, Equatable {
    case favorites
    case category
}

/// Reine Entscheidungen zur Quelle der Start-Bühne — ohne SwiftData und SwiftUI, damit testbar.
public enum HeroStageSourceDecision {
    /// E1: „Favoriten" erscheint in der Auswahl erst, wenn die aktive Quelle mindestens einen
    /// (sperrgerecht gezählten) Favoriten hat.
    public static func offersFavorites(favoriteCount: Int) -> Bool {
        favoriteCount > 0
    }

    /// E2/E10: Gewählt **und** mindestens ein Favorit → Favoriten; sonst die (unveränderte) Kategorie.
    /// Der Schalter selbst bleibt beim Wegfall des letzten Favoriten gespeichert.
    public static func effective(favoritesChosen: Bool, favoriteCount: Int) -> HeroStageSource {
        favoritesChosen && offersFavorites(favoriteCount: favoriteCount) ? .favorites : .category
    }

    /// E9: Die Einstellungszeile zeigt die **Wahl**, auch wenn die Bühne mangels Bild auf die Kategorie
    /// zurückfällt — nur bei null Favoriten zeigt sie die Kategorie. Das ist ohne Bühnenbau feststellbar.
    public static func settingsLabel(favoritesChosen: Bool, favoriteCount: Int) -> HeroStageSource {
        effective(favoritesChosen: favoritesChosen, favoriteCount: favoriteCount)
    }

    /// E11: Im Favoriten-Modus richtet sich die Bühne nach den sichtbaren Bereichen — Filme aus → nur
    /// Serien, Serien aus → nur Filme, beide aus → leer (keine Bühne).
    public static func visibleKinds(visibleSections: [ContentSection]) -> Set<ChannelKind> {
        Set(visibleSections.compactMap(\.channelKind)).intersection([.vod, .series])
    }
}

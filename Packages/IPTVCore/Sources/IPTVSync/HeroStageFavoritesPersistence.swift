import Foundation
import IPTVModels

/// Stabiler UserDefaults-Schlüssel des Schalters „Favoriten als Quelle der Start-Bühne" je Quelle (B-979).
/// Liegt bewusst unter dem Präfix `heroGroupSelection.`, damit der App-Reset ihn ohne neuen Eintrag räumt
/// (`SourceScopedDefaultsReset.keyPrefixes`).
public struct HeroStageFavoritesStorageKey: Sendable, Equatable, Hashable {
    public let rawValue: String

    public init(sourceID: UUID) {
        rawValue = "heroGroupSelection.\(sourceID.uuidString.lowercased()).favorites"
    }
}

/// Gerätelokaler Schalter je Quelle: Zeigt die Start-Bühne die Favoriten statt einer Kategorie?
///
/// **Getrennt von der Kategorien-Wahl** (`HeroGroupSelectionPersistence`): Die gemerkte Kategorie bleibt
/// unberührt, damit der Rückfall (letzter Favorit weg, kein Favorit mit Bild) ohne Zusatzzustand auf
/// genau sie fällt. Der Setter ist **modulintern** und erhöht die Revision nicht — alle Wahlen laufen über
/// `HeroStageSelectionPersistence.apply`, das beide Werte schreibt und die Revision genau einmal erhöht.
enum HeroStageFavoritesPersistence {
    static func isChosen(sourceID: UUID, defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: HeroStageFavoritesStorageKey(sourceID: sourceID).rawValue)
    }

    /// Schreibt den Schalter; `false`, wenn nichts zu ändern war oder das Reset-Tor ablehnt.
    @discardableResult
    static func set(_ chosen: Bool, sourceID: UUID, defaults: UserDefaults = .standard) -> Bool {
        guard isChosen(sourceID: sourceID, defaults: defaults) != chosen else { return false }
        guard ResetGate.refuse() == nil else { return false }
        let key = HeroStageFavoritesStorageKey(sourceID: sourceID).rawValue
        if chosen {
            defaults.set(true, forKey: key)
        } else {
            // Kein gespeichertes `false`: Der Ausgangszustand bleibt „kein Schlüssel".
            defaults.removeObject(forKey: key)
        }
        return true
    }
}

/// Eine Wahl der Start-Bühnen-Quelle (B-979). Die eine Fassade für iOS und tvOS.
public enum HeroStageChoice: Sendable, Equatable {
    /// Die Favoriten zeigen; die gemerkte Kategorie bleibt unverändert.
    case favorites
    /// Diese Kategorie zeigen (`nil` = „Ohne Gruppe"); der Favoriten-Schalter geht aus.
    case category(String?)
    /// Wieder „Wie ‚Filme entdecken‘": explizite Kategorie entfernen, Favoriten-Schalter aus.
    case followDefault
}

public enum HeroStageSelectionPersistence {
    /// Ob die Favoriten als Quelle der Bühne gewählt sind (lesen; geschrieben wird nur über `apply`).
    public static func favoritesChosen(sourceID: UUID, defaults: UserDefaults = .standard) -> Bool {
        HeroStageFavoritesPersistence.isChosen(sourceID: sourceID, defaults: defaults)
    }

    /// Setzt die Wahl: schreibt Favoriten-Schalter **und** Kategorien-Wert und erhöht die Revision
    /// **genau einmal**, sobald sich irgendeiner der beiden geändert hat. Der Fall „Favoriten → dieselbe
    /// gemerkte Kategorie zurück" ändert nur den Schalter und muss die Bühne trotzdem neu bauen.
    ///
    /// - Returns: `true`, wenn etwas geschrieben wurde.
    @discardableResult
    public static func apply(
        _ choice: HeroStageChoice, sourceID: UUID, defaults: UserDefaults = .standard
    ) -> Bool {
        let storedCategory = HeroGroupSelectionPersistence.stored(sourceID: sourceID, defaults: defaults)
        let targetFavorites: Bool
        let targetCategory: DiscoverGroupSelectionState
        switch choice {
        case .favorites:
            targetFavorites = true
            targetCategory = storedCategory
        case .category(let title):
            targetFavorites = false
            targetCategory = .selected(groupTitle: title)
        case .followDefault:
            targetFavorites = false
            targetCategory = .unset
        }
        let favoritesChanged = HeroStageFavoritesPersistence.isChosen(sourceID: sourceID, defaults: defaults) != targetFavorites
        let categoryChanged = storedCategory != targetCategory
        guard favoritesChanged || categoryChanged else { return false }
        // Erst kodieren, dann schreiben: Scheitert das Kodieren, bleibt der Speicher unverändert.
        var categoryData: Data?
        if categoryChanged, case .selected = targetCategory {
            guard let data = try? JSONEncoder().encode(targetCategory) else { return false }
            categoryData = data
        }
        guard ResetGate.refuse() == nil else { return false }

        if favoritesChanged {
            HeroStageFavoritesPersistence.set(targetFavorites, sourceID: sourceID, defaults: defaults)
        }
        if categoryChanged {
            let key = HeroGroupSelectionStorageKey(sourceID: sourceID).rawValue
            if let categoryData {
                defaults.set(categoryData, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        let revisionKey = HeroGroupSelectionPersistence.revisionKey
        defaults.set(defaults.integer(forKey: revisionKey) &+ 1, forKey: revisionKey)
        return true
    }
}

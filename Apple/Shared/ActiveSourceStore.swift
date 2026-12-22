import Foundation
import IPTVModels
import IPTVSync

/// Geräte-lokale aktive Quelle (B-440 „Quelle = Space"). Ersetzt das frühere geräte-lokale
/// `activeProfileID`. Die App zeigt IMMER nur die eine aktive Quelle — kein Vermischen; umgeschaltet
/// wird ausschließlich in den Einstellungen.
///
/// Der Wert liegt in `UserDefaults` unter `activeSourceID` (leerer String = keine Wahl). Views lesen
/// ihn per `@AppStorage("activeSourceID")`; die reine Auswahl-Logik (gespeicherte Wahl gültig →
/// bleibt, sonst älteste Quelle) steckt in `ActiveSourceResolver` im Package (dort getestet).
enum ActiveSourceStore {
    static let defaultsKey = "activeSourceID"

    /// Sentinel-ID (nie eine echte Quelle) für „keine aktive Quelle" in den `@Query`-Predicates
    /// der Tab-Content-Views: der non-optionale `Source.id`-Vergleich gegen ein optionales Binding
    /// ist in SwiftData-`#Predicate`s fragil — mit `activeSourceID ?? noActiveSourceSentinel` bleibt
    /// der Vergleich non-optional und liefert bei fehlender aktiver Quelle (0 Quellen) leer.
    static let noActiveSourceSentinel =
        UUID(uuidString: "00000000-0000-0000-0000-000000000000") ?? UUID()

    /// Liest die geräte-lokale Wahl (für Views, die im `init` lesen müssen, bevor `@AppStorage`
    /// verfügbar ist — Muster wie beim früheren `activeProfileID`). Leerer/ungültiger String = `nil`.
    static func storedID(_ defaults: UserDefaults = .standard) -> UUID? {
        guard let raw = defaults.string(forKey: defaultsKey), let id = UUID(uuidString: raw) else {
            return nil
        }
        return id
    }

    /// Setzt die geräte-lokale Wahl (`nil` = keine).
    static func setStoredID(_ id: UUID?, _ defaults: UserDefaults = .standard) {
        ResetGate.writeUnlessResetting(id?.uuidString ?? "", forKey: defaultsKey, defaults: defaults)
    }

    /// Löst die aktive Quelle auf und persistiert sie, falls die gespeicherte Wahl ungültig wurde
    /// (gelöschte Quelle → älteste verbleibende). Rückgabe = aktive Quelle oder `nil` (keine Quelle).
    /// Genutzt beim Umschalten in den Einstellungen und beim Selbstheilen nach Quellen-Änderungen.
    @discardableResult
    static func resolveAndPersist(
        among sources: [SourceSnapshot], _ defaults: UserDefaults = .standard
    ) -> UUID? {
        let resolved = ActiveSourceResolver.resolve(storedID: storedID(defaults), among: sources)
        if resolved != storedID(defaults) {
            setStoredID(resolved, defaults)
        }
        return resolved
    }

    /// Reine Auflösung ohne Persistenz — für Read-Pfade (Tab-Views), die aus dem `@AppStorage`-
    /// Rohwert + ihrer `Source`-Liste die aktive Quelle ableiten.
    static func resolved(rawStoredID: String, among sources: [SourceSnapshot]) -> UUID? {
        ActiveSourceResolver.resolve(storedID: UUID(uuidString: rawStoredID), among: sources)
    }
}

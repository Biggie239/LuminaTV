import Foundation

/// Reine Auswahl-Logik für die aktive Quelle (B-440 „Quelle = Space"). Geräte-lokal gespeichert
/// wird nur die ID (`@AppStorage("activeSourceID")` über `ActiveSourceStore` in der App-Schicht);
/// diese Funktion entscheidet, WELCHE Quelle bei gegebener gespeicherter Wahl + verfügbaren
/// Quellen aktiv ist. Bewusst pur (kein I/O, kein UserDefaults) → im Package testbar.
public enum ActiveSourceResolver {
    /// - Parameters:
    ///   - storedID: die geräte-lokal gemerkte Wahl (`nil` = noch keine getroffen / nach Update).
    ///   - sources: verfügbare Quellen (Reihenfolge egal).
    /// - Returns: die gespeicherte ID, falls die Quelle noch existiert; sonst die ÄLTESTE Quelle
    ///   (kleinstes `createdAt`, `id.uuidString` als deterministischer Tie-Breaker); sonst `nil`
    ///   (keine Quelle vorhanden → Leer-/Onboarding-Zustand).
    public static func resolve(storedID: UUID?, among sources: [SourceSnapshot]) -> UUID? {
        if let storedID, sources.contains(where: { $0.id == storedID }) {
            return storedID
        }
        return sources.min {
            ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString)
        }?.id
    }
}

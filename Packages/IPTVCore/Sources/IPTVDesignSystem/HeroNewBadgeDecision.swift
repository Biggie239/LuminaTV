import Foundation

/// B-462: Entscheidet, ob der Start-Hero ein „NEU"-Badge zeigt — nur bei ehrlichem
/// Provider-Datum (Xtream `added`), jünger als 14 Tage. Kein Datum → kein Badge
/// (M3U liefert kein Neuheits-Signal; Produktentscheid 2026-07-16: kein erfundenes Badge).
public enum HeroNewBadgeDecision {
    /// Badge-Fenster: Titel gelten 14 Tage als neu.
    public static let newWindow: TimeInterval = 14 * 24 * 3600
    /// Toleranz für leichte Panel-Uhrabweichungen in die Zukunft; alles darüber ist kein
    /// ehrliches Signal (kaputtes Panel) — kein Badge.
    static let futureTolerance: TimeInterval = 24 * 3600

    public static func isNew(addedAt: Date?, now: Date = .now) -> Bool {
        guard let addedAt else { return false }
        let age = now.timeIntervalSince(addedAt)
        // Untere Grenze einschließlich: exakt `futureTolerance` voraus
        // zählt noch als toleriert — wie dokumentiert („bis zu einem Tag").
        return age < newWindow && age >= -futureTolerance
    }
}

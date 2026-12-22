import Foundation

/// Wegfall-Reihenfolge der Meta-Chips, wenn die Breite nicht reicht (B-841, Nutzerentscheid
/// 2026-10-28; B-839: vorher doppelt in `DetailMetaChips` und `TVFactChipRow`, beide mit B-898 R5a und R6c entfallen): zuerst Genre, dann
/// Laufzeit, dann Jahr. Bewertung und Altersfreigabe stehen bewusst nicht in der Liste — sie
/// entfallen nie. Die Reihenfolge der übrigen Chips bleibt unverändert.
public enum DetailChipDropOrder {
    public static let ids = ["genre", "runtime", "year"]

    /// Die Chips ohne die ersten `count` Einträge aus `ids`.
    public static func dropping<Chip>(
        _ count: Int, from chips: [Chip], id: (Chip) -> String
    ) -> [Chip] {
        let dropped = Set(ids.prefix(count))
        return chips.filter { !dropped.contains(id($0)) }
    }
}

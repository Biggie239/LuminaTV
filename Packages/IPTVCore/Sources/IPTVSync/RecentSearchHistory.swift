import Foundation

/// Reine Verlauf-Logik für „Zuletzt gesucht" (B-460 Phase 5, Mockup 3e — Suche-Leerzustand).
/// Geräte-lokal gespeichert wird nur die Liste roher Suchbegriffe (`RecentSearchStore` in der
/// App-Schicht, UserDefaults/JSON-codiert — bewusst KEIN Datenmodell, kein CloudKit-Sync, Muster
/// `ActiveSourceStore`/`ActiveSourceResolver`); diese Funktionen entscheiden, wie ein Begriff beim
/// Merken/Entfernen einsortiert wird. Bewusst pur (kein I/O) → im Package testbar.
public enum RecentSearchHistory {
    /// Maximal gemerkte Begriffe — bei Überlauf fällt der älteste raus.
    public static let limit = 8

    /// Fügt `query` (getrimmt) vorn ein. Ein bereits vorhandener Eintrag (Vergleich ohne
    /// Groß-/Kleinschreibung) wird zuerst entfernt — kein Duplikat, UND er rutscht mit der
    /// aktuellen Schreibweise an Position „zuletzt gesucht". Leere/reine Whitespace-Eingaben
    /// werden ignoriert (kein Leerstring im Verlauf).
    public static func adding(_ query: String, to history: [String], limit: Int = Self.limit) -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return history }
        var updated = history.filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }
        updated.insert(trimmed, at: 0)
        if updated.count > limit {
            updated.removeLast(updated.count - limit)
        }
        return updated
    }

    /// Entfernt einen Begriff (Vergleich ohne Groß-/Kleinschreibung) — Tap auf das „X" in
    /// „Zuletzt gesucht".
    public static func removing(_ query: String, from history: [String]) -> [String] {
        history.filter { $0.caseInsensitiveCompare(query) != .orderedSame }
    }
}

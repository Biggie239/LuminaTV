import Foundation
import SwiftUI
import IPTVModels
import IPTVSync

/// Geräte-lokaler Suchverlauf „Zuletzt gesucht" (B-460 Phase 5, Mockup 3e — Suche-Leerzustand).
/// Rein geräte-lokal (`UserDefaults`, JSON-codierte Liste) — bewusst KEIN Datenmodell/CloudKit-
/// Sync (Prompt-Vorgabe: kleine, saubere, geräte-lokale Ergänzung; ein synced Verlauf bräuchte ein
/// eigenes SwiftData-Modell + Migration, das sprengt Phase 5). Die reine Einsortier-Logik steckt
/// in `RecentSearchHistory` im Package (dort getestet), Muster `ActiveSourceStore`/
/// `ActiveSourceResolver`.
enum RecentSearchStore {
    static let defaultsKey = "recentSearchQueries"

    /// Liest den gespeicherten Verlauf (neuester zuerst). Leer/beschädigt → leere Liste.
    static func stored(_ defaults: UserDefaults = .standard) -> [String] {
        guard let raw = defaults.string(forKey: defaultsKey),
            let data = raw.data(using: .utf8),
            let list = try? JSONDecoder().decode([String].self, from: data)
        else { return [] }
        return list
    }

    /// Merkt einen neu gesuchten Begriff (vorn, dedupliziert, gedeckelt — siehe
    /// `RecentSearchHistory.adding`). Rückgabe = aktualisierte Liste, damit Aufrufer ihren
    /// `@State` direkt setzen können statt separat neu zu lesen.
    @discardableResult
    static func record(_ query: String, _ defaults: UserDefaults = .standard) -> [String] {
        let updated = RecentSearchHistory.adding(query, to: stored(defaults))
        persist(updated, defaults)
        return updated
    }

    /// Entfernt einen Begriff (Tap auf „X" in „Zuletzt gesucht").
    @discardableResult
    static func remove(_ query: String, _ defaults: UserDefaults = .standard) -> [String] {
        let updated = RecentSearchHistory.removing(query, from: stored(defaults))
        persist(updated, defaults)
        return updated
    }

    private static func persist(_ list: [String], _ defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(list), let raw = String(data: data, encoding: .utf8) else {
            return
        }
        ResetGate.writeUnlessResetting(raw, forKey: defaultsKey, defaults: defaults)
    }
}

extension EnvironmentValues {
    /// Der Speicher, aus dem Suche und Mehr-Hub ihren Verlauf und die sichtbaren Bereiche lesen:
    /// **In der App immer `.standard`** — unverändert. Ein Messtest setzt eigene `UserDefaults`, damit weder
    /// der Verlauf noch die Bereiche des Hosts die Messung bestimmen und der Standardspeicher nie beschrieben wird.
    @Entry var appDefaults = UserDefaults.standard
}

import Foundation
import IPTVModels

/// Merkt die manuell gewählte Tonspur einer Serie gerätelokal (B-811).
///
/// **Warum der Spurename und nicht der Index:** Folge zu Folge ändern sich VLC-Indizes; die
/// Anzeigenamen bleiben beim selben Anbieter meist gleich („Deutsch", „English“).
///
/// **Vorrang vor B-810:** Eine bewusste Wahl im Track-Sheet gilt für die nächste Autoplay-Folge
/// stärker als die globale Einstellung. Nur manuelle Wahl schreibt hier — die automatische
/// Sprachvorgabe aus den Einstellungen nicht.
///
/// **Schlüssel:** Quelle + Serientitel. Fehlt eines von beiden, gibt es keine Erinnerung — lieber
/// nichts merken als über Serien hinweg vermischen.
public enum SeriesAudioTrackMemory {
    public static let defaultsKey = "seriesAudioTrackMemory"

    /// Speicher-Schlüssel für eine Serie, oder `nil` wenn die Folge nicht eindeutig zuordenbar ist.
    public static func key(sourceID: UUID?, seriesTitle: String?) -> String? {
        guard let sourceID,
              let seriesTitle = seriesTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !seriesTitle.isEmpty
        else { return nil }
        return "\(sourceID.uuidString)|\(seriesTitle)"
    }

    public static func remember(seriesKey: String, trackName: String) {
        let trimmed = trackName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var map = loadMap()
        map[seriesKey] = trimmed
        UserDefaults.standard.set(map, forKey: defaultsKey)
    }

    public static func rememberedName(for seriesKey: String) -> String? {
        loadMap()[seriesKey]
    }

    /// Erste Spur, deren Name zur gemerkten Wahl passt — exakt (normalisiert), sonst der
    /// gemerkte Text als Teil des Spurennamens (nicht umgekehrt: sonst träfe „German“ auf „Man").
    public static func matchingTrack(
        named remembered: String,
        among tracks: [MediaTrackChoice]
    ) -> MediaTrackChoice? {
        let needle = normalize(remembered)
        guard !needle.isEmpty, !tracks.isEmpty else { return nil }
        if let exact = tracks.first(where: { normalize($0.name) == needle }) {
            return exact
        }
        guard needle.count >= 4 else { return nil }
        return tracks.first { normalize($0.name).contains(needle) }
    }

    // MARK: - Privat

    private static func loadMap() -> [String: String] {
        UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
    }

    private static func normalize(_ raw: String) -> String {
        raw
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

import Foundation

/// **Welches Bild eine Folge zeigt** (B-902 PR 5b, Plan 5.1 „Folgenbild", F14): Standbild von TMDB oder Folgenbild
/// des Anbieters — nach Güte der Serienzuordnung, wie beim Folgentext. Rein, ohne Netz und Speicher.
///
/// - **vertrauenswürdig:** TMDB-Standbild vor Anbieterbild.
/// - **schwach:** Anbieterbild vor TMDB — das Standbild könnte zu einem anderen Werk gehören und füllt nur die Lücke.
/// - **ohne Treffer** (`quality == nil`): nur das Anbieterbild.
///
/// Die Liste ist in Gütereihenfolge; die Anzeige wählt daraus das erste, das nicht als tot gemeldet ist (B-753).
public enum EpisodeImageChoice {
    public static func candidates(
        tmdbStill: String?, providerImage: String?, quality: TMDBMatchQuality?
    ) -> [String] {
        let still = nonEmpty(tmdbStill)
        let provider = nonEmpty(providerImage)
        let ordered: [String?] = switch quality {
        case .trusted: [still, provider]
        case .weak: [provider, still]
        case nil: [provider]
        }
        var seen = Set<String>()
        return ordered.compactMap { $0 }.filter { seen.insert($0).inserted }
    }

    /// Das erste verfügbare Bild.
    public static func firstAvailable(_ candidates: [String], isUnavailable: (String) -> Bool) -> String? {
        candidates.first { !isUnavailable($0) }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

import Foundation
import IPTVModels

/// Entscheidet, ob VLC eine gemerkte Serien-Spur oder die globale Sprachvorgabe anwenden soll
/// (B-810 / B-811). Rein und testbar — die Engine führt nur aus.
public enum PreferredAudioApplyPolicy {
    public enum Decision: Equatable, Sendable {
        /// Noch warten (leere Liste oder Sprachvorgabe ohne Treffer in der aktuellen Liste).
        case wait
        /// Spur setzen und Einmal-Marke setzen.
        case apply(String)
        /// Nichts ändern, aber Einmal-Marke setzen (Vorgabe / erledigter Fall).
        case doneWithoutChange
    }

    /// **Reihenfolge:** Serien-Erinnerung vor globaler Sprache. Treffer der Erinnerung gewinnen.
    /// Fehlt der gemerkte Name in einer **nicht leeren** Spur-Liste, greift danach B-810 — sonst
    /// würde eine umbenannte/fehlende Spur die globale Einstellung dauerhaft verdecken (PR #529).
    /// Leere Listen warten weiter auf `.esAdded`.
    public static func decide(
        rememberedName: String?,
        preference: PreferredAudioLanguage,
        tracks: [MediaTrackChoice]
    ) -> Decision {
        if rememberedName == nil, preference == .automatic {
            return .doneWithoutChange
        }
        guard !tracks.isEmpty else { return .wait }

        if let rememberedName,
           let match = SeriesAudioTrackMemory.matchingTrack(named: rememberedName, among: tracks) {
            return .apply(match.id)
        }

        if preference == .automatic {
            return .doneWithoutChange
        }
        if let match = AudioTrackLanguageMatcher.preferredTrack(among: tracks, language: preference) {
            return .apply(match.id)
        }
        return .wait
    }
}

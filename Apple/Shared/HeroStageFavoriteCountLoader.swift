import Foundation
import SwiftData
import IPTVModels
import IPTVSync

/// Die sperrgerechte Favoriten-Zählung für die Auswahl der Start-Bühne (B-979, E1/E9) — die eine Stelle für
/// Einstellungen, iOS-Auswahlseite und Apple-TV-Auswahl. Seit PR 2 zählen Film- **und** Serien-Favoriten (Xtream und M3U).
///
/// Gelesen wird unter genau der Lese-Epoche, die der Aufrufer am Anfang seines Laufs festhält und danach an
/// `LockBound.finish(captured:)` übergibt: Ein Ergebnis unter älterer Epoche wird dort verworfen.
@MainActor
enum HeroStageFavoriteCountLoader {
    /// Zählt die Film- und Serien-Favoriten der Quelle. Lesefehler → `.failed` (zählt wie null: „Favoriten" wird dann
    /// nicht angeboten, fail-closed).
    static func load(
        sourceID: UUID, favorites: [FavoriteChannel], container: ModelContainer, epoch: ContentLockEpoch
    ) async -> HeroStageFavoriteCountState {
        let identities = HeroStageFavorites.identities(in: favorites, sourceID: sourceID)
        guard !identities.isEmpty else { return .known(0) }
        let cache = ChannelCacheRepository.make(modelContainer: container)
        do {
            let count = try await cache.heroStageFavoriteCount(
                sourceID: sourceID, identities: identities, locks: epoch.snapshot
            )
            return .known(count)
        } catch {
            return .failed
        }
    }
}

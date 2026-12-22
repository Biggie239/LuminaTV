import Foundation
import SwiftData
import IPTVModels

/// **Der Leser der entfernten Anker eines Titels, für die Detailseite** (B-908 P6-7a, Plan §30.q.1 A): eine eigene
/// `LockedRead`-Klammer auf dem Kontext des Katalog-Aktors (Hintergrund), die den Rumpf `TitleFavoriteGoneRead.read` ruft.
///
/// Alle Wächter stehen **vor der ersten Abfrage**, in dieser Reihenfolge:
/// 1. Lese-Tor zu, Nutzerschalter aus: `.none`.
/// 2. Greifende Sperre (`.enforced`) und „alles gesperrt“: `.none`, ohne Abfrage. Der Schutz unter Sperre liegt hier, nicht in
///    der Regel (`TitleFavoriteMembership` hat keinen Sperr-Eingang).
/// 3. In der Klammer: Generation ungleich der des Decks, Stempel nicht aktuell oder wechselnd, laufende Verzeichnis-Heilung:
///    `.none` (eigener Stand).
///
/// Wie bei `titleVersionDeck` ist ein Generationswechsel kein Rückgabegrund, er verwirft den Versuch; ein Lesefehler wirft.
extension ChannelCacheRepository {
    public func titleFavoriteGone(
        deck: TitleFavoriteDeck, locks: ContentLockSnapshot, userEnabled: Bool
    ) throws -> TitleFavoriteGone {
        try titleFavoriteGone(deck: deck, locks: locks, userEnabled: userEnabled, probe: DeckReadProbe())
    }

    func titleFavoriteGone(
        deck: TitleFavoriteDeck, locks: ContentLockSnapshot, userEnabled: Bool, probe: DeckReadProbe
    ) throws -> TitleFavoriteGone {
        guard TitleGroupingReadGate.isOpen, userEnabled, !locks.isEnforcing else { return .none }
        let (sourceID, kind) = (deck.sourceID, deck.kind)
        let read = LockedRead(sourceID: sourceID, kind: kind, locks: locks, generationReader: probe.generationReader)
        return try read.run(in: modelContext) { generation, _ in
            probe.attemptStarted?()
            return try TitleFavoriteGoneRead.read(
                deck: deck, scope: ChannelFetch.Scope(sourceID: sourceID, kind: kind, activeGeneration: generation),
                in: modelContext
            )
        }
    }
}

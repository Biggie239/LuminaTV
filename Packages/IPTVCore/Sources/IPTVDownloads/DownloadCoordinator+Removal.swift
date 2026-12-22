import Foundation
import IPTVModels

/// **Der Vollzug eines angeforderten Löschvorgangs** — herausgezogen aus
/// `DownloadCoordinator.swift`, als die Datei mit den zwei Merkern für B-684 die Längengrenze
/// riss. Rein organisatorisch, kein Verhaltensunterschied; die beiden Funktionen gehören
/// inhaltlich ohnehin zusammen und nicht zum Ereignis-Kern der Hauptdatei.
extension DownloadCoordinator {

    func removeStagedFile(_ attemptID: UUID) {
        try? fileStore.removeStagedFile(attemptID: attemptID)
    }

    /// Vollzieht einen zuvor angeforderten Löschvorgang erst, wenn kein Versuch mehr zur Zeile
    /// gehört. Das ist nach einem asynchronen Abbruch und nach einem Abschluss während des
    /// Abbruchs derselbe Punkt.
    @discardableResult
    func finishPendingRemoval(id: UUID) async -> Bool {
        guard pendingRemovals.contains(id) else { return false }
        guard let result = await retryingRegistryWrite({
            try await self.removalFinalization(id)
        }) else {
            // Das Terminalereignis ist bereits verbraucht. Ohne erfolgreichen Vollzug gäbe es
            // keine zweite Meldung, die den leeren Löschzustand später noch aufräumen könnte.
            markTerminalEventUnprocessed()
            return false
        }
        guard result.accepted else {
            // Fort ist ebenfalls erfüllt; ein noch gebundener Versuch oder Alias bleibt dagegen
            // absichtlich als persistente Barriere stehen.
            guard result.snapshot == nil else { return false }
            pendingRemovals.remove(id)
            removingIDs.remove(id)
            return true
        }
        await settle(result)
        pendingRemovals.remove(id)
        removingIDs.remove(id)
        return true
    }
}

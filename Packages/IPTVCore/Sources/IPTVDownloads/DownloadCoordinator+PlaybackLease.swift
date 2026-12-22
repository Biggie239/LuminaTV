import Foundation
import IPTVModels

/// Die Wiedergabe-Lease: der Schutz einer fertigen Datei gegen das Löschen, solange sie läuft.
///
/// Eigener Dateischnitt nach dem Muster der übrigen `DownloadCoordinator`-Erweiterungen. Getrennt
/// liegt nur der Quelltext — die beiden Zählwerte gehören weiterhin dem Aktor, und damit bleibt
/// der Schutz derselbe.
extension DownloadCoordinator {

    /// Sichert die Datei gegen Löschen, solange sie abgespielt wird.
    ///
    /// `acquired` nur bei einer fertigen Zeile, deren Datei auch wirklich liegt: Eine URL auf
    /// eine fehlende Datei wäre für den Player nicht von einem defekten Film zu unterscheiden.
    /// **`removingIDs` ist keine Verdopplung von `pendingRemovals`** (B-642 — die Frage stand
    /// zweimal im Backlog und wird hier beantwortet, weil hier jemand den Merker löschen würde).
    ///
    /// Der Merker steht **vor** dem ersten `await` des Löschaufrufs und deckt damit das Fenster ab,
    /// in dem die Absicht noch gar nicht gespeichert ist; `pendingRemovals` entsteht erst danach
    /// und kann über dieses Fenster nichts sagen. Daraus folgt `pendingRemovals ⊆ removingIDs`:
    /// zuerst gesetzt, zuletzt entfernt, bei abgelehnter Löschung vom `defer` in `remove(id:)`
    /// wieder weggeräumt — und dort **nur von dem Aufruf, der ihn gesetzt hat**. Ohne diese
    /// Einschränkung nähme ein zweiter, abgewiesener Löschaufruf dem ersten den Merker weg.
    ///
    /// **Zweimal geprüft, vor und nach dem Registry-`await`** — sonst veraltete die Antwort über
    /// die Suspendierung hinweg. Fällt die Prüfung weg, bekommt der Player eine Datei, die im
    /// selben Moment gelöscht wird; für ihn sähe das nicht nach Löschung aus, sondern nach einem
    /// defekten Film.
    ///
    /// **Was ein Test festhält, und was nicht** (aus B-642, zweimal nachgeschärft):
    /// `DownloadRemovalRaceTests` pinnt die **Wirkung** — während einer laufenden Löschung wird
    /// keine Freigabe erteilt — und dafür genügt ihm, dass **eine** der beiden Prüfungen steht.
    /// Nachgemessen: Wer nur die erste entfernt, bekommt keine rote Zeile, weil die zweite den Fall
    /// ebenfalls abfängt. Keine der beiden ist also für sich allein verteidigt.
    ///
    /// Trotzdem stehen beide, und sie decken **entgegengesetzte** Fälle ab. Die zweite trägt eine
    /// Löschung, die erst während des `await` beginnt. Die erste trägt den Spiegelfall: eine
    /// Löschung, die beim Eintritt bereits lief und während des `await` **fertig** wird — danach ist
    /// `removingIDs` wieder leer, und die zweite Prüfung entschiede auf einer Momentaufnahme, die
    /// die Zeile überlebt hat. Ohne die erste Prüfung würde diese Anfrage überhaupt erst gestellt.
    ///
    /// Rutscht doch etwas durch, fängt es die Existenzprüfung der Datei ab — das ist ein Netz, kein
    /// Ersatz: Sie greift erst, wenn die Datei schon weg ist.
    public func acquirePlaybackLease(id: UUID) async -> DownloadLeaseOutcome {
        guard !removingIDs.contains(id) else { return .unavailable }
        pendingPlaybackLeases.insert(id)
        defer { pendingPlaybackLeases.remove(id) }
        guard let row = try? await registry.download(id: id),
              row.status == .completed, let path = row.relativeFilePath,
              let url = fileStore.storedFileURL(relativeFilePath: path),
              !removingIDs.contains(id) else { return .unavailable }
        playbackLeases[id, default: 0] += 1
        return .acquired(url)
    }

    public func releasePlaybackLease(id: UUID) {
        guard let count = playbackLeases[id] else { return }
        if count <= 1 {
            playbackLeases.removeValue(forKey: id)
        } else {
            playbackLeases[id] = count - 1
        }
    }

    func hasPlaybackLease(id: UUID) -> Bool { playbackLeases[id] != nil }

    func hasPendingPlaybackLease(id: UUID) -> Bool { pendingPlaybackLeases.contains(id) }
}

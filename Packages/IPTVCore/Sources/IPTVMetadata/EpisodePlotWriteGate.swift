import Foundation

/// Prozessweite Serialisierung für den kurzen Lesen-und-Schreiben-Abschnitt einer Staffelzeile.
///
/// Jede Detailansicht besitzt ihren eigenen `EnrichmentStore`-Aktor. Ohne dieses Tor können zwei
/// Fenster deshalb gleichzeitig feststellen, dass dieselbe Staffel noch keine Zeile hat, und
/// beide eine anlegen. Das Tor ist absichtlich nach Serie, Staffel und Inhaltssprache geschlüsselt:
/// Unabhängige Staffeln warten nie aufeinander, aber die Zeilen-Invariante bleibt auch über
/// Aktor-Grenzen hinweg erhalten (B-630).
actor EpisodePlotWriteGate {
    struct Key: Hashable, Sendable {
        let tmdbID: Int
        let season: Int
        let contentLanguageRawValue: String
    }

    static let shared = EpisodePlotWriteGate()

    private var lockedKeys: Set<Key> = []
    private var waiters: [Key: [CheckedContinuation<Void, Never>]] = [:]

    /// Führt den Abschnitt exklusiv für genau einen Schlüssel aus. Der Abschnitt selbst enthält
    /// keinen Netzabruf und ist daher kurz; ein abgebrochener Wartender erhält nach der Übergabe
    /// direkt `Task.checkCancellation()` im Aufrufer und gibt das Tor wieder frei.
    func withExclusiveAccess<Value: Sendable>(
        for key: Key,
        operation: @Sendable () async throws -> Value
    ) async rethrows -> Value {
        await acquire(key)
        defer { release(key) }
        return try await operation()
    }

    private func acquire(_ key: Key) async {
        guard !lockedKeys.contains(key) else {
            await withCheckedContinuation { continuation in
                waiters[key, default: []].append(continuation)
            }
            return
        }
        lockedKeys.insert(key)
    }

    private func release(_ key: Key) {
        guard var queued = waiters[key], !queued.isEmpty else {
            lockedKeys.remove(key)
            return
        }
        let next = queued.removeFirst()
        waiters[key] = queued.isEmpty ? nil : queued
        next.resume()
    }
}

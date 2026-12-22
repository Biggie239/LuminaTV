import Foundation

/// **Zählt Schreibvorgänge an der gespeicherten Folgenliste** (`SeriesEpisodeListCache.store`; B-902 PR 5b) —
/// rein im Arbeitsspeicher, ohne Speicherzugriff. „Weiterschauen" liest die TMDB-Kennung des Anbieters aus dieser
/// Liste; wird sie neu gespeichert (Kennung geändert, entfernt, Folge neu nummeriert), ändert sich der Zähler und die
/// Karte prüft ihr Standbild einmal neu. Der kleinste richtige Schlüssel: Er braucht keine Dekodierung der Liste, um
/// eine Änderung zu bemerken, und trifft jede Änderung, die der Leser sehen könnte.
public enum SeriesEpisodeListEpoch {
    private static let state = Counter()

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var current: Int { lock.withLock { value } }
        func bump() { lock.withLock { value += 1 } }
    }

    public static var current: Int { state.current }

    static func bump() { state.bump() }
}

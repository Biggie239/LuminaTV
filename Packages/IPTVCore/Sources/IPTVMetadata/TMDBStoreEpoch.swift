import Foundation

/// **Zählt Schreibvorgänge an Werk- und Staffelzeilen** (`store`, `storeEpisodePlots`; B-902 PR 5b) — rein im Arbeitsspeicher.
/// „Weiterschauen" hält je Karte fest, bei welchem Stand es das Standbild geprüft hat (auch ein gültiges „kein
/// Standbild"): Solange Sprache und Zähler gleich sind, fragt es den Speicher nicht erneut; schreibt die Detailseite
/// eine Staffel oder lernt/frischt eine Werkzeile auf, ändert sich der Zähler und die Karte prüft einmal neu.
public enum TMDBStoreEpoch {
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

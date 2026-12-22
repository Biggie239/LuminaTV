import Foundation
import Synchronization

/// **Das prozessweite Verzeichnis der Adressfassungen, die gerade geschrieben werden** (B-905 PR 5c, Plan §23.2
/// Lücke 1, A7). Muster `EPGHeaderLedger`: ein Zustand im Arbeitsspeicher für **alle** Instanzen gemeinsam — der
/// Schlüsselbund, den sie beschreiben, ist es auch.
///
/// Vorher war die Menge ein Feld je `EPGSourceRepository`-Instanz. Mit verdrahteter Wiederaufnahme
/// (`EPGPendingRecovery`) hätte Instanz B eine Fassung als „Rest eines Absturzes“ gelöscht, die Instanz A in
/// diesem Augenblick schreibt. Ein Absturz leert das Verzeichnis; genau dann ist ein Vermerk ein echter Rest.
enum EPGInFlightVersions {
    private static let versions = Mutex(Set<UUID>())

    /// Ein Schreiber meldet seine Fassungen an — **vor** dem Vermerk und der Fassung selbst.
    static func insert(_ newVersions: [UUID]) {
        versions.withLock { $0.formUnion(newVersions) }
    }

    /// Ein Schreiber meldet sich ab — erst, wenn er Vermerk und Fassung abschließend geklärt hat.
    static func remove(_ finished: [UUID]) {
        versions.withLock { $0.subtract(finished) }
    }

    static func contains(_ version: UUID) -> Bool {
        versions.withLock { $0.contains(version) }
    }
}

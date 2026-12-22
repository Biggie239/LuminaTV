import Foundation
import Synchronization
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// **Eine stellbare Uhr** — für die Haltbarkeit des Nachzügler-Merkers (B-719).
///
/// Sie misst nicht, sie erlaubt zu springen: Der Test sagt „jetzt sind 31 Sekunden vergangen", ohne
/// dass irgendjemand 31 Sekunden wartet. Ein Test, der eine Frist mit echtem Warten prüft, prüft am
/// Ende die Auslastung der Maschine mit.
///
/// Der Ausgangspunkt kommt aus der echten Uhr, weil `ContinuousClock.Instant` sich nicht frei
/// erzeugen lässt. Verglichen wird ohnehin nur die Differenz.
final class DownloadTestClock: Sendable {
    private let base = ContinuousClock.now
    private let offset = Mutex<Duration>(.zero)

    /// Die Naht, wie der Koordinator sie bekommt.
    var now: DownloadMonotonicNow {
        { [self] in base.advanced(by: offset.withLock { $0 }) }
    }

    /// Lässt die angegebene Zeit vergehen.
    func advance(by duration: Duration) {
        offset.withLock { $0 += duration }
    }
}

import Foundation
import SwiftData
import SwiftUI

/// Void-Ticks für SwiftData-Saves, die eine der genannten Entitäten berühren — geteilter
/// Nachlauf-Mechanismus (ursprünglich `SearchScreen`; generalisiert für
/// den HiddenGroup-Nachlauf der Gruppen-Ansichten). Die `Notification`
/// ist nicht `Sendable` — sie wird komplett INNERHALB der Filter-Task konsumiert, über die
/// Stream-Grenze geht nur der Tick. `bufferingNewest(1)`: während ein Konsument noch arbeitet,
/// kollabieren weitere Saves zu genau einem Folgelauf.
enum ModelSaveTicks {
    static nonisolated func stream(touching entityNames: Set<String>) -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let filterTask = Task {
                for await notification in NotificationCenter.default.notifications(named: ModelContext.didSave)
                where touches(notification, entityNames: entityNames) {
                    continuation.yield(())
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in filterTask.cancel() }
        }
    }

    private static nonisolated func touches(_ notification: Notification, entityNames: Set<String>) -> Bool {
        let keys: [ModelContext.NotificationKey] = [.insertedIdentifiers, .updatedIdentifiers, .deletedIdentifiers]
        return keys.contains { key in
            identifiers(notification.userInfo?[key.rawValue]).contains { entityNames.contains($0.entityName) }
        }
    }

    /// Empirisch geprüft (Wegwerf-Probe, iOS-26-Sim, 2026-07-08): die didSave-userInfo trägt
    /// `Array<PersistentIdentifier>`. Der Set-Zweig ist Absicherung gegen SDK-Varianz zwischen
    /// OS-Ständen — die Doku legt sich nicht fest.
    private static nonisolated func identifiers(_ value: Any?) -> [PersistentIdentifier] {
        if let array = value as? [PersistentIdentifier] { return array }
        if let set = value as? Set<PersistentIdentifier> { return Array(set) }
        return []
    }
}

/// Quelle der Nachlauf-Ticks einer Ansicht: Die Kategorienlisten lesen sie aus der Umgebung statt
/// `ModelSaveTicks.stream` fest aufzurufen. **In der App ist es immer `.live`** — unverändert dieser prozessweite
/// Strom ohne Container-Filter. Ein Messtest setzt `.quiet`: Ein fremdes Speichern im selben Prozess (anderer Test,
/// anderer Container) startet dann kein `loadGroups()` und leert Zeilen, Chips und Fuß während der Messung.
struct ModelSaveTickSource: Sendable {
    let stream: @Sendable (Set<String>) -> AsyncStream<Void>

    static let live = ModelSaveTickSource { ModelSaveTicks.stream(touching: $0) }

    /// Liefert nie einen Tick und endet sofort.
    static let quiet = ModelSaveTickSource { _ in AsyncStream { $0.finish() } }
}

extension EnvironmentValues {
    @Entry var modelSaveTicks = ModelSaveTickSource.live
}

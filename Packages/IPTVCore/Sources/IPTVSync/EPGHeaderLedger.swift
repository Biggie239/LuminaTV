import Foundation
import os

/// **Das Hauptbuch der gemerkten Kopf-Adressen** (B-905 PR 5a, Fix-Plan F1). Prozessweit, nur im
/// Arbeitsspeicher, für alle `ChannelCacheRepository`-Instanzen gemeinsam — der Schlüsselbund und das
/// Quellen-Tor sind es auch. Je Playlist:
///
/// - **`generation`:** zählt jeden Kopf-Stand. Sie steigt **vor** jeder Schreibung auf `epg-header.*`
///   (`advance`) und bei jedem Fehler auf dem Weg (`block`). Ein Auftrag, der von einem Kopf abhängt,
///   trägt die Generation seiner Anmeldung (`EPGOrder.headerGeneration`) und gilt nur, solange sie gleich
///   bleibt — auch wenn die Änderung scheiterte oder die Kennung nicht erneuert wurde.
/// - **`blocked`:** Der gemerkte Kopf darf nicht gelesen werden, bis ein Abgleich gelingt (`lift`).
/// - **`acceptedTicket`:** Reihenfolge der Vollimporte. Ein Import zieht sein Ticket vor dem Playlist-Abruf;
///   am Kopf-Abgleich wird er nur angenommen, wenn kein später gestarteter schon angenommen wurde.
///
/// Grenzen (G1, G2): Ein Neustart leert das Hauptbuch; nach einem Neustart läuft kein Auftrag weiter.
enum EPGHeaderLedger {
    struct Snapshot: Equatable, Sendable {
        var generation: UInt64 = 0
        var blocked = false
    }

    private struct Entry {
        var snapshot = Snapshot()
        var acceptedTicket: UInt64 = 0
    }

    private struct State {
        var entries: [UUID: Entry] = [:]
        var lastTicket: UInt64 = 0
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    /// Zieht das nächste Ticket (streng aufsteigend, prozessweit).
    static func issueTicket() -> UInt64 {
        state.withLock {
            $0.lastTicket += 1
            return $0.lastTicket
        }
    }

    static func snapshot(_ sourceID: UUID) -> Snapshot {
        state.withLock { $0.entries[sourceID]?.snapshot ?? Snapshot() }
    }

    /// Der Kopf-Stand ändert sich (oder kann sich ändern): laufende, an den Kopf gebundene Aufträge verfallen.
    static func advance(_ sourceID: UUID) {
        state.withLock { $0.entries[sourceID, default: Entry()].snapshot.generation += 1 }
    }

    /// Ein Fehler auf dem Weg: Stand ändern **und** den Kopf für alle Leser sperren.
    static func block(_ sourceID: UUID) {
        state.withLock {
            $0.entries[sourceID, default: Entry()].snapshot.generation += 1
            $0.entries[sourceID, default: Entry()].snapshot.blocked = true
        }
    }

    /// Ein Abgleich ist gelungen: Der Kopf darf wieder gelesen werden.
    static func lift(_ sourceID: UUID) {
        state.withLock { $0.entries[sourceID, default: Entry()].snapshot.blocked = false }
    }

    /// Nimmt einen Vollimport nur an, wenn er nicht früher gestartet ist als ein bereits angenommener.
    static func accept(_ sourceID: UUID, ticket: UInt64) -> Bool {
        state.withLock {
            guard ticket > $0.entries[sourceID, default: Entry()].acceptedTicket else { return false }
            $0.entries[sourceID, default: Entry()].acceptedTicket = ticket
            return true
        }
    }
}

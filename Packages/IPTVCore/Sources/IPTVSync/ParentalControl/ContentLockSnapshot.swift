import Foundation

/// Unveränderlicher Stand der Sperre für Repositories und Ansichten (B-876).
public enum ContentLockSnapshot: Sendable, Equatable {
    /// Keine PIN: nichts ist gesperrt.
    case off
    /// PIN vorhanden und Sitzung offen: nichts wird verborgen.
    case unlocked
    /// PIN vorhanden, Sitzung gesperrt: die Liste greift.
    case enforced(ContentLockList)
    /// Liste oder Speicher nicht lesbar: alles gilt als gesperrt, bis ein Erwachsener entsperrt.
    case lockEverything
}

import Foundation

/// **Fokuskoordination des tvOS-Rasters** (B-878 D): Systemfokus, Datenwechsel und
/// Nutzerbewegung werden über **explizite Ereignisse** unterschieden statt aus Fokuskennungen und
/// einer Wartezeit erraten.
///
/// Rein und generisch, damit die Übergänge ohne SwiftUI prüfbar sind; die Oberfläche setzt nur die
/// Zuweisungen um.
public enum EPGFocusCoordination {
    /// Inhaltsstand einer Spur: Epoche des Speichers und ob sie geladen ist. Ändert er sich, ist ein
    /// Fokuswechsel in dieser Spur eine Folge der Daten, keine Bedienung.
    public struct LaneVersion: Hashable, Sendable {
        public let epoch: Int
        public let isLoaded: Bool

        public init(epoch: Int, isLoaded: Bool) {
            self.epoch = epoch
            self.isLoaded = isLoaded
        }
    }

    /// Was ein Fokuswechsel bedeutet.
    public enum Change: Sendable, Equatable {
        /// Der Fokus kommt von außen (Umschalter, Kategorie geöffnet, Blatt oder Player zu).
        case entered
        /// Andere Spur — hoch/runter. Der Cursor bleibt.
        case vertical
        /// Dieselbe Spur bei unverändertem Inhalt — links/rechts. Nur dann folgt der Cursor.
        case horizontal
        /// Dieselbe Spur, aber ihr Inhalt hat sich seit dem letzten Fokus geändert (fertig geladen,
        /// geleert, neue Epoche): Das System hat umgesetzt, der Nutzer nicht. Der Cursor bleibt,
        /// der Fokus wird auf das Ziel zur Cursor-Zeit ausgerichtet.
        case contentChanged
    }

    /// Ordnet einen Fokuswechsel ein. `previous` ist die zuletzt verbuchte Spur samt ihrem
    /// Inhaltsstand zu diesem Zeitpunkt; `current` der Inhaltsstand der neuen Spur jetzt.
    public static func classify<Lane: Hashable>(
        previous: (lane: Lane, version: LaneVersion)?, newLane: Lane, current: LaneVersion
    ) -> Change {
        guard let previous else { return .entered }
        guard previous.lane == newLane else { return .vertical }
        return previous.version == current ? .horizontal : .contentChanged
    }

    /// Muss der Fokus nach einer Inhaltsänderung der Spur `changedLane` neu ausgerichtet werden?
    /// Wenn der Fokus gerade in genau dieser Spur steht und ihr Inhalt sich seit dem verbuchten
    /// Fokus geändert hat — fertig geladen (dann aufs Ziel des unveränderten Cursors, auch wenn das
    /// System die stabile Jetzt-Kennung behalten und keinen Wechsel gemeldet hat) oder geleert
    /// (`invalidateAll()`: dann aufs Jetzt-Ziel derselben Spur, sonst wählte das System eine
    /// beliebige andere Spur).
    public static func shouldAlignAfterContentChange<Lane: Hashable>(
        focused: (lane: Lane, version: LaneVersion)?, changedLane: Lane, current: LaneVersion
    ) -> Bool {
        guard let focused, focused.lane == changedLane else { return false }
        return focused.version != current
    }
}

/// **Rückfokus nach einer Präsentation (Player)** — an deren Lebenszyklus gebunden, ohne Wartezeit.
///
/// - `presentationStarted` merkt sich die Zelle, von der aus gestartet wurde (ein erneutes
///   Öffnen ersetzt einen noch ausstehenden Auftrag).
/// - `presentationEnded` macht den Auftrag scharf (oder entscheidet sofort, wenn der Fokus
///   schon zurück ist).
/// - Der **erste** Fokus, der danach von außen ins Raster kommt, ist der des Systems: Ihn lenkt
///   der Auftrag auf die gemerkte Zelle um und ist damit erledigt.
/// - Jede andere Fokusänderung (Nutzer navigiert, Menü zum Umschalter), eine neue Epoche des
///   Speichers (beim Start festgehalten und bei jedem Schritt verglichen — unabhängig vom
///   Rasterfokus), `invalidate()` (Zweig verlassen) oder eine neue Präsentation verwirft ihn — ein
///   überholter Auftrag schreibt nie über eine neuere Bedienung. Jeder Anwendungsweg prüft, ob es
///   die Zelle noch gibt.
public struct EPGFocusRestore<ID: Hashable & Sendable>: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case idle
        /// Präsentation läuft; gemerkt sind die Ausgangszelle und die Epoche des Speichers.
        case presenting(ID?, epoch: Int)
        case armed(ID, epoch: Int)
    }

    public private(set) var state: State = .idle

    public init() {}

    /// Die Epoche wird beim Start festgehalten: Ändert sich der Inhalt des Rasters
    /// während der Präsentation (`invalidateAll()`, neuer Anker beim Schließen), ist die gemerkte
    /// Zelle überholt — unabhängig davon, ob gerade ein Rasterfokus besteht.
    public mutating func presentationStarted(focused: ID?, epoch: Int) {
        state = .presenting(focused, epoch: epoch)
    }

    /// Präsentation beendet. Hat sich die Epoche geändert oder gibt es die Zelle nicht mehr, verfällt
    /// der Auftrag — dann gilt das normale Ausrichten auf die Cursor-Zeit. Steht der Fokus schon
    /// wieder im Raster (das System war schneller als die Meldung), wird sofort entschieden: Rückgabe
    /// ist die Zelle, auf die umgelenkt werden soll. Sonst wartet der Auftrag auf den ersten Fokus
    /// von außen.
    public mutating func presentationEnded(
        currentFocus: ID?, epoch: Int, isAvailable: (ID) -> Bool
    ) -> ID? {
        guard case .presenting(let saved?, let started) = state, started == epoch, isAvailable(saved) else {
            state = .idle
            return nil
        }
        guard let currentFocus else {
            state = .armed(saved, epoch: started)
            return nil
        }
        state = .idle
        return currentFocus == saved ? nil : saved
    }

    /// Die Epoche des Speichers hat sich geändert: ein laufender oder scharfer Auftrag verfällt.
    public mutating func epochChanged(to epoch: Int) {
        switch state {
        case .presenting(_, let started) where started != epoch, .armed(_, let started) where started != epoch:
            state = .idle
        default:
            break
        }
    }

    public mutating func invalidate() {
        state = .idle
    }

    /// Meldet einen Fokuswechsel; gibt die Zelle zurück, auf die umgelenkt werden soll — nur bei
    /// unveränderter Epoche und wenn es die Zelle noch gibt.
    public mutating func focusChanged(
        from old: ID?, to new: ID?, epoch: Int, isAvailable: (ID) -> Bool
    ) -> ID? {
        guard case .armed(let saved, let started) = state else { return nil }
        state = .idle
        guard started == epoch, old == nil, let new, new != saved, isAvailable(saved) else { return nil }
        return saved
    }
}

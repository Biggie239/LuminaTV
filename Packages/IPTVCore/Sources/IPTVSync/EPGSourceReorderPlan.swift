import Foundation

/// Ausgang einer Umsortierung: Hat das Repository eine Zeile eingefügt oder nicht? Nur der bestätigte Ausgang beendet
/// die vorläufige Reihenfolge der Oberfläche (B-905 PR 6b, Plan §24.15 A-5).
public enum EPGReorderOutcome: Sendable, Equatable {
    case changed
    case unchanged
}

/// **Was ein Ziehen oder „Nach oben/unten“ in der Liste „Eigene Quellen“ bedeutet** — rein, ohne Speicher
/// (B-905 PR 6b, Plan §24.5 W-10 bis W-14, §24.15 A-5).
///
/// Die Liste besteht aus eigenen Quellen (in der Ordnung von `EPGSettings.fold`) und danach den nicht übernommenen
/// Marker-Altfeldern; deren gegenseitige Folge ist abgeleitet, nie gewählt. Daraus folgt:
/// - Eine **eigene** Quelle bewegt nur ihre Stelle unter den eigenen Quellen. Altfeld-Zeilen dazwischen zählen nicht.
/// - Eine **Altfeld-Zeile** wird durch das Ziehen übernommen (die Handlung des Nutzers) und kommt an die Stelle unter
///   den eigenen Quellen, die ihrer neuen Lage entspricht. Eine Altfeld-Zeile, die an ihrer Stelle bleibt, ist keine Handlung.
public enum EPGSourceReorderPlan: Sendable, Equatable {
    /// Keine Änderung: gleiche Folge, ungültiger Zug oder mehrere Zeilen zugleich.
    case none
    /// Die eigenen Quellen in der neuen Folge (alle in dieser Liste angezeigten, in ihrer neuen Reihenfolge).
    case reorder(entryIDs: [UUID])
    /// Übernahme des Altfelds der Playlist an der null-basierten Stelle unter den eigenen Quellen.
    case adoptLegacy(playlist: UUID, position: Int)

    /// Der Plan samt der Zeilenfolge, die die Oberfläche bis zur Bestätigung zeigt.
    public struct Move: Sendable, Equatable {
        public let plan: EPGSourceReorderPlan
        /// Alle Zeilenkennungen der Liste in der neuen Folge (bei `.none` unverändert).
        public let displayOrder: [UUID]
    }

    /// Verschiebt wie `Array.move(fromOffsets:toOffset:)` (`destination` ist die Stelle vor dem Entfernen).
    /// Mehr als eine Zeile zugleich ist nie eine Handlung dieser Liste.
    public static func move(rows: [EPGSourceRow], from source: IndexSet, to destination: Int) -> Move {
        let unchanged = Move(plan: .none, displayOrder: rows.map(\.id))
        guard source.count == 1, let from = source.first, rows.indices.contains(from),
              destination >= 0, destination <= rows.count else { return unchanged }
        var ordered = rows
        let moved = ordered.remove(at: from)
        let target = destination > from ? destination - 1 : destination
        ordered.insert(moved, at: target)
        guard target != from else { return unchanged }
        let order = ordered.map(\.id)
        switch moved.kind {
        case .own:
            let before = rows.filter { $0.kind == .own }.map(\.id)
            let after = ordered.filter { $0.kind == .own }.map(\.id)
            guard before != after else { return Move(plan: .none, displayOrder: order) }
            return Move(plan: .reorder(entryIDs: after), displayOrder: order)
        case .legacy:
            guard let playlist = moved.playlistID else { return unchanged }
            let position = ordered[..<target].filter { $0.kind == .own }.count
            return Move(plan: .adoptLegacy(playlist: playlist, position: position), displayOrder: order)
        case .provider:
            return unchanged
        }
    }

    /// „Nach oben“: nur gültig, wenn die Zeile nicht die erste ist.
    public static func moveUp(rows: [EPGSourceRow], id: UUID) -> Move {
        guard let index = rows.firstIndex(where: { $0.id == id }), index > 0 else {
            return Move(plan: .none, displayOrder: rows.map(\.id))
        }
        return move(rows: rows, from: IndexSet(integer: index), to: index - 1)
    }

    /// „Nach unten“: nur gültig, wenn die Zeile nicht die letzte ist.
    public static func moveDown(rows: [EPGSourceRow], id: UUID) -> Move {
        guard let index = rows.firstIndex(where: { $0.id == id }), index < rows.count - 1 else {
            return Move(plan: .none, displayOrder: rows.map(\.id))
        }
        return move(rows: rows, from: IndexSet(integer: index), to: index + 2)
    }

    /// Ob „Nach oben“ etwas bewirkt — die eine Regel für die Oberfläche (VoiceOver bietet nur Gültiges an).
    public static func canMoveUp(rows: [EPGSourceRow], id: UUID) -> Bool { moveUp(rows: rows, id: id).plan != .none }

    /// Ob „Nach unten“ etwas bewirkt.
    public static func canMoveDown(rows: [EPGSourceRow], id: UUID) -> Bool { moveDown(rows: rows, id: id).plan != .none }

    /// Die Zeilen in der vorläufigen Folge: genannte zuerst in dieser Folge, unbekannte (neu eingetroffene) danach
    /// in ihrer bisherigen Folge, nicht mehr vorhandene entfallen. Ohne vorläufige Folge bleibt es bei `rows`.
    public static func applying(pending: [UUID]?, to rows: [EPGSourceRow]) -> [EPGSourceRow] {
        guard let pending else { return rows }
        var byID: [UUID: EPGSourceRow] = [:]
        for row in rows { byID[row.id] = row }
        var seen = Set<UUID>()
        var result: [EPGSourceRow] = []
        for id in pending {
            if let row = byID[id], seen.insert(id).inserted { result.append(row) }
        }
        result += rows.filter { !seen.contains($0.id) }
        return result
    }
}

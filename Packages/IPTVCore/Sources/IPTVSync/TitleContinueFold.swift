import Foundation
import IPTVModels

/// **Die reine Faltung der Weiterschauen-Reihe** (B-908 P6-4a, Plan §30.b D): Mehrere Fassungen desselben Titels
/// erscheinen als **eine** Karte, und zwar die der **jüngsten sichtbaren, freien** Zeile. Die Eingabe ist die
/// Reihenfolge „jüngster zuerst", je Stream nur die jüngste Zeile. Die Datei rechnet nur (kein Kontext, kein Abruf,
/// keine Identitätsquelle): Wer eine Identität liefert, entscheidet der Aufrufer über `TitleListAnchors`.
///
/// Zwei Zustände:
/// - `open`: eine offene Zeile; sie ist eine Karte, wenn sie sichtbar und frei ist.
/// - `done`: ein **Unterdrücker** (Film fertig oder entfernt). Er zeigt nie eine Karte, verbraucht aber seine
///   Identität: Eine ältere offene Fassung desselben Titels erscheint dann nicht.
///
/// Der Plan läuft in Blöcken, damit der Aufrufer nicht alle Zeilen auflösen muss. Hinter dem Not-Ventil
/// (`maxBlocks`) gilt für den Rest die heutige Regel je Stream (`tail`).
public enum TitleContinueFold {
    public enum State: Sendable, Equatable { case open, done }

    /// Eine Zeile der Folge. `index` ist der Platz in der Eingabe des Aufrufers und kommt im Plan zurück.
    public struct Item: Sendable, Equatable {
        public let index: Int
        public let kind: ChannelKind
        /// Die gespeicherte Titel-Kennung der Fortschrittszeile (`WatchProgress.titleKey`), falls gesetzt.
        public let storedTitleKey: String?
        public let state: State

        public init(index: Int, kind: ChannelKind, storedTitleKey: String?, state: State) {
            self.index = index
            self.kind = kind
            self.storedTitleKey = storedTitleKey
            self.state = state
        }
    }

    /// Höchstens so viele Zeilen je Block (wie `TitleListAnchors.blockSize`).
    public static let blockSize = 50
    /// Not-Ventil: höchstens so viele Blöcke werden aufgelöst; der Rest ist der `tail`.
    public static let maxBlocks = 8

    /// **Der Plan** (rein): Die Folge endet an der letzten offenen Zeile, ein Unterdrücker, der nichts unterdrücken kann,
    /// entfällt (Vorfilter), der Rest wird in Blöcke zu `blockSize` geteilt. Mehr als `maxBlocks` Blöcke gibt es nicht;
    /// die übrigen Zeilen stehen im `tail` (in Reihenfolge, Unterdrücker eingeschlossen, die der Aufrufer ignoriert).
    ///
    /// **Vorfilter:** Ein Unterdrücker mit gespeicherter, nicht leerer Kennung entfällt, wenn keine **ältere** offene
    /// Zeile derselben Art dieselbe oder eine leere (oder fehlende) Kennung trägt. Ein Unterdrücker ohne Kennung bleibt:
    /// Seine Identität kennt erst der Anker.
    public static func walkPlan(_ items: [Item], blockSize: Int, maxBlocks: Int) -> (blocks: [[Int]], tail: [Int]) {
        guard blockSize > 0, maxBlocks > 0, let lastOpen = items.lastIndex(where: { $0.state == .open }) else {
            return ([], [])
        }
        let kept = items[...lastOpen].enumerated().filter { position, item in
            item.state == .open || canSuppress(item, olderItems: items[(position + 1)...lastOpen])
        }.map(\.element.index)
        var blocks: [[Int]] = []
        var cursor = 0
        while cursor < kept.count, blocks.count < maxBlocks {
            blocks.append(Array(kept[cursor..<min(cursor + blockSize, kept.count)]))
            cursor += blockSize
        }
        return (blocks, Array(kept[min(cursor, kept.count)...]))
    }

    private static func canSuppress(_ suppressor: Item, olderItems: ArraySlice<Item>) -> Bool {
        guard let key = suppressor.storedTitleKey, !key.isEmpty else { return true }
        return olderItems.contains { older in
            guard older.state == .open, older.kind == suppressor.kind else { return false }
            return older.storedTitleKey.map { $0.isEmpty || $0 == key } ?? true
        }
    }

    /// **Die Vereinigung der Elternserien** (B-908 P6-4b, Plan §30.b D 6, O7): Eine Xtream-Folge ohne Stempel hat keine eigene
    /// Elternserie. Tragen die **gestempelten** Zeilen mit gleicher Quelle und gleichem Serientitel Elternserien, die alle
    /// dieselbe Kennung ergeben, gilt diese Kennung auch für die ungestempelte Zeile. `nil` heißt: keine Vereinigung (leer,
    /// uneinig oder eine Zeile ohne Kennung), dann gilt die heutige Identität über den Serientitel.
    ///
    /// **Der Aufrufer reicht nur Zeilen herein, deren Elternserie eine Identität bekam** (streng frei, gelistet, nicht leere
    /// Kennung; Q3). Eine gesperrte oder ausgeblendete gestempelte Zeile wird ignoriert, nie als `nil` mitgegeben: Sonst
    /// bräche sie die Vereinigung ab, und die Kartenzahl verriete Fortschritt in einer gesperrten Fassung.
    public static func unified(parentKeys: [String?]) -> String? {
        guard let first = parentKeys.first, let key = first, !key.isEmpty else { return nil }
        return parentKeys.allSatisfy { $0 == key } ? key : nil
    }

    /// **Die Faltung selbst:** Die Zeilen kommen „jüngster zuerst" nacheinander. Ohne Identität gilt das heutige
    /// Verhalten (eine offene Zeile ist eine Karte, ein Unterdrücker keine). Mit Identität gewinnt die erste Zeile; ein
    /// Unterdrücker verbraucht die Identität, ohne eine Karte zu ergeben.
    public struct Folder {
        private var seen = Set<AnyHashable>()

        public init() {}

        /// `true` heißt: Diese Zeile ist eine Karte.
        public mutating func take(identity: AnyHashable?, state: State) -> Bool {
            if let identity, !seen.insert(identity).inserted { return false }
            return state == .open
        }
    }
}

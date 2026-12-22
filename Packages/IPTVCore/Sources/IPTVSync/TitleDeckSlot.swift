import Foundation
import IPTVModels

/// **Der Stempel eines Deck-Laufs** (B-908 P4a-2, Plan §24.3): wofür ein gelesenes Deck gilt — der Einstieg
/// (`TitleEntryRef`), der Sperrzähler (`ParentalControlModel.revision`) und der Katalogzähler
/// (`ParentalControlModel.catalogEpoch`). Beide Zähler **steigen nur**; ein Stempel kehrt deshalb nicht zurück,
/// und ein Deck unter einem alten Stempel kann nie wieder gelten.
///
/// Dazu kommt die Generation des Debug-Öffners (`TitleGroupingReadGate.generation`, nur steigend, im Release 0):
/// Ein Umschalten des Lese-Tors entwertet damit jeden Lauf und jeden Tipp, auch ohne Sperr- oder Katalogwechsel.
///
/// Der Aufrufer liest den Stempel **frisch** (nie gemerkt) aus dem Modell; dieser Typ kennt das Modell nicht.
public struct TitleDeckStamp: Sendable, Equatable, Hashable {
    public let entry: TitleEntryRef
    public let revision: Int
    public let catalogEpoch: Int
    public let gateGeneration: Int

    public init(entry: TitleEntryRef, revision: Int, catalogEpoch: Int, gateGeneration: Int = 0) {
        self.entry = entry
        self.revision = revision
        self.catalogEpoch = catalogEpoch
        self.gateGeneration = gateGeneration
    }
}

/// **Das Fach für das Deck einer Detailseite** (B-908 P4a-2, Plan §24.3, Schreibstelle S1): ein reiner Werttyp
/// ohne Oberfläche, Speicher und Uhr.
///
/// - `begin` zählt die Laufnummer hoch, merkt den Stempel des Starts und **leert** das Fach. Der Aufrufer
///   ruft es vor dem ersten `await` des Lesers; ab da zeigt das Fach nichts mehr, bis ein Lauf es füllt.
/// - `finish` schreibt **nur**, wenn (1) die Laufnummer die jüngste ist, (2) der Lauf nicht abgebrochen
///   wurde, (3) der Stempel von **jetzt** (`now`) noch der Stempel des Starts ist und (4) das Ergebnis ein
///   Deck für genau diesen Einstieg ist. Fehler (`nil`), `.ungrouped` und `.entryExcluded` schreiben nichts:
///   Ein Lesefehler ist nie eine Freigabe, und das Deck erteilt und entzieht keine Berechtigung.
/// - `deck(now:)` liefert das Deck nur unter einem Stempel, der dem des Laufs gleicht.
///
/// **Entscheid zu B3:** `finish` prüft Laufnummer **und** Stempel **und** Abbruch — es gibt
/// nicht nur eine Anzeige-Garantie. Begründung: Zwischen einer Stempeländerung und dem nächsten `begin` (die
/// Ersatz-Task startet erst nach dem nächsten Zeichnen) trägt die Laufnummer noch den alten Lauf. Ohne die
/// Stempelprüfung schriebe dieser alte Erfolg ein Deck ins Fach, und erst `deck(now:)` hielte es zurück. So
/// bleibt das Fach schon an der Schreibstelle leer; `deck(now:)` ist der zweite Gurt an der Lesestelle.
public struct TitleDeckSlot: Sendable, Equatable {
    /// Die Nummer des jüngsten Laufs (0 vor dem ersten `begin`).
    public private(set) var run = 0
    private var stamp: TitleDeckStamp?
    private var held: TitleVersionDeck?

    public init() {}

    /// Beginnt einen Lauf unter `stamp`: Laufnummer hoch, Fach leer. Liefert die Nummer des Laufs.
    @discardableResult
    public mutating func begin(_ stamp: TitleDeckStamp) -> Int {
        run += 1
        self.stamp = stamp
        held = nil
        return run
    }

    /// Schließt einen Lauf ab (Schreibstelle S1). Liefert, ob das Deck ins Fach kam.
    /// - Parameters:
    ///   - run: die Nummer, die `begin` für diesen Lauf lieferte.
    ///   - now: der **frisch gelesene** Stempel zum Zeitpunkt des Schreibens.
    ///   - result: das Ergebnis des Deck-Lesers; `nil` heißt Lesefehler.
    ///   - isCancelled: ob der Lauf abgebrochen wurde.
    @discardableResult
    public mutating func finish(
        run: Int, now: TitleDeckStamp, result: TitleVersionDeckResult?, isCancelled: Bool
    ) -> Bool {
        guard !isCancelled, run == self.run, let stamp, stamp == now,
              let deck = result?.deck, deck.entry == stamp.entry
        else { return false }
        held = deck
        return true
    }

    /// Das gehaltene Deck, nur unter einem Stempel, der dem des Laufs gleicht.
    public func deck(now: TitleDeckStamp) -> TitleVersionDeck? {
        guard let stamp, stamp == now else { return nil }
        return held
    }
}

import Foundation
import IPTVModels

/// **Die frei wählbaren Fassungen einer M3U-Serie** (B-908 P4c-2, Plan §26.3): Geschwister von `TitleVersionDeck`
/// für das Serienverzeichnis. Die Doppelung ist bewusst — die geprüften Typen der Film- und Xtream-Seite bleiben
/// unberührt.
///
/// Die Zeilen stammen aus **einer** `LockedRead`-Klammer. Eine Fassung steht nur im Deck, wenn das Gruppen-Urteil des
/// Tors (`ContentLockTarget.group`) ihre Gruppe ebenfalls freigäbe (das Verzeichnis kennt nur die Kategorie-Sperre).
/// Der Einstieg steht immer in der Liste (sonst liefert der Leser kein Deck).
public struct SeriesDirectoryDeck: Sendable, Equatable {
    public let entry: SeriesDirectoryRef
    /// Die Suchkennung des Einstiegs (aus dem Snapshot der Seite, im selben Leseversuch gegen die Zeile bestätigt).
    public let titleKey: String
    public let generation: UUID?
    /// In Verzeichnis-Reihenfolge, höchstens `TitleVersionLookup.versionCap`; je Zeile eine volle Verzeichnisidentität.
    public let versions: [CachedSeriesSnapshot]

    public init(entry: SeriesDirectoryRef, titleKey: String, generation: UUID?, versions: [CachedSeriesSnapshot]) {
        self.entry = entry
        self.titleKey = titleKey
        self.generation = generation
        self.versions = versions
    }
}

/// **Was der Verzeichnis-Deck-Leser über einen Einstieg sagt** (Bedeutung wie `TitleVersionDeckResult`).
public enum SeriesDirectoryDeckResult: Sendable, Equatable {
    /// Fehlendes Deck ohne positive Freigabe: Tor oder Schalter zu, Stempel veraltet oder gewechselt, Kennung leer
    /// oder nicht mehr die der Zeile, Einstieg nicht in der Liste (auch jenseits des Deckels). Nie ein Freigabe-Urteil.
    case ungrouped
    /// Die Gruppe des Einstiegs ist gesperrt, oder „alles gesperrt". Ein Aufrufer gibt dann keine Aktion frei.
    case entryExcluded
    case deck(SeriesDirectoryDeck)

    public var deck: SeriesDirectoryDeck? {
        if case .deck(let deck) = self { return deck }
        return nil
    }
}

/// **Das Fach für das Verzeichnis-Deck einer M3U-Serienseite** (B-908 P4c-2, Schreibstelle S1): Geschwister von
/// `TitleDeckSlot` mit derselben Regel. Der Stempel trägt den Einstieg als `TitleEntryRef.directory`.
///
/// `begin` zählt hoch und leert; `finish` schreibt nur für den jüngsten, nicht abgebrochenen Lauf unter dem
/// Stempel von jetzt und nur ein Deck für genau diesen Einstieg. Fehler, `.ungrouped` und `.entryExcluded`
/// schreiben nichts; `deck(now:)` liefert nur unter einem Stempel, der dem des Laufs gleicht.
public struct SeriesDirectoryDeckSlot: Sendable, Equatable {
    public private(set) var run = 0
    private var stamp: TitleDeckStamp?
    private var held: SeriesDirectoryDeck?

    public init() {}

    @discardableResult
    public mutating func begin(_ stamp: TitleDeckStamp) -> Int {
        run += 1
        self.stamp = stamp
        held = nil
        return run
    }

    @discardableResult
    public mutating func finish(
        run: Int, now: TitleDeckStamp, result: SeriesDirectoryDeckResult?, isCancelled: Bool
    ) -> Bool {
        guard !isCancelled, run == self.run, let stamp, stamp == now,
              let deck = result?.deck, TitleEntryRef.directory(deck.entry) == stamp.entry
        else { return false }
        held = deck
        return true
    }

    public func deck(now: TitleDeckStamp) -> SeriesDirectoryDeck? {
        guard let stamp, stamp == now else { return nil }
        return held
    }
}

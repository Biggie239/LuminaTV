import Foundation

/// **Wann reserviert der Detailkopf leere Zeilen?** (B-898 R5a, Nutzerentscheid 2026-11-22,
/// PR #755) Meta-Zeile und Wertungsreihe halten ihren Platz, **solange ein
/// Ladeversuch läuft** — es können Daten kommen, und nichts soll springen. Das Ende eines Versuchs lässt alles
/// entfallen, wofür keine Daten da sind; ob der Versuch
/// erfolgreich war, scheiterte oder still leer blieb, ist gleich. Jeder neue Versuch (Netzrückkehr, Sprach- oder
/// Schlüsselwechsel) reserviert wieder. Es gibt kein „bestätigtes Entfallen": Die Reservierung folgt nur dem Lauf.
///
/// Überlappende Versuche werden gezählt: Reserviert bleibt, solange mindestens einer läuft. Ein Abbruch zählt
/// wie ein Ende. Der sichtbare Zustand folgt allein aus „läuft einer?“ und den aktuell vorhandenen Angaben, nie
/// aus der Reihenfolge der Enden (PR #755). Ein Ende, das zu einem anderen Titel gehört (veralteter
/// Nachlauf), bleibt wirkungslos — jeder Versuch trägt seine eigene Kennung (`Attempt`).
///
/// Das Ende liefert der Screen aus dem **Ende seines Ladelaufs** (`.task`) — kein neuer Ladezustand.
public struct DetailHeadReservation: Equatable, Sendable {
    /// Ein laufender Ladeversuch; der Screen reicht ihn an `settle` zurück. Die Kennung ist über Titelwechsel
    /// hinweg eindeutig: Ein verspätetes Ende eines alten Versuchs trifft nie einen neueren — auch nicht nach
    /// einem Rückwechsel zum selben Titel in derselben, wiederverwendeten Ansicht (PR #755).
    public struct Attempt: Equatable, Sendable {
        let id: Int
    }

    public private(set) var owner: String?
    /// Die laufenden Ladeversuche des aktuellen Titels.
    private var running: Set<Int> = []
    private var nextID = 0
    /// Ist der Textblock noch gehalten (B-972)? Dann steht jede Zeile reserviert, auch wenn der Versuch schon endete.
    private var isHeld = false
    /// Steht eine Wertungsantwort noch aus (B-972)? Dann hält allein die Wertungsreihe ihren Platz.
    private var awaitsRatings = false

    public init() {}

    /// Läuft ein Ladeversuch, ist der Textblock gehalten — oder hat noch gar keiner begonnen? Daraus — und aus den
    /// **aktuell vorhandenen** Angaben — folgt der sichtbare Zustand direkt; die Reihenfolge von Abschluss und Abbruch
    /// überlappender Versuche spielt keine Rolle (PR #755).
    private var isLoadingHead: Bool { owner == nil || !running.isEmpty || isHeld }

    /// Wie `isLoadingHead`, dazu eine noch ausstehende Wertungsantwort.
    public var isLoading: Bool { isLoadingHead || awaitsRatings }

    /// **Die Reservierung für eine Zeichnung** (B-972): der Stand der Ladeversuche, ergänzt um zwei abgeleitete Angaben
    /// des Screens. Beides sind keine Versuche, sondern reine Folgen seines Zustands — es gibt nichts zu beenden und
    /// nichts, was ein verspäteter Rücklauf treffen könnte.
    public func showing(isHeld: Bool, awaitsRatings: Bool) -> DetailHeadReservation {
        var copy = self
        copy.isHeld = isHeld
        copy.awaitsRatings = awaitsRatings
        return copy
    }

    /// Ein Ladeversuch für `owner` beginnt: Ein anderer Titel beginnt neu; in jedem Fall wird neu reserviert.
    /// **Nicht nach einem `await` aufrufen** — ein anderer Titel setzte den Besitzer zurück und verwürfe die
    /// Versuche des neuen Titels (Plan 17 Punkt 1).
    @discardableResult
    public mutating func begin(owner newOwner: String) -> Attempt {
        if owner != newOwner {
            owner = newOwner
            running = []
        }
        nextID += 1
        running.insert(nextID)
        return Attempt(id: nextID)
    }

    /// Ein Versuch ist zu Ende — erfolgreich, gescheitert, still leer oder abgebrochen. Läuft kein anderer mehr,
    /// entfällt jede Zeile ohne Angaben. Das Ende eines Versuchs, der
    /// nicht mehr läuft (anderer oder früherer Titel), bleibt wirkungslos.
    public mutating func settle(_ attempt: Attempt) {
        running.remove(attempt.id)
    }

    public func reservesMeta(hasMeta: Bool) -> Bool { hasMeta || isLoadingHead }
    public func reservesRatings(hasRatings: Bool) -> Bool { hasRatings || isLoading }
    /// Apple TV (B-898 R6a): Die Beschreibung (zwei Zeilen in der Bühne) hält ihren Platz, solange ein Ladeversuch läuft —
    /// an derselben Stelle stehen dann die Ladeanzeige oder, nach einem Fehler, die Meldung.
    public func reservesDescription(hasDescription: Bool) -> Bool { hasDescription || isLoading }
}

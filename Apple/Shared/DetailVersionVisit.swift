import Foundation
import IPTVModels
import IPTVSync

/// **Der Besuch einer Filmseite** (B-908 P4a-2, Plan §24.3): was die Hülle `MovieDetailEntry` über die Fassungswahl
/// hält — reiner Werttyp, ohne Oberfläche, Speicher und Uhr.
///
/// - **Betriebsart eingefroren (D3):** Ob die Fassungswahl auf dieser Seite arbeitet, wird beim Erzeugen des
///   Besuchs festgelegt (Lese-Tor, Nutzerschalter, Filmzeile, Plattform) und ändert sich nie mehr. Ein
///   Schalterwechsel wirkt beim nächsten Öffnen. Ausgeschaltet ist die Seite wörtlich die Basisseite des Einstiegs.
/// - **Besuchsnummer:** steigt bei jedem Wechsel. Ein Menüeintrag, der vor dem Wechsel entstand, ist danach nie
///   mehr gültig — auch nicht nach A→B→A (B3).
/// - **Besitzer der gewechselten Fassung:** Die Fassung gehört dem Einstieg, für den sie gewählt wurde. Wird die
///   Hülle für einen anderen Einstieg wiederverwendet, gilt die gewechselte Fassung dort nicht.
struct DetailVersionVisit: Equatable {
    /// Die gewechselte Fassung samt dem Einstieg, dem sie gehört. Bei Serien (B-908 P4c-1) trägt sie zusätzlich die
    /// Übernahme (nur Zahlen, `SeriesVersionCarry`); sie gehört demselben Einstieg wie die Fassung selbst.
    struct Switched: Equatable {
        let owner: TitleEntryRef
        let row: CachedChannelSnapshot
        var carry: SeriesVersionCarry?
        /// B-908 P4e-2: der einmalige Start nach dem Wechsel aus der Fehleransicht (nur Filme).
        var autostart: DetailAutostart?
    }

    /// Ob die Fassungswahl auf dieser Seite arbeitet — beim Erzeugen eingefroren.
    let isOperating: Bool
    private(set) var number = 0
    private(set) var switched: Switched?
    /// Der Einstieg, an dessen Identität dieser Besuch gebunden ist. Ein Besuch ohne Bindung (nur die
    /// Vorlage der Hülle) wechselt nie; jeder Rückruf eines anderen Einstiegs scheitert an dieser Bindung.
    private(set) var owner: TitleEntryRef?

    /// - Parameters:
    ///   - kind: Art des Einstiegs; nur Filme (`.vod`) arbeiten mit der Fassungswahl.
    ///   - gateOpen: `TitleGroupingReadGate.isOpen` im Moment des Erzeugens.
    ///   - userEnabled: der Nutzerschalter im Moment des Erzeugens.
    ///   - platformAllows: die Plattform-Naht (Vorgabe an; seit B-908 P4d-2 gilt die Fassungswahl auch auf dem Apple TV). Nur Tests und der Prüfstand setzen sie.
    init(
        kind: ChannelKind, gateOpen: Bool, userEnabled: Bool, platformAllows: Bool = true
    ) {
        isOperating = platformAllows && gateOpen && userEnabled && kind == .vod
    }

    private init(isOperating: Bool) {
        self.isOperating = isOperating
    }

    /// **Die Betriebsart einer Xtream-Serienseite** (B-908 P4c-1, Plan §26.3): zweite Fabrik neben dem
    /// Film-Initialisierer, der Serien weiterhin nie anschaltet. Wie dort beim Erzeugen eingefroren.
    /// - Parameter isXtream: Seriendetail mit Fassungswahl gibt es nur für Xtream-Quellen.
    static func series(
        gateOpen: Bool, userEnabled: Bool, isXtream: Bool, platformAllows: Bool = true
    ) -> DetailVersionVisit {
        DetailVersionVisit(isOperating: platformAllows && gateOpen && userEnabled && isXtream)
    }

    /// Derselbe Besuch, gebunden an die Identität von `entry` — der Zustand der Seite gehört diesem Einstieg.
    func bound(to entry: CachedChannelSnapshot) -> DetailVersionVisit {
        var copy = self
        copy.owner = Self.entryRef(of: entry)
        return copy
    }

    /// Der Einstieg als Kennung des Decks (Filme und Xtream-Serien).
    static func entryRef(of snapshot: CachedChannelSnapshot) -> TitleEntryRef? {
        guard let sourceID = snapshot.sourceID else { return nil }
        switch snapshot.kind {
        case .vod: return .film(sourceID: sourceID, streamID: snapshot.streamID)
        case .series: return .series(sourceID: sourceID, streamID: snapshot.streamID)
        case .live: return nil
        }
    }

    /// Die Fassung, deren Basisseite jetzt gezeigt wird: die gewechselte, wenn sie diesem Einstieg gehört, sonst
    /// der Einstieg selbst. Ausgeschaltet immer der Einstieg.
    func shown(for entry: CachedChannelSnapshot) -> CachedChannelSnapshot {
        guard isOperating, let switched, let owner, switched.owner == owner, owner == Self.entryRef(of: entry)
        else { return entry }
        return switched.row
    }

    /// Ob dieser Besuch für `entry` schon gewechselt hat (auch über A→B→A zurück zur Ausgangsfassung). Die bevorzugte
    /// Folge aus Weiterschauen gilt nur davor (B-908 P4c-1, VS5).
    func hasSwitched(for entry: CachedChannelSnapshot) -> Bool {
        guard isOperating, let switched, let owner else { return false }
        return switched.owner == owner && owner == Self.entryRef(of: entry)
    }

    /// Die Übernahme der gewechselten Fassung — nur gültig, wenn diese Fassung diesem Einstieg gehört (wie `shown`).
    func carry(for entry: CachedChannelSnapshot) -> SeriesVersionCarry? {
        hasSwitched(for: entry) ? switched?.carry : nil
    }

    /// **Der Wechsel (Schreibstelle S2)**: synchron, ohne `await`. Der Aufrufer hat die Mitgliedschaft im jetzt
    /// gezeigten Deck, den Deck-Lauf und den Stempel unmittelbar vorher geprüft (`DetailVersionChoice.resolve`);
    /// hier steht die Prüfung des Besuchs: gleiche Nummer, **gleiche Einstiegsidentität wie die Bindung** (ein Rückruf
    /// eines früheren Einstiegs schreibt nichts), gleiche Quelle und Art, nicht die gezeigte Fassung selbst.
    /// - Returns: ob gewechselt wurde.
    @discardableResult
    mutating func switchTo(
        _ row: CachedChannelSnapshot, entry: CachedChannelSnapshot, visit: Int, carry: SeriesVersionCarry? = nil,
        autostart: DetailAutostart? = nil
    ) -> Bool {
        guard isOperating, visit == number, let owner, owner == Self.entryRef(of: entry),
              row.kind == entry.kind, row.sourceID == entry.sourceID,
              row.streamID != shown(for: entry).streamID
        else { return false }
        switched = Switched(owner: owner, row: row, carry: carry, autostart: autostart)
        number += 1
        return true
    }

    /// Der offene Autostart-Auftrag der Seite mit der Besuchsnummer `visit` (nur Anzeige der Hülle, nie verbrauchend).
    func autostart(visit: Int) -> DetailAutostart? {
        guard isOperating, visit == number else { return nil }
        return switched?.autostart
    }

    /// **Verbraucht den Auftrag** (S-A, A7): genau einmal, nur für die Seite des jetzigen Besuchs. Jeder Start, der
    /// Wechsel in den Hintergrund und jeder Ersatzwechsel ruft das; nur ein gültiger Auftrag startet danach.
    mutating func takeAutostart(visit: Int) -> DetailAutostart? {
        guard isOperating, visit == number, let taken = switched?.autostart else { return nil }
        switched?.autostart = nil
        return taken
    }

    /// Hält den ersten Standlauf der neuen Seite im Auftrag fest; ein späterer Lauf macht ihn ungültig.
    mutating func pinAutostart(run: Int, visit: Int) {
        guard isOperating, visit == number, switched?.autostart?.standRun == nil else { return }
        switched?.autostart?.standRun = run
    }
}

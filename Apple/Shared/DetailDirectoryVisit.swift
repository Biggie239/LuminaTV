import Foundation
import IPTVModels
import IPTVSync

/// **Der Besuch einer M3U-Serienseite** (B-908 P4c-2, Plan §26.3): Geschwister von `DetailVersionVisit` für das
/// Serienverzeichnis — dieselben Regeln, die Identität ist aber die Verzeichnisidentität (`SeriesDirectoryRef`:
/// Quelle, Gruppe, `seriesKey`) statt einer Stream-Kennung. Reiner Werttyp ohne Oberfläche, Speicher und Uhr.
///
/// - **Betriebsart eingefroren (D3):** Lese-Tor, Nutzerschalter, M3U-Quelle und Plattform werden beim Erzeugen
///   festgelegt und ändern sich nie mehr. Ausgeschaltet ist die Seite wörtlich die Basisseite des Einstiegs.
/// - **Besuchsnummer:** steigt bei jedem Wechsel; ein Menüeintrag aus der Zeit davor ist danach nie mehr gültig.
/// - **Besitzer:** Die gewechselte Fassung samt Übernahme gehört dem Einstieg, für den sie gewählt wurde.
struct DetailDirectoryVisit: Equatable {
    /// Die gewechselte Fassung samt dem Einstieg, dem sie gehört, und der Übernahme (nur Zahlen).
    struct Switched: Equatable {
        let owner: SeriesDirectoryRef
        let row: CachedSeriesSnapshot
        let carry: SeriesVersionCarry?
    }

    /// Ob die Fassungswahl auf dieser Seite arbeitet — beim Erzeugen eingefroren.
    let isOperating: Bool
    private(set) var number = 0
    private(set) var switched: Switched?
    /// Der Einstieg, an dessen Identität dieser Besuch gebunden ist. Ein Besuch ohne Bindung wechselt nie.
    private(set) var owner: SeriesDirectoryRef?

    /// - Parameters:
    ///   - gateOpen: `TitleGroupingReadGate.isOpen` im Moment des Erzeugens.
    ///   - userEnabled: der Nutzerschalter im Moment des Erzeugens.
    ///   - isM3U: Verzeichnis-Serien gibt es nur in M3U-Quellen.
    ///   - platformAllows: die Plattform-Naht (Vorgabe an; seit B-908 P4d-2 gilt die Fassungswahl auch auf dem Apple TV).
    init(
        gateOpen: Bool, userEnabled: Bool, isM3U: Bool, platformAllows: Bool = true
    ) {
        isOperating = platformAllows && gateOpen && userEnabled && isM3U
    }

    /// Derselbe Besuch, gebunden an die Identität von `entry`.
    func bound(to entry: CachedSeriesSnapshot) -> DetailDirectoryVisit {
        var copy = self
        copy.owner = SeriesDirectoryRef(entry)
        return copy
    }

    /// Die Fassung, deren Basisseite jetzt gezeigt wird: die gewechselte, wenn sie diesem Einstieg gehört, sonst der
    /// Einstieg selbst. Ausgeschaltet immer der Einstieg.
    func shown(for entry: CachedSeriesSnapshot) -> CachedSeriesSnapshot {
        guard isOperating, let switched, let owner, switched.owner == owner, owner == SeriesDirectoryRef(entry)
        else { return entry }
        return switched.row
    }

    /// Ob dieser Besuch für `entry` schon gewechselt hat (auch über A→B→A zurück zur Ausgangsfassung).
    func hasSwitched(for entry: CachedSeriesSnapshot) -> Bool {
        guard isOperating, let switched, let owner else { return false }
        return switched.owner == owner && owner == SeriesDirectoryRef(entry)
    }

    /// Die Übernahme der gewechselten Fassung — nur gültig, wenn sie diesem Einstieg gehört.
    func carry(for entry: CachedSeriesSnapshot) -> SeriesVersionCarry? {
        hasSwitched(for: entry) ? switched?.carry : nil
    }

    /// **Der Wechsel (Schreibstelle S2)**: synchron, ohne `await`. Der Aufrufer hat Mitgliedschaft, Deck-Lauf und
    /// Stempel unmittelbar vorher geprüft (`DetailVersionChoice.resolve(directoryDeck:…)`); hier steht die Prüfung des
    /// Besuchs: gleiche Nummer, gleiche Einstiegsidentität wie die Bindung, gleiche Quelle, nicht die gezeigte
    /// Fassung selbst.
    /// - Returns: ob gewechselt wurde.
    @discardableResult
    mutating func switchTo(
        _ row: CachedSeriesSnapshot, entry: CachedSeriesSnapshot, visit: Int, carry: SeriesVersionCarry? = nil
    ) -> Bool {
        guard isOperating, visit == number, let owner, owner == SeriesDirectoryRef(entry),
              let target = SeriesDirectoryRef(row), target.sourceID == owner.sourceID,
              target != SeriesDirectoryRef(shown(for: entry))
        else { return false }
        switched = Switched(owner: owner, row: row, carry: carry)
        number += 1
        return true
    }

    /// Die Kennung eines Menüeintrags: die volle Verzeichnisidentität (Gruppe und `seriesKey`). Derselbe `seriesKey`
    /// in zwei Sprachgruppen ist regulär und darf nicht verschmelzen; Trenner ist U+001F wie bei `CachedSeriesSnapshot.id`.
    static func menuID(_ ref: SeriesDirectoryRef) -> String {
        "\(ref.groupTitle ?? "")\u{1F}\(ref.seriesKey)"
    }
}

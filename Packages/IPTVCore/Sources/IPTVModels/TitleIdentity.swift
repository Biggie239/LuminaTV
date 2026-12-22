import Foundation

/// **Die Titel-Kennung** (B-908, Plan 3.1) — eine Zeichenkette je Katalogeintrag. Einträge
/// derselben (Quelle, Art) mit gleicher Kennung sind Fassungen desselben Titels. Leer heißt
/// „wird nicht zusammengefasst".
///
/// | Form | Bedeutung |
/// |---|---|
/// | `t:<Nummer>` | Nummerngruppe: gleiche TMDB-Nummer, Jahr liegt im Kernfenster (`TitleGrouping.coreYears`: drei Jahre mit den meisten Einträgen, Gleichstand → stärkeres Mitteljahr, dann früheres) oder fehlt |
/// | `t:<Nummer>:<Jahr>` | Ausreißer: gleiche Nummer, Jahr außerhalb des Kernfensters |
/// | `n:<Vergleichstitel>\|<Jahr>` | Titel-und-Jahr-Gruppe |
/// | leer | kein Jahr und keine Nummer, Live-Sender, M3U-Folgenzeilen |
///
/// Reine Wertlogik ohne I/O. Die Zuordnung selbst (sie hängt von allen Einträgen ab) steht in
/// `TitleGrouping.assign`.
public enum TitleIdentity {
    /// Version der Regeln aus Plan 3.2. Ändert sich eine Regel, steigt sie; gespeicherte
    /// Kennungen mit älterer Version gelten dann als nicht zusammengefasst.
    public static let ruleVersion = 1

    /// „Wird nicht zusammengefasst."
    public static let none = ""

    /// `t:<Nummer>`
    public static func number(_ number: Int) -> String { "t:\(number)" }

    /// `t:<Nummer>:<Jahr>`
    public static func outlier(number: Int, year: Int) -> String { "t:\(number):\(year)" }

    /// `n:<Vergleichstitel>|<Jahr>` aus dem Schlüssel von `nameKey(for:)`.
    public static func name(key: String) -> String { "n:\(key)" }

    /// `<Vergleichstitel>|<Jahr>` für einen Namen, sonst `nil` — ohne plausibles Jahr oder mit
    /// leerem Vergleichstitel gibt es keinen Namensschlüssel („ohne Jahr nie").
    public static func nameKey(for name: String) -> String? {
        guard let year = TitleSanitizer.identityYear(name) else { return nil }
        return nameKey(for: name, year: year)
    }

    /// Wie `nameKey(for:)`, mit bereits ermitteltem Jahr; spart der Gruppierung einen zweiten
    /// Jahres-Durchgang je Zeile.
    static func nameKey(for name: String, year: Int) -> String? {
        let title = TitleSanitizer.matchTitle(name)
        return title.isEmpty ? nil : "\(title)|\(year)"
    }
}

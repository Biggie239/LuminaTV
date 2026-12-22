import Foundation

/// **Der Anzeigename als gespeicherter Wert** (B-724) — die beiden Bausteine, die der Importpfad
/// braucht, damit Sortierung und Anzeige dieselbe Regel tragen.
///
/// Bewusst neben `TitleSanitizer` statt darin: Diese Datei beantwortet nicht „wie bereinige ich
/// einen Titel", sondern „welcher Titel wird gespeichert, und woran erkenne ich, ob ein
/// gespeicherter noch gilt". Zwei Fragen, zwei Dateien — und die Bereinigung bleibt unter ihrer
/// Längengrenze.
extension TitleSanitizer {
    /// **Version des Anzeigenamens** (B-724) — die Zahl, an der hängt, ob ein gespeicherter
    /// Sortiertitel noch zu `displayTitle` passt.
    ///
    /// **Warum es sie geben muss:** Seit B-724 wird das Ergebnis von `displayTitle` beim Import in
    /// eine Spalte geschrieben und der Katalog danach sortiert. Angezeigt wird der Titel dagegen
    /// weiterhin bei jedem Aufbau frisch berechnet. Beide stimmen nur überein, solange die
    /// gespeicherte Fassung mit derselben Regel entstanden ist wie die berechnete.
    ///
    /// **Wer diese Funktion ändert, erhöht diese Zahl** — und zwar immer. Ohne das laufen Anzeige
    /// und Sortierung auf jedem Bestandsgerät still auseinander, dauerhaft und ohne Fehlermeldung:
    /// Das Raster zeigt den neuen Titel und sortiert nach dem alten. Die bekannte offene Grenze
    /// („(GER DUB)" bleibt sichtbar) ist genau so ein künftiger Anlass.
    ///
    /// Eine Quelle, deren Stempel kleiner ist als diese Zahl, sortiert bis zu ihrer nächsten
    /// Aktualisierung nach dem Rohnamen — dem Verhalten von vor B-724. Das ist kein Rückschritt,
    /// nur der vorherige Stand; Begründung an `CachedSourceMeta.sortTitleVersion`.
    /// **3 seit B-716 (2026-08-26):** Der führende Erkennungspfad kennt jetzt zusätzliche
    /// Sprachcodes, Anbieter-Kürzel und zusammengesetzte Präfixe. Der Sprung *ist* die Migration —
    /// jede Quelle sortiert bis zu ihrer nächsten Aktualisierung nach dem Rohnamen und schreibt
    /// die Spalte dann mit den neuen Regeln. Ein Nachfüll-Lauf ist deshalb nicht nötig.
    /// **4 seit B-760 (2026-09-02):** Hinter einem eingebetteten Klammer-Jahr endet der Titel;
    /// Darsteller-, Reihen- und Sprachanhänge fallen. Auch dieser Sprung *ist* die Migration.
    /// **5 seit B-996 (2026-12-20):** Führende Fassungs-Kürzel fallen (`SD/CAM - `); eine reine Qualität
    /// (`HD - `) rückt hinter den Namen. Auch dieser Sprung *ist* die Migration.
    public static let displayTitleVersion = 5

    /// **Ab welchem Stempel die Sortierspalte dieser Art gilt** (B-996). Film und Serie brauchen die aktuelle Regel.
    /// Live speichert seit der ersten Fassung den Rohnamen (`catalogTitle`); eine neue Regel veraltet diese Spalte
    /// nicht. Sonst verlöre Live bei jedem Sprung bis zur nächsten Aktualisierung auch die Sendernummern (B-893).
    public static func requiredSortTitleVersion(isLive: Bool) -> Int {
        isLive ? 1 : displayTitleVersion
    }

    /// **Der Sortier- und Anzeigetitel eines Katalogeintrags** (B-724) — die eine Stelle, an der
    /// die Ausnahme für Live steht.
    ///
    /// Film und Serie zeigen den kurzen Titel, Live behält den Rohnamen: Ein Kürzel im Sendernamen
    /// gehört meist zum Sender und ist kein Anbieter-Tag (B-716-Entscheid). Diese Regel lag bis
    /// B-724 nur in der Kartenzuordnung der App. Seit der Importpfad denselben Wert **speichert**,
    /// muss sie an einer einzigen Stelle stehen — sonst schreibt der Import etwas anderes, als die
    /// Karte zeigt, und Sortierung und Anzeige laufen genau dort auseinander, wo sie sich treffen.
    public static func catalogTitle(_ raw: String, isLive: Bool) -> String {
        isLive ? raw : displayTitle(raw)
    }
}

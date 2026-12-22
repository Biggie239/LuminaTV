/// **Ob dieser Build den Jugendschutz (B-876) überhaupt anbietet** — die eine Build-Entscheidung.
///
/// Seit PR 9 `true`: Seite „Jugendschutz", Einstellungen-Tor und PIN-Blätter sind sichtbar. Ohne
/// gesetzte PIN bleibt das Verhalten unverändert (das Modell meldet `.noPIN`, nichts wird
/// versteckt oder gesperrt). Wer den Jugendschutz aus einem Build nehmen muss, setzt diese
/// Konstante in einem Ein-Zeilen-PR zurück auf `false`: Das Modell lädt und sperrt dann nichts.
public enum ParentalControlReleaseGate {
    public static let isOfferedInThisBuild = true
}

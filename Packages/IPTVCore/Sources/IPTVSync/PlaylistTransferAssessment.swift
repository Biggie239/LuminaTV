import Foundation

/// **Die entscheidbaren Teile der Playlist-Übertragung — ohne `URLSession`** (B-744).
///
/// Alles, was der Adapter im App-Target sonst selbst entschiede, steht hier: Ab wann eine Antwort
/// brauchbar ist, wie ein Fehler auf einen sanitierten Code fällt, und wie lange das System an
/// einer Übertragung arbeiten darf. Der Adapter hat kein Test-Ziel; was dort liegt, ist nur am
/// Gerät prüfbar. Deshalb wandert jede Regel, die eine Regel ist, hierher.
///
/// Dasselbe Motiv wie bei `DownloadTransferAssessment` — und dieselbe Grenze: Hier steht keine
/// Zustandsführung, nur Bewertung.
public enum PlaylistTransferAssessment {
    /// **Wie lange das System an einer Playlist arbeiten darf** (Nutzerentscheid 2026-08-27).
    ///
    /// Ohne eigenes Limit versucht eine Hintergrund-Sitzung bis zu **sieben Tage** still weiter
    /// (dieselbe Falle wie in B-676/B-682). Das Import-Vollbild zeigt währenddessen „läuft" und
    /// hat seit B-710 bewusst keinen Abbrechen-Knopf — der Nutzer säße also in einer Sackgasse,
    /// die sich selbst nie auflöst. Die Frist ist deshalb tragend, nicht kosmetisch.
    ///
    /// 30 Minuten: großzügig genug für eine große Playlist (Testanbieter A: ~50.000 Einträge) bei mäßigem
    /// Netz, aber weit unterhalb dessen, was das System von allein zuließe. Danach ein ehrlicher
    /// Fehler mit „Erneut versuchen".
    public static let resourceTimeout: TimeInterval = 30 * 60

    /// **Wie alt eine abgelegte Playlist höchstens sein darf, um noch verwendet zu werden.**
    ///
    /// Die Ablage existiert für den Fall, dass die Übertragung fertig wurde, die App aber vor dem
    /// Einlesen beendet war. Beim nächsten Öffnen soll dann nicht neu geladen werden.
    ///
    /// **Annahme, bewusst als solche markiert** (aus dem Umsetzungsplan übernommen, nicht
    /// gemessen): 12 Stunden. Die Grenze existiert überhaupt, weil ein „Aktualisieren", das
    /// stillschweigend Stunden alte Daten einspielt, eine Lüge wäre. Wer den Wert ändern will,
    /// ändert genau diese eine Zeile — die Tests hängen am Verhalten, nicht an der Zahl.
    public static let stagedFileMaximumAge: TimeInterval = 12 * 60 * 60

    /// **Darf eine abgelegte Playlist mit diesem Alter noch verwendet werden?**
    ///
    /// `nil` heißt „Alter nicht bestimmbar" und ist ausdrücklich **nicht** frisch: Eine Playlist
    /// unbekannten Alters einzuspielen wäre genau die stillschweigende Lüge, gegen die die Frist
    /// existiert.
    ///
    /// **Warum die untere Grenze da steht**: Ein Alter entsteht als
    /// „jetzt minus Änderungsdatum" und kann **negativ** werden — nach einer zurückgestellten
    /// Systemuhr oder bei einer Datei, deren Zeitstempel in der Zukunft liegt. Eine reine
    /// Obergrenze hielte so etwas für frisch, und zwar so lange, bis die Uhr aufgeholt hat.
    /// Ausgerechnet der Fall, für den die Frist gedacht ist — „diese Playlist ist zu alt" —
    /// verkehrte sich damit in unbegrenzte Gültigkeit. Die Prüfung ist deshalb ein geschlossenes
    /// Intervall, keine Obergrenze.
    ///
    /// **Eine Regel, zwei Aufrufer.** Abruf und Bereinigung fragen dieselbe Funktion; zwei
    /// getrennte Zeitregeln wären zwei Orte, an denen dieselbe Antwort auseinanderlaufen kann —
    /// und die Bereinigung trug den Fehler ursprünglich genauso.
    public static func isStagedFileFresh(age: TimeInterval?) -> Bool {
        guard let age else { return false }
        return (0...stagedFileMaximumAge).contains(age)
    }

    /// Das Urteil über eine Antwort: `nil`, wenn sie brauchbar ist, sonst der Fehler, mit dem sie
    /// nach außen geht.
    ///
    /// Nur eine 2xx-Antwort trägt eine Playlist. Alles andere ist eine Absage des Anbieters — auch
    /// dann, wenn ein Rumpf mitgeliefert wurde; eine HTML-Fehlerseite ist keine Playlist, und
    /// stillschweigend als Katalog eingelesen wäre sie schlimmer als ein ehrlicher Fehlschlag.
    ///
    /// Bewusst **eine** Funktion statt „ist brauchbar?" plus „welcher Fehler?": Zwei Funktionen
    /// für dieselbe Frage sind zwei Orte, an denen die Antwort auseinanderlaufen kann.
    public static func verdict(statusCode: Int) -> PlaylistTransferError? {
        (200...299).contains(statusCode) ? nil : PlaylistTransferError(code: .badServerResponse)
    }

    /// Der sanitierte Code zu einem Übertragungsfehler — **nie der Fehler selbst** (ADR 0002).
    ///
    /// `nil` für alles, was kein `URLError` ist: Dann gibt es keine belastbare Aussage über die
    /// Ursache, und der Aufrufer bleibt bei seinem neutralen Satz. Bewusst kein Raten.
    public static func failureCode(for error: any Error) -> URLError.Code? {
        (error as? URLError)?.code
    }
}

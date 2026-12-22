import Foundation

/// Welche Datei-Kürzel überhaupt in dauerhaften Zustand gelangen dürfen.
///
/// **Die Liste ist eine Sicherungsmaßnahme, keine Bequemlichkeit**
/// (PR #272): Der Teil hinter dem letzten Punkt ist bei Provider-Adressen keineswegs
/// immer eine Endung. `…/session.<access-token>` würde den Token als „Endung" speichern und damit
/// den Credential-Schutz aus ADR 0002 an genau der Stelle unterlaufen, die ihn sichern soll. Und
/// `…/play.php` würde eine Filmdatei als `.php` ablegen, was die Wiedergabe fehlleitet.
///
/// **Eine Positivliste, obwohl die Inhaltsprüfung eine Negativliste ist** — das ist kein
/// Widerspruch, sondern folgt aus der Frage: Dort heißt sie „ist das überhaupt ein Medium?", und
/// ein unbekannter Typ ist im Zweifel eines. Hier heißt sie „darf dieser Text in einen Dateinamen
/// wandern?", und da ist ein unbekannter Wert im Zweifel gefährlich. Fällt ein gültiges Kürzel
/// durch, kostet das nur den Rückgriff auf den Katalogwert der Zeile — ein durchgerutschter Token
/// kostet den Schutz.
///
/// **Eine gemeinsame Quelle für beide Wege.** Import und Download prüften dieselbe Sache zuvor
/// getrennt; die zweite Liste fehlte schlicht. Zwei Listen wären der eigentliche Fehler gewesen,
/// weil sie unbemerkt auseinanderdriften.
package enum MediaContainerExtension {

    /// Bewusst getrennt von `vodFileExtensions`: Die beantwortet „ist das VOD?", diese hier
    /// „darf das gespeichert werden?".
    package static let known: Set<String> = [
        "mp4", "m4v", "mov", "mkv", "avi", "ts", "m2ts", "mts", "m3u8", "mpd",
        "flv", "webm", "mpg", "mpeg", "wmv", "asf", "3gp", "ogv", "vob", "divx"
    ]

    /// Das Kürzel, wenn es eines ist — sonst `nil`.
    ///
    /// `nil` ist die nützliche Antwort: Die Registry-Tür greift dann auf den Katalogwert der
    /// Zeile zurück, der aus der Playlist stammt und nie aus einer Antwort-Adresse.
    package static func known(_ candidate: String?) -> String? {
        guard let candidate, !candidate.isEmpty else { return nil }
        let normalized = candidate.lowercased()
        return known.contains(normalized) ? normalized : nil
    }
}

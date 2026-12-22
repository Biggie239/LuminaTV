import Foundation
import OSLog

/// Logger-Katalog für `IPTVPlayerSession` (B-768).
///
/// **Die Kategorien tragen bewusst weiter das `App.`-Präfix**, obwohl dieser Code jetzt im Paket
/// liegt. Zwei dokumentierte Zusagen hängen daran, und beide sind
/// Filterausdrücke, die am Gerät eingetippt werden:
///
/// - `App.EPG` ist laut B-599 ausdrücklich der eine Kanal, „damit sich der komplette EPG-Weg am
///   Gerät mit einem einzigen Filter verfolgen lässt". Die Kanalliste schreibt weiterhin dorthin;
///   ein eigener Kanal für den Player-Anteil zerschnitte genau diese Spur.
/// - `App.StartupWatchdog` ist die B-555-Diagnosespur des Live-Starts. Sie beginnt in der App und
///   läuft im Player weiter — auch hier ist ein zweiter Kanal ein Rückschritt.
///
/// Das Modul-Präfix ist eine Konvention, die Nachvollziehbarkeit am Gerät ist eine Zusage. Wo
/// beides kollidiert, gewinnt die Zusage; deshalb steht hier ausnahmsweise kein
/// `IPTVPlayerSession.`-Präfix, sondern die Fortsetzung der bestehenden Kanäle.
///
/// `App.QuietFailure` fehlt in dieser Aufzählung bewusst: `logQuietFailure` wohnt seit
/// PR #469 einmalig in `IPTVSync` — vorher stand dieselbe Funktion
/// zweimal byte-identisch im Repo.
enum Log {
    /// `PlayerNowNextCache` — Now/Next-Lesevorgänge des Players (B-599).
    static let epgRead = Logger(subsystem: "de.lokalwerk.iptv", category: "App.EPG")
    /// `PlayerSessionModel` — Live-Start-Watchdog und Wiedergabeversuche (B-555-Diagnose).
    static let startupWatchdog = Logger(
        subsystem: "de.lokalwerk.iptv", category: "App.StartupWatchdog"
    )
}

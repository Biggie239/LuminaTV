import OSLog

/// Logger-Katalog für `IPTVDownloads` (B-771).
///
/// Dasselbe Subsystem wie der Rest der App; die Kategorie trägt das Modul-Präfix, damit Filter in
/// Console.app und Skripten das Modul erkennen. Vor dem Umzug hieß die Kategorie
/// `IPTVSync.Downloads` — wer danach filtert, zieht auf `IPTVDownloads.Downloads` nach.
enum Log {
    /// `DownloadDiagnostics` — Kennzahlen der Download-Pipeline.
    static let downloads = Logger(subsystem: "de.lokalwerk.iptv", category: "IPTVDownloads.Downloads")
}

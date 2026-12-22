import OSLog

/// Zentraler Logger-Katalog für `IPTVMetadata` (B-768). Ein Subsystem für die ganze App;
/// die Kategorie trägt weiterhin den bisherigen Namen, nur mit dem Modul-Präfix
/// `IPTVMetadata.` davor.
enum Log {
    /// `PosterResolveProbe` — wo die Wartezeit auf ein Poster-URL entsteht (B-711).
    static let posterResolve = Logger(subsystem: "de.lokalwerk.iptv", category: "IPTVMetadata.PosterResolve")
}

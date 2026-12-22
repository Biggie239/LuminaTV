import OSLog

/// Zentraler Logger-Katalog für `IPTVDesignSystem` (B-768). Ein Subsystem für die ganze App;
/// die Kategorie trägt weiterhin den bisherigen Namen, nur mit dem Modul-Präfix
/// `IPTVDesignSystem.` davor.
enum Log {
    /// `PosterPixelProbe` — Ladezeiten der Poster-Pixel je Quelle (B-711).
    static let posterPixels = Logger(subsystem: "de.lokalwerk.iptv", category: "IPTVDesignSystem.PosterPixels")
}

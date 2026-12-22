import OSLog

/// Zentraler Logger-Katalog für `IPTVPlayback` (B-768).
///
/// Vorher lag ein eigener `Logger(subsystem: ..., category: ...)` je Datei, und
/// `PlaybackStartupProbe.subsystem` wurde zusätzlich modulübergreifend aus `Apple/Shared`
/// referenziert, um denselben String zu treffen. Jetzt gibt es EIN Subsystem für die ganze App;
/// die Kategorie trägt weiterhin den bisherigen Namen, nur mit dem Modul-Präfix `IPTVPlayback.`
/// davor.
enum Log {
    /// `PlaybackAudioSession` — Aktivieren/Deaktivieren der Audiosession.
    static let audioSession = Logger(subsystem: "de.lokalwerk.iptv", category: "IPTVPlayback.AudioSession")
    /// `PlaybackStartupMetrics` — Startzeit-Messung je Wiedergabeversuch (B-580).
    static let startup = Logger(subsystem: "de.lokalwerk.iptv", category: "IPTVPlayback.Startup")
    /// `AVKitPlaybackEngine` — AVKit-Fehlschläge, nur Kennung ohne Freitext.
    static let failure = Logger(subsystem: "de.lokalwerk.iptv", category: "IPTVPlayback.Failure")
}
